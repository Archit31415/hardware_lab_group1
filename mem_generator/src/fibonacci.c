/* fibonacci.c - iterative Fibonacci table up to fib(47) (largest that fits
 * in 32 bits) and recursive fib(18) (deep call / return chains exercise the
 * return-address stack). Reports cycles and branch-predictor hit rate. */
#include "bench.h"

static volatile uint32_t n_limit = 47;      /* defeats compile-time folding */
static volatile uint32_t n_rec   = 18;

static uint32_t fib_table[48];

static uint32_t fib_rec(uint32_t n)
{
    return n < 2 ? n : fib_rec(n - 1) + fib_rec(n - 2);
}

int bench_fibonacci(void)
{
    int fails = 0;
    bench_header("Fibonacci");

    /* Iterative */
    uint32_t n = n_limit;
    perf_clear();
    fib_table[0] = 0;
    fib_table[1] = 1;
    for (uint32_t i = 2; i <= n; i++)
        fib_table[i] = fib_table[i - 1] + fib_table[i - 2];
    uint32_t cyc = *PERF_CYCLES;
    led_progress(1);

    report_uint("  fib(10) = ", fib_table[10]);
    report_uint("  fib(20) = ", fib_table[20]);
    report_uint("  fib(30) = ", fib_table[30]);
    report_uint("  fib(47) = ", fib_table[47]);
    report_uint("  iterative fib(0..47): cycles ", cyc);
    CHECK(fib_table[10] == 55u, "fib(10)");
    CHECK(fib_table[20] == 6765u, "fib(20)");
    CHECK(fib_table[30] == 832040u, "fib(30)");
    CHECK(fib_table[47] == 2971215073u, "fib(47)");

    /* Recursive */
    uint32_t m = n_rec;
    perf_clear();
    uint32_t r   = fib_rec(m);
    uint32_t c2  = *PERF_CYCLES;
    uint32_t br  = *PERF_BRANCHES;
    uint32_t mp  = *PERF_MISPREDS;
    uint32_t ret = *PERF_INSTRET;
    led_progress(2);

    report_uint("  recursive fib(18) = ", r);
    uart_puts("  recursive: cycles ");
    uart_putuint(c2);
    uart_puts(", instructions ");
    uart_putuint(ret);
    uart_puts(", CPI ");
    uart_putratio(c2, ret);
    uart_putc('\n');
    report_branches(br, mp);
    CHECK(r == 2584u, "recursive fib(18)");

    return bench_footer("fibonacci", fails);
}

BENCH_MAIN(bench_fibonacci)
