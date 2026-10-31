/* ===========================================================================
 * soc_io.h - bare-metal I/O for programs on the RV32IMF SoC (rv32im_soc_top)
 *
 * Memory map:
 *   0x0000_0000  Instruction BRAM  16 KiB  (.text)            <- imem.hex
 *   0x1000_0000  Data BRAM         16 KiB  (.rodata .data .bss stack) <- dmem.hex
 *   0x4000_0000  UART      TX / STATUS / RX
 *   0x4000_1000  GPIO      LED / SW
 *   0x4000_2000  PERF      cycle / instret / branch / stall / FP counters
 *   0x4000_3000  MAC       dual-mode int16 / FP32 dot-product accelerator
 *
 * All MMIO registers are 32-bit and accessed through volatile pointers:
 *   *GPIO_LED = 0x00FF;   uint32_t c = *PERF_CYCLES;
 *
 * FP32 values are IEEE-754 bit patterns held in uint32_t (Zfinx: the FPU
 * reads and writes the integer register file). fadd_s() ... fdiv_s() emit
 * the OP-FP instructions with .insn, so the stock -march=rv32im GCC is used.
 * Never do arithmetic on the C 'float' type: GCC would call a slow
 * soft-float library instead of the FPU.
 * ======================================================================== */
#ifndef SOC_IO_H
#define SOC_IO_H

#include <stdint.h>

/* ---- MMIO registers -------------------------------------------------------- */
#define MMIO32(addr)     ((volatile uint32_t *)(addr))

#define UART_TX          MMIO32(0x40000000u)  /* W : [7:0] starts 8N1 transmission */
#define UART_STATUS      MMIO32(0x40000004u)  /* R : bit0 tx_busy, bit1 rx_valid  */
#define UART_RX          MMIO32(0x40000008u)  /* R : [7:0] last byte (clears rx_valid) */

#define GPIO_LED         MMIO32(0x40001000u)  /* RW: [15:0] -> led[15:0] */
#define GPIO_SW          MMIO32(0x40001004u)  /* R : [15:0] <- sw[15:0]  */

#define PERF_CYCLES      MMIO32(0x40002000u)  /* clock cycles              */
#define PERF_INSTRET     MMIO32(0x40002004u)  /* instructions retired      */
#define PERF_BRANCHES    MMIO32(0x40002008u)  /* conditional branches (EX) */
#define PERF_MISPREDS    MMIO32(0x4000200Cu)  /* branch/jump mispredictions */
#define PERF_STALL_DIV   MMIO32(0x40002010u)  /* integer divider stall cycles */
#define PERF_STALL_LU    MMIO32(0x40002014u)  /* load-use stall cycles      */
#define PERF_CLEAR       MMIO32(0x40002018u)  /* W : 1 zeroes all counters  */
#define PERF_FP_OPS      MMIO32(0x4000201Cu)  /* committed OP-FP instructions */

#define MAC_CTRL         MMIO32(0x40003000u)  /* W : bit0 start, bit1 clear, bit2 fp, bit3 accumulate */
#define MAC_A_BASE       MMIO32(0x40003004u)  /* RW: byte address of vector A (data BRAM) */
#define MAC_B_BASE       MMIO32(0x40003008u)  /* RW: byte address of vector B (data BRAM) */
#define MAC_LEN          MMIO32(0x4000300Cu)  /* RW: number of elements     */
#define MAC_RESULT       MMIO32(0x40003010u)  /* R : int32 sum or FP32 bits  */
#define MAC_STATUS       MMIO32(0x40003014u)  /* R : bit0 busy, bit1 done, bit2 fp_mode */

#define UART_TX_BUSY     0x1u
#define UART_RX_VALID    0x2u
#define MAC_START        0x1u
#define MAC_CLEAR        0x2u
#define MAC_FP32         0x4u
#define MAC_ACCUM        0x8u
#define MAC_DONE         0x2u

/* ---- Program exit (crt0.S): LED = 0x8000 | code, then halt -------------- */
void soc_exit(int code) __attribute__((noreturn));

