/* ===========================================================================
 * rvsys.h - minimal bare-metal runtime for C programs on rv32im_soc_top.
 *
 * Memory map (see modules/mmio_bus.v):
 *   0x0000_0000  instruction BRAM (16 KiB, code + constants, read-only)
 *   0x1000_0000  data BRAM        (16 KiB, data, bss, stack)
 *   0x4000_xxxx  UART, GPIO, performance counters, MAC accelerator
 *
 * Console output (putchar / puts / printf) goes out over the UART; the
 * simulation testbench decodes and prints it.
 * A test PASSES when main() returns 0 (or calls exit(0)).
 * ======================================================================== */
#ifndef RVSYS_H
#define RVSYS_H

#include <stdarg.h>
#include <stddef.h>
#include <stdint.h>

#define MMIO_REG(addr)   (*(volatile uint32_t *)(addr))

/* UART */
#define UART_TX_DATA     MMIO_REG(0x40000000u)
#define UART_STATUS      MMIO_REG(0x40000004u)   /* bit0 tx_busy, bit1 rx_valid */
#define UART_RX_DATA     MMIO_REG(0x40000008u)   /* read clears rx_valid */
#define UART_TX_BUSY     0x1u
#define UART_RX_VALID    0x2u

/* GPIO */
#define GPIO_LED         MMIO_REG(0x40001000u)   /* [15:0] -> led[15:0] */
#define GPIO_SW          MMIO_REG(0x40001004u)   /* [15:0] <- sw[15:0]  */

/* 7-segment display: raw patterns, byte i = digit i (0 = rightmost),
 * bit 7 dp, bits 6..0 = segments g f e d c b a (1 = lit) */
#define SEG7_LO          MMIO_REG(0x40001008u)   /* digits 3..0 */
#define SEG7_HI          MMIO_REG(0x4000100Cu)   /* digits 7..4 */

/* PS/2 keyboard (USB keyboard on the Nexys A7 HID host port) */
#define KBD_DATA         MMIO_REG(0x40001010u)   /* bit8 valid, [7:0] ASCII; read pops */
#define KBD_STATUS       MMIO_REG(0x40001014u)   /* bit0 not empty, bit1 overflow, [15:8] last scan code */
#define KBD_VALID        0x100u

/* Performance counters */
#define PERF_CYCLES      MMIO_REG(0x40002000u)
#define PERF_INSTRET     MMIO_REG(0x40002004u)
#define PERF_BRANCHES    MMIO_REG(0x40002008u)
#define PERF_MISPREDS    MMIO_REG(0x4000200Cu)
#define PERF_STALL_DIV   MMIO_REG(0x40002010u)
#define PERF_STALL_LU    MMIO_REG(0x40002014u)
#define PERF_CLEAR       MMIO_REG(0x40002018u)   /* write 1: zero all counters */
#define PERF_FP_OPS      MMIO_REG(0x4000201Cu)   /* committed OP-FP instructions */

/* MAC / dot-product accelerator. Elements are 32-bit words: integer mode
 * uses the 16-bit signed value in [15:0], FP32 mode the full IEEE-754 word. */
#define MAC_CTRL         MMIO_REG(0x40003000u)
#define MAC_A_BASE       MMIO_REG(0x40003004u)
#define MAC_B_BASE       MMIO_REG(0x40003008u)
#define MAC_LEN          MMIO_REG(0x4000300Cu)
#define MAC_RESULT       MMIO_REG(0x40003010u)
#define MAC_STATUS       MMIO_REG(0x40003014u)   /* bit0 busy, bit1 done, bit2 fp_mode */
#define MAC_CTRL_START   0x1u
#define MAC_CTRL_CLEAR   0x2u
#define MAC_CTRL_FP      0x4u                    /* IEEE-754 FP32 mode */
#define MAC_CTRL_ACCUM   0x8u                    /* keep ACC across runs */
#define MAC_STATUS_DONE  0x2u

/* Simulation exit (unmapped on the SoC, snooped by the testbench) */
#define SIM_TOHOST       MMIO_REG(0xFFFFFFF0u)

void     exit(int code) __attribute__((noreturn));
int      putchar(int c);
int      puts(const char *s);               /* appends '\n' */
int      printf(const char *fmt, ...);      /* %d %i %u %x %X %c %s %p %%, width, '0' pad */
uint32_t rdcycle(void);                     /* PERF_CYCLES */
int      getchar(void);                     /* blocking UART receive */

/* Hardware dot product of n elements: sum(a[i] * b[i]), 16-bit signed values */
int32_t  mac_dot(const int32_t *a, const int32_t *b, uint32_t n);
/* Hardware FP32 dot product; vectors and result are IEEE-754 bit patterns */
uint32_t mac_dot_f32(const uint32_t *a, const uint32_t *b, uint32_t n);

/* Zfinx FP32 arithmetic on IEEE-754 bit patterns held in integer registers.
 * Emitted with .insn so the default -march=rv32im toolchain flow works.
 * The "memory" clobber keeps them ordered with MMIO (perf counter) accesses. */
#define RV_FP_OP(f7, a, b)                                                   \
    ({ uint32_t _r;                                                          \
       __asm__ volatile(".insn r 0x53, 0, " #f7 ", %0, %1, %2"               \
                        : "=r"(_r) : "r"(a), "r"(b) : "memory");             \
       _r; })
static inline uint32_t fadd_s(uint32_t a, uint32_t b) { return RV_FP_OP(0x00, a, b); }
static inline uint32_t fsub_s(uint32_t a, uint32_t b) { return RV_FP_OP(0x04, a, b); }
static inline uint32_t fmul_s(uint32_t a, uint32_t b) { return RV_FP_OP(0x08, a, b); }
static inline uint32_t fdiv_s(uint32_t a, uint32_t b) { return RV_FP_OP(0x0C, a, b); }

/* FP32 value <-> bit pattern. F32(1.5f) is resolved at compile time (no
 * float arithmetic); for arrays use a union { float f[n]; uint32_t u[n]; }. */
typedef union { float f; uint32_t u; } fp32_t;
#define F32(x) (((fp32_t){ .f = (x) }).u)

uint32_t i2f(int32_t v);                    /* int -> FP32, round to nearest even */
int32_t  f2i(uint32_t x);                   /* FP32 -> int, truncates (saturates) */
void     print_f32(const char *label, uint32_t x);  /* "label = -1.2345   (0x...)" */

void  *memcpy(void *dst, const void *src, size_t n);
void  *memmove(void *dst, const void *src, size_t n);
void  *memset(void *dst, int c, size_t n);
int    memcmp(const void *a, const void *b, size_t n);
size_t strlen(const char *s);
int    strcmp(const char *a, const char *b);

/* CHECK(cond): on failure print the location and exit with the line number */
#define CHECK(cond)                                                        \
    do {                                                                   \
        if (!(cond)) {                                                     \
            printf("CHECK FAILED %s:%d: %s\n", __FILE__, __LINE__, #cond); \
            exit(__LINE__);                                                \
        }                                                                  \
    } while (0)

/* CHECK_EQ(a, b): like CHECK but prints both values in hex */
#define CHECK_EQ(a, b)                                                     \
    do {                                                                   \
        uint32_t _a = (uint32_t)(a), _b = (uint32_t)(b);                   \
        if (_a != _b) {                                                    \
            printf("CHECK_EQ FAILED %s:%d: %s = 0x%08x, expected 0x%08x\n",\
                   __FILE__, __LINE__, #a, _a, _b);                        \
            exit(__LINE__);                                                \
        }                                                                  \
    } while (0)

#endif /* RVSYS_H */
