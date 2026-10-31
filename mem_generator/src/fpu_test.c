/* fpu_test.c - IEEE-754 FP32 CPU instruction test: FADD.S / FSUB.S /
 * FMUL.S / FDIV.S on directed values (normal arithmetic, signed zeros,
 * infinities, NaN, overflow, flush-to-zero, round-to-nearest-even ties),
 * a Newton-Raphson sqrt(2), the committed-instruction counter PERF_FP_OPS
 * and the FDIV.S stall cost (radix-4: 14 cycles, radix-2: 27 cycles). */
#include "bench.h"

enum { OP_ADD, OP_SUB, OP_MUL, OP_DIV };

typedef struct { uint8_t op; uint32_t a, b, expect; const char *name; } fp_case_t;

static const fp_case_t cases[] = {
    { OP_ADD, 0x3FC00000u, 0x40100000u, 0x40700000u, "1.5 + 2.25 = 3.75" },
    { OP_SUB, 0x40700000u, 0x40A00000u, 0xBFA00000u, "3.75 - 5.0 = -1.25" },
    { OP_MUL, 0xBFA00000u, 0x40800000u, 0xC0A00000u, "-1.25 * 4.0 = -5.0" },
    { OP_DIV, 0x41100000u, 0x40000000u, 0x40900000u, "9.0 / 2.0 = 4.5" },
    { OP_ADD, 0x42C80000u, 0xBC400000u, 0x42C7FA00u, "100 + -0.01171875" },
    { OP_MUL, 0x3DCCCCCDu, 0x41200000u, 0x3F800000u, "0.1 * 10 = 1.0" },
    { OP_DIV, 0x41B00000u, 0x40E00000u, 0x40492492u, "22 / 7" },
    { OP_DIV, 0x3F800000u, 0x40400000u, 0x3EAAAAABu, "1 / 3 (round up)" },
    { OP_MUL, 0x40900000u, 0x00000000u, 0x00000000u, "4.5 * 0 = +0" },
    { OP_DIV, 0x3F800000u, 0x00000000u, 0x7F800000u, "1 / 0 = +Inf" },
    { OP_DIV, 0xBF800000u, 0x00000000u, 0xFF800000u, "-1 / 0 = -Inf" },
    { OP_DIV, 0x00000000u, 0x00000000u, 0x7FC00000u, "0 / 0 = QNaN" },
    { OP_ADD, 0x7F800000u, 0xFF800000u, 0x7FC00000u, "+Inf + -Inf = QNaN" },
    { OP_MUL, 0x00000000u, 0x7F800000u, 0x7FC00000u, "0 * Inf = QNaN" },
    { OP_ADD, 0x80000000u, 0x80000000u, 0x80000000u, "-0 + -0 = -0" },
    { OP_SUB, 0x40900000u, 0x40900000u, 0x00000000u, "x - x = +0" },
    { OP_MUL, 0x7F7FFFFFu, 0x40000000u, 0x7F800000u, "max * 2 = +Inf (overflow)" },
    { OP_MUL, 0x00800000u, 0x3F000000u, 0x00000000u, "min_normal * 0.5 = 0 (FTZ)" },
    { OP_ADD, 0x3F800000u, 0x33800000u, 0x3F800000u, "1 + 2^-24: tie to even" },
    { OP_ADD, 0x3F800001u, 0x33800000u, 0x3F800002u, "(1+ulp) + 2^-24: tie to even" },
};
#define N_CASES (sizeof(cases) / sizeof(cases[0]))

static uint32_t fp_exec(int op, uint32_t a, uint32_t b)
{
    switch (op) {
    case OP_ADD: return fadd_s(a, b);
    case OP_SUB: return fsub_s(a, b);
    case OP_MUL: return fmul_s(a, b);
    default:     return fdiv_s(a, b);
    }
}

