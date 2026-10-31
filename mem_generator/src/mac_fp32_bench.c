/* mac_fp32_bench.c - 32-element IEEE-754 FP32 dot product: software loop
 * (LW, LW, FMUL.S, FADD.S) vs the MMIO MAC accelerator in FP32 mode.
 *   a[i] = (i - 16) / 4,  b[i] = (3i + 1) / 8
 * Every product and partial sum is exactly representable, so the result is
 * exact: sum (i-16)(3i+1) / 32 = 7424 / 32 = 232.0 (0x43680000). The MAC
 * accumulates in the same order with the same rounding, so its result must
 * be bit-identical to the software loop. */
#include "bench.h"

#define N 32
#define F_0_25   0x3E800000u
#define F_0_125  0x3E000000u
#define F_232    0x43680000u

static uint32_t fa[N], fb[N];

int bench_mac_fp32(void)
{
    int fails = 0;
    bench_header("FP32 Dot Product: Software FPU vs FP32 MAC");

    for (int i = 0; i < N; i++) {
        fa[i] = fmul_s(i2f(i - 16), F_0_25);
        fb[i] = fmul_s(i2f(3 * i + 1), F_0_125);
    }
    led_progress(1);

    perf_clear();
    uint32_t sw = 0;                         /* +0.0 */
    for (int i = 0; i < N; i++)
        sw = fadd_s(sw, fmul_s(fa[i], fb[i]));
    uint32_t c_sw   = *PERF_CYCLES;
    uint32_t fp_ops = *PERF_FP_OPS;

    perf_clear();
    uint32_t hw = mac_dot_f32(fa, fb, N);
    uint32_t c_hw = *PERF_CYCLES;
    led_progress(2);

    uart_puts("  software result = ");
    uart_putf32(sw);
    uart_puts("  (");
    uart_puthex(sw);
    uart_puts(")\n  MAC result      = ");
    uart_putf32(hw);
    uart_puts("  (");
    uart_puthex(hw);
    uart_puts(")\n");
    report_uint("  software FP instructions (PERF_FP_OPS) = ", fp_ops);
    report_speedup(c_sw, c_hw);
    CHECK(sw == F_232, "software result == 232.0");
    CHECK(hw == sw, "MAC == software (bit-exact)");
    CHECK(fp_ops == 2u * N, "PERF_FP_OPS == 2N");
    CHECK((*MAC_STATUS & 0x7u) == (MAC_FP32 | MAC_DONE), "MAC_STATUS = done, FP32 mode");
    return bench_footer("mac_fp32_bench", fails);
}

BENCH_MAIN(bench_mac_fp32)
