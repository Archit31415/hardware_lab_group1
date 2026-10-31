/* gcd.c - Euclid's GCD with the REMU instruction over 10 operand pairs,
 * plus the RISC-V divide corner cases (x / 0, INT_MIN / -1). Reports the
 * divider stall cycles (PERF_STALL_DIV): ~18 per REMU with the radix-4
 * divider (USE_RADIX4=1) vs ~34 with radix-2 (USE_RADIX4=0); the corner
 * cases resolve in 1 cycle with no stall. */
#include "bench.h"

typedef struct { uint32_t a, b, g; } gcd_case_t;

static const gcd_case_t cases[] = {
    { 1071u,        462u,        21u    },
    { 48u,          18u,         6u     },
    { 270u,         192u,        6u     },
    { 17u,          5u,          1u     },
    { 1000000u,     750u,        250u   },
    { 2147483647u,  1073741823u, 1u     },
    { 123456789u,   987654321u,  9u     },
    { 4294967295u,  65535u,      65535u },
    { 832040u,      514229u,     1u     },   /* consecutive Fibonacci: worst case */
    { 3628800u,     2432902u,    2u     },
};
#define N_CASES (sizeof(cases) / sizeof(cases[0]))

static uint32_t n_rem;                       /* REMU instructions executed */

static uint32_t gcd(uint32_t a, uint32_t b)
{
    while (b) {
        uint32_t t = a % b;                  /* REMU */
        a = b;
        b = t;
        n_rem++;
    }
    return a;
}

static inline int32_t asm_div(int32_t a, int32_t b)
{
    int32_t r;
    __asm__ volatile("div %0, %1, %2" : "=r"(r) : "r"(a), "r"(b));
    return r;
}

static inline int32_t asm_rem(int32_t a, int32_t b)
{
    int32_t r;
    __asm__ volatile("rem %0, %1, %2" : "=r"(r) : "r"(a), "r"(b));
    return r;
}

int bench_gcd(void)
{
    int fails = 0;
    bench_header("GCD Division Benchmark");

    n_rem = 0;
    perf_clear();
    uint32_t g[N_CASES];
    for (unsigned i = 0; i < N_CASES; i++)
        g[i] = gcd(cases[i].a, cases[i].b);
    uint32_t cyc   = *PERF_CYCLES;
    uint32_t stall = *PERF_STALL_DIV;
    led_progress(1);

    for (unsigned i = 0; i < N_CASES; i++) {
        uart_puts("  gcd(");
        uart_putuint(cases[i].a);
        uart_puts(", ");
        uart_putuint(cases[i].b);
        uart_puts(") = ");
        uart_putuint(g[i]);
        uart_putc('\n');
        CHECK(g[i] == cases[i].g, "gcd result");
    }
    uart_puts("  REMU instructions ");
    uart_putuint(n_rem);
    uart_puts(", cycles ");
    uart_putuint(cyc);
    uart_putc('\n');
    uart_puts("  PERF_STALL_DIV = ");
    uart_putuint(stall);
    uart_puts(" cycles (");
    uart_putuint(n_rem ? stall / n_rem : 0);
    uart_puts(" per REMU: radix-4 = 18, radix-2 = 34)\n");

    /* Corner cases (inline asm: these are undefined behaviour in C) */
    perf_clear();
    int32_t d0 = asm_div(1071, 0);
    int32_t r0 = asm_rem(1071, 0);
    int32_t dm = asm_div((int32_t)0x80000000u, -1);
    int32_t rm = asm_rem((int32_t)0x80000000u, -1);
    uint32_t corner_stall = *PERF_STALL_DIV;
    led_progress(2);
    report_int("  1071 / 0       = ", d0);
    report_int("  1071 % 0       = ", r0);
    report_int("  INT_MIN / -1   = ", dm);
    report_int("  INT_MIN % -1   = ", rm);
    report_uint("  corner-case stall cycles = ", corner_stall);
    CHECK(d0 == -1, "x / 0 = -1");
    CHECK(r0 == 1071, "x % 0 = x");
    CHECK(dm == (int32_t)0x80000000u, "INT_MIN / -1 = INT_MIN");
    CHECK(rm == 0, "INT_MIN % -1 = 0");
    CHECK(corner_stall == 0, "corner cases do not stall");
    return bench_footer("gcd", fails);
}

BENCH_MAIN(bench_gcd)