int bench_fpu_test(void)
{
    int fails = 0;
    bench_header("IEEE-754 FP32 CPU Instructions");

    perf_clear();
    uint32_t got[N_CASES];
    for (unsigned i = 0; i < N_CASES; i++)
        got[i] = fp_exec(cases[i].op, cases[i].a, cases[i].b);
    uint32_t fp_ops = *PERF_FP_OPS;
    led_progress(1);

    for (unsigned i = 0; i < N_CASES; i++) {
        uart_puts(got[i] == cases[i].expect ? "  ok   " : "  FAIL ");
        uart_puts(cases[i].name);
        uart_puts(" -> ");
        uart_puthex(got[i]);
        if (got[i] != cases[i].expect) {
            uart_puts(", expected ");
            uart_puthex(cases[i].expect);
            fails++;
        }
        uart_putc('\n');
    }
    report_uint("  PERF_FP_OPS = ", fp_ops);
    CHECK(fp_ops == N_CASES, "PERF_FP_OPS counts every FP instruction");

    /* Newton-Raphson sqrt(2): x = 0.5 * (x + 2 / x) */
    uint32_t x = 0x3F800000u;
    for (int i = 0; i < 6; i++)
        x = fmul_s(0x3F000000u, fadd_s(x, fdiv_s(0x40000000u, x)));
    uart_puts("  sqrt(2) = ");
    uart_putf32(x);
    uart_puts("  (");
    uart_puthex(x);
    uart_puts(")\n");
    CHECK(x == 0x3FB504F3u, "Newton-Raphson sqrt(2)");
    led_progress(2);

    /* FDIV.S stall cost: 8 dependent FDIV.S vs 8 dependent FMUL.S */
    uint32_t r0, r1;
    uint32_t t0 = *PERF_CYCLES;
    __asm__ volatile(
        ".insn r 0x53, 0, 0x08, t0, %1, %2\n\t"
        ".insn r 0x53, 0, 0x08, t0, t0, %2\n\t" ".insn r 0x53, 0, 0x08, t0, t0, %2\n\t"
        ".insn r 0x53, 0, 0x08, t0, t0, %2\n\t" ".insn r 0x53, 0, 0x08, t0, t0, %2\n\t"
        ".insn r 0x53, 0, 0x08, t0, t0, %2\n\t" ".insn r 0x53, 0, 0x08, t0, t0, %2\n\t"
        ".insn r 0x53, 0, 0x08, %0, t0, %2\n\t"
        : "=&r"(r0) : "r"(0x41100000u), "r"(0x40000000u) : "t0", "memory");
    uint32_t t1 = *PERF_CYCLES;
    __asm__ volatile(
        ".insn r 0x53, 0, 0x0C, t0, %1, %2\n\t"
        ".insn r 0x53, 0, 0x0C, t0, t0, %2\n\t" ".insn r 0x53, 0, 0x0C, t0, t0, %2\n\t"
        ".insn r 0x53, 0, 0x0C, t0, t0, %2\n\t" ".insn r 0x53, 0, 0x0C, t0, t0, %2\n\t"
        ".insn r 0x53, 0, 0x0C, t0, t0, %2\n\t" ".insn r 0x53, 0, 0x0C, t0, t0, %2\n\t"
        ".insn r 0x53, 0, 0x0C, %0, t0, %2\n\t"
        : "=&r"(r1) : "r"(0x41100000u), "r"(0x40000000u) : "t0", "memory");
    uint32_t t2 = *PERF_CYCLES;
    uint32_t mul_c = t1 - t0, div_c = t2 - t1;
    uart_puts("  8x FMUL.S ");
    uart_putuint(mul_c);
    uart_puts(" cycles, 8x FDIV.S ");
    uart_putuint(div_c);
    uart_puts(" cycles -> ");
    uart_putuint((div_c - mul_c) / 8u);
    uart_puts(" stall cycles per FDIV.S (radix-4 = 14, radix-2 = 27)\n");
    CHECK(r0 == 0x45100000u, "9 * 2^8 = 2304");
    CHECK(r1 == 0x3D100000u, "9 / 2^8 = 0.03515625");
    led_progress(3);
    return bench_footer("fpu_test", fails);
}

BENCH_MAIN(bench_fpu_test)