/* ---- UART console ----------------------------------------------------------- */
static inline void uart_putc(char c)
{
    while (*UART_STATUS & UART_TX_BUSY)
        ;
    *UART_TX = (uint32_t)(unsigned char)c;
}

/* Implemented in soc_lib.c */
void     uart_puts(const char *s);
void     uart_puthex(uint32_t val);              /* 0x%08x */
void     uart_putuint(uint32_t val);
void     uart_putint(int val);

/* Non-blocking receive: returns -1 when no byte is waiting */
static inline int uart_getc_nb(void)
{
    return (*UART_STATUS & UART_RX_VALID) ? (int)(*UART_RX & 0xFFu) : -1;
}

void     report_uint(const char *label, uint32_t v);   /* "label<v>\n" */
void     report_int(const char *label, int v);
void     uart_putratio(uint32_t num, uint32_t den);    /* num/den as "x.yy" */
void     uart_putpercent(uint32_t part, uint32_t whole); /* "xx.y%" */

/* ---- Performance counters --------------------------------------------------- */
static inline void perf_clear(void)
{
    *PERF_CLEAR = 1;
}

/* LED progress bar on led[7:0] (leaves led[15:8] = test id untouched) */
static inline void led_progress(unsigned step)
{
    *GPIO_LED = (*GPIO_LED & 0xFF00u) | ((1u << (step > 8 ? 8 : step)) - 1u);
}

/* ---- Zfinx FP32 instructions (OP-FP, opcode 0x53, rm = RNE) ------------------- */
#define SOC_FP_OP(f7, a, b)                                                  \
    ({ uint32_t _r;                                                          \
       __asm__ volatile(".insn r 0x53, 0, " #f7 ", %0, %1, %2"               \
                        : "=r"(_r) : "r"(a), "r"(b) : "memory");             \
       _r; })

static inline uint32_t fadd_s(uint32_t a, uint32_t b) { return SOC_FP_OP(0x00, a, b); }
static inline uint32_t fsub_s(uint32_t a, uint32_t b) { return SOC_FP_OP(0x04, a, b); }
static inline uint32_t fmul_s(uint32_t a, uint32_t b) { return SOC_FP_OP(0x08, a, b); }
static inline uint32_t fdiv_s(uint32_t a, uint32_t b) { return SOC_FP_OP(0x0C, a, b); }

/* FP32 literal -> bit pattern at compile time: F32(1.5f) == 0x3FC00000 */
typedef union { float f; uint32_t u; } fp32_t;
#define F32(x) (((fp32_t){ .f = (x) }).u)

uint32_t i2f(int32_t v);                 /* int -> FP32, round to nearest even */
int32_t  f2i(uint32_t x);                /* FP32 -> int, truncates (saturates) */
void     uart_putf32(uint32_t x);        /* "-12.3456", "+Inf", "NaN" */

/* ---- MAC accelerator -------------------------------------------------------- */
/* Streams A and B from the data BRAM, waits for done, returns MAC_RESULT */
uint32_t mac_run(const void *a, const void *b, uint32_t n, uint32_t ctrl);

/* Integer mode: sum of int16 a[i][15:0] * b[i][15:0] (one element per word) */
static inline int32_t mac_dot_i16(const int32_t *a, const int32_t *b, uint32_t n)
{
    return (int32_t)mac_run(a, b, n, 0);
}

/* FP32 mode: in-order RNE sum of a[i] * b[i] */
static inline uint32_t mac_dot_f32(const uint32_t *a, const uint32_t *b, uint32_t n)
{
    return mac_run(a, b, n, MAC_FP32);
}

/* ---- Check helper ------------------------------------------------------------ */
/* CHECK(cond, name): prints a FAIL line and counts the failure in 'fails' */
#define CHECK(cond, name)                                                    \
    do {                                                                     \
        if (!(cond)) {                                                       \
            uart_puts("  FAIL: ");                                           \
            uart_puts(name);                                                 \
            uart_putc('\n');                                                 \
            fails++;                                                         \
        }                                                                    \
    } while (0)

#endif /* SOC_IO_H */
