/* Branch predictor benchmark: three small patterns, each timed with the
 * performance counters (cycles and mispredictions).
 *
 *   1. loop   : a loop that jumps back every time           -> BHT + BTB
 *   2. biased : a branch taken 3 times out of 4             -> 2-bit counter
 *   3. calls  : one function called from 3 different places -> return stack (RAS)
 *
 * Run it twice and compare:
 *   make run TEST=bpred_bench                 predictor on
 *   make run TEST=bpred_bench NO_BPRED=1      predictor off
 */
#include "rvsys.h"

#define BARRIER() __asm__ volatile("" ::: "memory")   /* stop the compiler moving code across the timing */

#define N 10000

static volatile uint32_t sink;        /* volatile: the compiler may not remove the work */

/* noinline: every call really executes a jal and a ret */
__attribute__((noinline)) static void leaf(void)
{
    sink = sink + 1;
}

int main(void)
{
    uint32_t cyc, mis, a = 0, b = 0;

    /* 1. loop: the branch at the end is taken every time except the last */
    BARRIER();
    cyc = PERF_CYCLES;  mis = PERF_MISPREDS;
    BARRIER();
    for (uint32_t i = 0; i < N; i++)
        sink = sink + 1;
    BARRIER();
    cyc = PERF_CYCLES - cyc;  mis = PERF_MISPREDS - mis;
    printf("loop  : cycles %u, mispredicts %u\n", cyc, mis);

    /* 2. biased branch: taken, taken, taken, not taken, repeat */
    BARRIER();
    cyc = PERF_CYCLES;  mis = PERF_MISPREDS;
    BARRIER();
    for (uint32_t i = 0; i < N; i++) {
        if ((i & 3) != 3)
            a++;
        else
            b++;
        __asm__ volatile("" : "+r"(a), "+r"(b));      /* keep it a real branch */
    }
    BARRIER();
    cyc = PERF_CYCLES - cyc;  mis = PERF_MISPREDS - mis;
    printf("biased: cycles %u, mispredicts %u\n", cyc, mis);

    /* 3. the same function called from three places: its return address changes */
    sink = 0;
    BARRIER();
    cyc = PERF_CYCLES;  mis = PERF_MISPREDS;
    BARRIER();
    for (uint32_t i = 0; i < N / 3; i++) {
        leaf();
        leaf();
        leaf();
    }
    BARRIER();
    cyc = PERF_CYCLES - cyc;  mis = PERF_MISPREDS - mis;
    printf("calls : cycles %u, mispredicts %u\n", cyc, mis);

    /* check the work was really done */
    CHECK_EQ(a, N * 3 / 4);
    CHECK_EQ(b, N / 4);
    CHECK_EQ(sink, 3 * (N / 3));
    return 0;
}
