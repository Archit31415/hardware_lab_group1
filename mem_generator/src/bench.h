/* ===========================================================================
 * bench.h - common declarations for the SoC benchmark programs.
 *
 * Every benchmark source file defines one  int bench_<name>(void)  that runs
 * the test, prints a report over the UART and returns its failure count
 * (0 = PASS). Built on its own, the file also provides main(); built with
 * -DSUITE it is linked into demo_suite.c instead.
 * ======================================================================== */
#ifndef BENCH_H
#define BENCH_H

#include "soc_io.h"

int bench_fibonacci(void);
int bench_bubble_sort(void);
int bench_matmul(void);
int bench_gcd(void);
int bench_fir_filter(void);
int bench_mac_int(void);
int bench_mac_fp32(void);
int bench_fpu_test(void);
int bench_bht_btb(void);

#ifdef SUITE
#define BENCH_MAIN(fn)
#else
#define BENCH_MAIN(fn) int main(void) { return fn(); }
#endif

void bench_header(const char *title);                 /* "\n=== title ===" */
int  bench_footer(const char *name, int fails);       /* "name: PASS/FAIL", returns fails */
void report_branches(uint32_t branches, uint32_t mispreds);
void report_speedup(uint32_t sw_cycles, uint32_t hw_cycles);

/* Deterministic pseudo-random sequence (data is regenerated on every run,
 * so a program can be re-run after CPU_RESET without reloading the BRAM) */
static inline uint32_t lcg_next(uint32_t *state)
{
    *state = *state * 1664525u + 1013904223u;
    return *state >> 8;
}

#endif /* BENCH_H */
