/* fir_filter.c - 16-tap integer FIR low-pass filter over 64 samples:
 *     y[n] = sum_{k=0..15} h[k] * x[n + 15 - k]
 * computed in software (MUL loop) and on the MMIO MAC accelerator (one
 * 16-element integer dot product per output, with the taps stored in
 * reverse so each window is contiguous). Both must agree; an impulse input
 * must reproduce the taps. Reports cycles and the MAC speedup. */
#include "bench.h"

#define TAPS 16
#define NOUT 64
#define NIN  (NOUT + TAPS - 1)

static const int32_t h[TAPS] = { -3, -5, 0, 12, 30, 52, 71, 80, 80, 71, 52, 30, 12, 0, -5, -3 };

static int32_t h_rev[TAPS];                  /* h reversed (MAC vector B) */
static int32_t x[NIN];
static int32_t y_sw[NOUT], y_hw[NOUT];

static void fir_sw(void)
{
    for (int n = 0; n < NOUT; n++) {
        int32_t acc = 0;
        for (int k = 0; k < TAPS; k++)
            acc += h[k] * x[n + TAPS - 1 - k];
        y_sw[n] = acc;
    }
}

static void fir_mac(void)
{
    for (int n = 0; n < NOUT; n++)
        y_hw[n] = mac_dot_i16(&x[n], h_rev, TAPS);
}

int bench_fir_filter(void)
{
    int fails = 0;
    bench_header("FIR Filter (16 taps, 64 outputs)");

    for (int k = 0; k < TAPS; k++)
        h_rev[k] = h[TAPS - 1 - k];

    /* Impulse response must equal the taps */
    for (int i = 0; i < NIN; i++)
        x[i] = (i == TAPS - 1) ? 1 : 0;
    fir_sw();
    fir_mac();
    int impulse_ok = 1;
    for (int n = 0; n < TAPS; n++)
        if (y_sw[n] != h[n] || y_hw[n] != h[n])
            impulse_ok = 0;
    CHECK(impulse_ok, "impulse response == taps (software and MAC)");
    led_progress(1);

    /* Square wave + pseudo-random noise, 16-bit range */
    uint32_t seed = 0xACE1u;
    for (int i = 0; i < NIN; i++)
        x[i] = (((i >> 3) & 1) ? 8000 : -8000) + (int32_t)(lcg_next(&seed) % 2001u) - 1000;

    perf_clear();
    fir_sw();
    uint32_t c_sw = *PERF_CYCLES;
    perf_clear();
    fir_mac();
    uint32_t c_hw = *PERF_CYCLES;
    led_progress(2);

    int match = 1;
    for (int n = 0; n < NOUT; n++)
        if (y_sw[n] != y_hw[n])
            match = 0;
    uart_puts("  y[0..7] =");
    for (int n = 0; n < 8; n++) {
        uart_putc(' ');
        uart_putint(y_sw[n]);
    }
    uart_putc('\n');
    report_speedup(c_sw, c_hw);
    CHECK(match, "software FIR == MAC FIR");
    return bench_footer("fir_filter", fails);
}

BENCH_MAIN(bench_fir_filter)
