/* Pi spigot (Rabinowitz-Wagon, Winter's base-10000 form): 800 digits.
 * Inner loop is one remainder + one divide per array element. */
#include "rvsys.h"

#define DIGITS 800
#define N      (DIGITS / 4 * 14)

static uint16_t f[N + 1];
static uint16_t out[DIGITS / 4];

int main(void)
{
    uint32_t b, c = N, d, e = 0, g;
    int      n = 0;

    for (b = 0; b < N; b++)
        f[b] = 2000;

    PERF_CLEAR = 1;
    for (; c; c -= 14) {
        d = 0;
        g = c * 2;
        b = c;
        for (;;) {
            d += f[b] * 10000u;
            g--;
            f[b] = d % g;
            d /= g;
            g--;
            if (--b == 0)
                break;
            d *= b;
        }
        out[n++] = e + d / 10000u;
        e = d % 10000u;
    }
    uint32_t cyc = PERF_CYCLES, ins = PERF_INSTRET, sd = PERF_STALL_DIV;
    uint32_t lu = PERF_STALL_LU, mp = PERF_MISPREDS;

    for (int i = 0; i < n; i++)
        printf("%04u", out[i]);
    printf("\ncycles %u instret %u stall_div %u stall_lu %u mispred %u\n", cyc, ins, sd, lu, mp);
    return 0;
}
