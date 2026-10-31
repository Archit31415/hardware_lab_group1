/* bubble_sort.c - sorts 32 pseudo-random signed integers with bubble sort,
 * prints the sorted array and checks it is ascending and a permutation of
 * the input (sum and xor preserved). Reports cycles and the BHT+BTB hit rate
 * (bubble sort's data-dependent compare branch is the predictor's worst
 * case; the loop branches are its best case). */
#include "bench.h"

#define N 32

static int32_t data[N];

int bench_bubble_sort(void)
{
    int fails = 0;
    bench_header("Bubble Sort");

    uint32_t seed = 0x1234u, sum0 = 0, xor0 = 0;
    for (int i = 0; i < N; i++) {
        data[i] = (int32_t)(lcg_next(&seed) % 2000u) - 1000;
        sum0 += (uint32_t)data[i];
        xor0 ^= (uint32_t)data[i];
    }
    led_progress(1);

    perf_clear();
    for (int i = 0; i < N - 1; i++) {
        int swapped = 0;
        for (int j = 0; j < N - 1 - i; j++) {
            if (data[j] > data[j + 1]) {
                int32_t t   = data[j];
                data[j]     = data[j + 1];
                data[j + 1] = t;
                swapped     = 1;
            }
        }
        if (!swapped)
            break;
    }
    uint32_t cyc = *PERF_CYCLES;
    uint32_t br  = *PERF_BRANCHES;
    uint32_t mp  = *PERF_MISPREDS;
    led_progress(2);

    uart_puts("  sorted:");
    uint32_t sum1 = 0, xor1 = 0;
    int      ascending = 1;
    for (int i = 0; i < N; i++) {
        if ((i & 7) == 0)
            uart_puts("\n   ");
        uart_putc(' ');
        uart_putint(data[i]);
        sum1 += (uint32_t)data[i];
        xor1 ^= (uint32_t)data[i];
        if (i && data[i - 1] > data[i])
            ascending = 0;
    }
    uart_putc('\n');
    report_uint("  sort cycles ", cyc);
    report_branches(br, mp);

    CHECK(ascending, "array ascending");
    CHECK(sum1 == sum0 && xor1 == xor0, "array is a permutation of the input");
    return bench_footer("bubble_sort", fails);
}

BENCH_MAIN(bench_bubble_sort)
