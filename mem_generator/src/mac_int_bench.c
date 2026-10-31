/* mac_int_bench.c - 64-element 16-bit integer dot product: software RV32IM
 * loop (LW, LW, MUL, ADD) vs the MMIO MAC accelerator in integer mode.
 * Also checks accumulate-across-runs (MAC_CTRL[3]), clear (MAC_CTRL[1])
 * and MAC_STATUS. Reports both results, cycle counts and the speedup. */
#include "bench.h"

#define N 64

static int32_t va[N], vb[N];

int bench_mac_int(void)
{
    int fails = 0;
    bench_header("Dot Product: Software RV32IM vs Integer MAC");

    uint32_t seed = 0xBEEFu;
    for (int i = 0; i < N; i++) {
        va[i] = (int32_t)(lcg_next(&seed) & 0xFFFFu) - 32768;   /* full int16 range */
        vb[i] = (int32_t)(lcg_next(&seed) & 0xFFFFu) - 32768;
    }
    va[0] = -32768;                          /* extreme values */
    vb[0] = -32768;
    led_progress(1);

    perf_clear();
    uint32_t acc = 0;                        /* wraps mod 2^32 like the MAC */
    for (int i = 0; i < N; i++)
        acc += (uint32_t)(va[i] * vb[i]);
    int32_t sw = (int32_t)acc;
    uint32_t c_sw = *PERF_CYCLES;

    perf_clear();
    int32_t hw = mac_dot_i16(va, vb, N);
    uint32_t c_hw = *PERF_CYCLES;
    led_progress(2);

    report_int("  software result = ", sw);
    report_int("  MAC result      = ", hw);
    report_speedup(c_sw, c_hw);
    CHECK(hw == sw, "MAC == software");
    CHECK((*MAC_STATUS & 0x7u) == MAC_DONE, "MAC_STATUS = done, integer mode");

    int32_t acc2 = (int32_t)mac_run(va, vb, N, MAC_ACCUM);
    report_int("  accumulate x2   = ", acc2);
    CHECK(acc2 == (int32_t)(2u * (uint32_t)sw), "accumulate across runs");

    *MAC_CTRL = MAC_CLEAR;
    CHECK(*MAC_RESULT == 0 && *MAC_STATUS == 0, "clear");
    led_progress(3);
    return bench_footer("mac_int_bench", fails);
}

BENCH_MAIN(bench_mac_int)
