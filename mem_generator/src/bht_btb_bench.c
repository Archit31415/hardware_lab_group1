/* bht_btb_bench.c - dynamic branch predictor (BHT -> BTB cascade + RAS)
 * benchmark. Hand-scheduled assembly kernels isolate one branch pattern
 * each; PERF_BRANCHES / PERF_MISPREDS / PERF_CYCLES are sampled around it:
 *   1. 100-iteration counted loop : 2 mispredictions (warm-up + exit), every
 *                                   other iteration is a 0-penalty BTB hit
 *   2. call / return loop         : RAS predicts every return
 *   3. alternating T/N branch     : defeats a 2-bit counter
 *   4. random data-dependent      : ~50% unpredictable
 * Checks 1 and 2 require the predictor (USE_BPRED=1, the default). */
#include "bench.h"

typedef struct { uint32_t br, mp, cyc; } bp_sample_t;

/* Inlined: a call here would add its own (mispredicted) JAL to the counts */
static inline __attribute__((always_inline)) void sample(bp_sample_t *s)
{
    s->cyc = *PERF_CYCLES;
    s->br  = *PERF_BRANCHES;
    s->mp  = *PERF_MISPREDS;
}

static void report(const char *name, const bp_sample_t *s)
{
    uart_puts(name);
    uart_putc('\n');
    uart_puts("  cycles ");
    uart_putuint(s->cyc);
    uart_putc('\n');
    report_branches(s->br, s->mp);
}

static uint8_t rnd_bits[64];

int bench_bht_btb(void)
{
    int fails = 0;
    bp_sample_t s;
    bench_header("Branch Predictor (BHT + BTB + RAS)");

    /* 1. counted loop: addi + bne, 100 iterations -> ~2 cycles / iteration */
    perf_clear();
    __asm__ volatile(
        "li   t0, 100\n"
        "1:   addi t0, t0, -1\n\t"
        "bnez t0, 1b\n\t"
        ::: "t0", "memory");
    sample(&s);
    report("  [1] 100-iteration loop:", &s);
    CHECK(s.br == 100u, "loop branch count");
    CHECK(s.mp <= 2u, "loop: only warm-up + exit mispredict");
    CHECK(s.cyc <= 2u * 100u + 16u, "loop: 0-cycle penalty on predicted branches");
    led_progress(1);

    /* 2. call / return: jal ra, F ... F: ret (RAS predicts the return) */
    uint32_t calls;
    perf_clear();
    __asm__ volatile(
        "li   t0, 50\n\t"
        "li   %0, 0\n"
        "1:   jal  ra, 2f\n\t"
        "addi t0, t0, -1\n\t"
        "bnez t0, 1b\n\t"
        "j    3f\n"
        "2:   addi %0, %0, 1\n\t"
        "ret\n"
        "3:\n\t"
        : "=&r"(calls) :: "t0", "ra", "memory");
    sample(&s);
    report("  [2] 50 calls / returns:", &s);
    CHECK(calls == 50u, "call count");
    CHECK(s.mp <= 4u, "calls: returns predicted by the RAS");
    led_progress(2);

    /* 3. alternating taken / not-taken inner branch, 64 iterations */
    perf_clear();
    __asm__ volatile(
        "li   t0, 64\n\t"
        "li   t1, 0\n"
        "1:   andi t2, t0, 1\n\t"
        "beqz t2, 2f\n\t"
        "addi t1, t1, 1\n"
        "2:   addi t0, t0, -1\n\t"
        "bnez t0, 1b\n\t"
        ::: "t0", "t1", "t2", "memory");
    sample(&s);
    report("  [3] alternating T/N branch (+ loop branch):", &s);
    led_progress(3);

    /* 4. random data-dependent branch, 64 iterations */
    uint32_t seed = 0x5EEDu;
    for (int i = 0; i < 64; i++)
        rnd_bits[i] = (uint8_t)(lcg_next(&seed) & 1u);
    uint32_t ones = 0;
    perf_clear();
    __asm__ volatile(
        "li   t0, 64\n\t"
        "mv   t1, %1\n\t"
        "li   %0, 0\n"
        "1:   lbu  t2, 0(t1)\n\t"
        "beqz t2, 2f\n\t"
        "addi %0, %0, 1\n"
        "2:   addi t1, t1, 1\n\t"
        "addi t0, t0, -1\n\t"
        "bnez t0, 1b\n\t"
        : "=&r"(ones) : "r"(rnd_bits) : "t0", "t1", "t2", "memory");
    sample(&s);
    report("  [4] random data-dependent branch (+ loop branch):", &s);
    uint32_t ref = 0;
    for (int i = 0; i < 64; i++)
        ref += rnd_bits[i];
    CHECK(ones == ref, "random branch kernel result");
    led_progress(4);
    return bench_footer("bht_btb_bench", fails);
}

BENCH_MAIN(bench_bht_btb)
