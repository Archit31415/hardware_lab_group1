/* ===========================================================================
 * calc.c - keyboard calculator for the Nexys A7 (32-bit integer and IEEE-754
 *          FP32 modes) running on rv32im_soc_top.
 *
 * Input : a USB keyboard on the board's USB HID host port (ps2_kbd, KBD_DATA)
 *         or a serial terminal on the USB-UART (115200 8N1); both are polled.
 *         One operation per line, terminated by Enter; Backspace edits,
 *         Esc clears the line.
 * Output: 8-digit 7-segment display (BCD conversion by DIVU/REMU by 10, the
 *         decimal point for fractions, Err / nAn / Inf / OVErFLO), the full
 *         result + bit pattern + cycle count on the UART, flags on the LEDs.
 *
 * Syntax (case-insensitive, spaces optional):
 *   a OP b       binary: + - * / % & | ^ << >> >>> **      (& | ^ << >> >>> % int only)
 *   gcd a b      binary, int only
 *   neg a        unary: negate          abs a   absolute value
 *   sqr a        unary: square          sqrt a  square root
 *   inv a        unary: 1 / a (FP only) ~a      bitwise NOT (int only)
 *   a!           unary: factorial (int only)
 *   OP b         a line that starts with an operator uses the last result
 *                (write "- 5" with a space; "-5" is the number minus five)
 *   operands     decimal, 0x hex (FP mode: raw IEEE-754 bits), ans,
 *                FP mode also 1.5, 2.5e-3, pi, inf
 *   commands     int, float, hex, dec, clear, help
 *
 * Every arithmetic operation executes on the core's own hardware: MUL/MULH,
 * DIV/DIVU/REM/REMU (radix-2/4 divider), SLL/SRL/SRA and the Zfinx FPU
 * (FADD.S/FSUB.S/FMUL.S/FDIV.S). Integer results follow the RISC-V spec,
 * including x/0 = -1, x%0 = x and INT_MIN/-1 = INT_MIN, which are reported.
 *
 * LEDs: [15] FP mode, [14] error, [13] overflow, [12] RISC-V divide edge
 *       case, [11] hex display, [7:0] low byte of the result.
 * ======================================================================== */
#include "rvsys.h"

#define SEG_DIGITS   8
#define UART_DIGITS  16
#define LINE_MAX     47
#define INT_MIN32    ((int32_t)0x80000000)

#define FP_ONE       0x3F800000u
#define FP_TEN       0x41200000u
#define FP_INF       0x7F800000u
#define FP_QNAN      0x7FC00000u
#define FP_SIGN      0x80000000u

/* ---------------------------------------------------------------------------
 * RV32M / shift instructions with exact ISA semantics (no C undefined
 * behaviour for x/0, INT_MIN/-1 or out-of-range shift amounts)
 * ------------------------------------------------------------------------ */
#define RV_RR(name, insn)                                                    \
    static inline uint32_t name(uint32_t a, uint32_t b)                      \
    {                                                                        \
        uint32_t r;                                                          \
        __asm__ volatile(insn " %0, %1, %2" : "=r"(r) : "r"(a), "r"(b));     \
        return r;                                                            \
    }
RV_RR(hw_add,  "add")
RV_RR(hw_sub,  "sub")
RV_RR(hw_mul,  "mul")
RV_RR(hw_mulh, "mulh")
RV_RR(hw_div,  "div")
RV_RR(hw_divu, "divu")
RV_RR(hw_rem,  "rem")
RV_RR(hw_remu, "remu")
RV_RR(hw_sll,  "sll")
RV_RR(hw_srl,  "srl")
RV_RR(hw_sra,  "sra")

/* ---------------------------------------------------------------------------
 * Cycle measurement
 *
 * PERF_BEGIN / PERF_END bracket the timed call with compiler barriers (so the
 * arithmetic cannot be scheduled outside the window) and sample cycles,
 * retired instructions and divider stalls. The counter reads themselves cost
 * cycles and instructions; that overhead is measured once at boot on an empty
 * window (perf_calibrate) and subtracted, so a reported figure is the cost of
 * the operation itself. Note ADD/MUL/shifts are single-cycle pipelined
 * instructions: their figure is software dispatch around one instruction.
 * Only the divider (and FP32 divide / sqrt) stalls the pipeline for long.
 * ------------------------------------------------------------------------ */
#define COMPILER_BARRIER() __asm__ volatile("" ::: "memory")
#define PERF_BEGIN(c, i, s)                                                  \
    do {                                                                     \
        COMPILER_BARRIER();                                                  \
        (c) = PERF_CYCLES;                                                   \
        (i) = PERF_INSTRET;                                                  \
        (s) = PERF_STALL_DIV;                                                \
        COMPILER_BARRIER();                                                  \
    } while (0)
#define PERF_END(c, i, s)                                                    \
    do {                                                                     \
        COMPILER_BARRIER();                                                  \
        (c) = PERF_CYCLES - (c);                                             \
        (i) = PERF_INSTRET - (i);                                            \
        (s) = PERF_STALL_DIV - (s);                                          \
        COMPILER_BARRIER();                                                  \
    } while (0)

static uint32_t ovh_cyc;                     /* empty-window cycle overhead */

static uint32_t sub_sat(uint32_t v, uint32_t o)
{
    return v > o ? v - o : 0;
}

static void perf_calibrate(void)
{
    uint32_t c, i, s, c_min = 0xFFFFFFFFu;
    int      k;

    for (k = 0; k < 4; k++) {                /* min of 4: ignore cold-start misses */
        PERF_BEGIN(c, i, s);
        PERF_END(c, i, s);
        if (c < c_min) c_min = c;
    }
    ovh_cyc = c_min;
}

