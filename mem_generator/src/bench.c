/* bench.c - report helpers shared by the benchmark programs (bench.h) */
#include "bench.h"

void bench_header(const char *title)
{
    uart_puts("\n=== ");
    uart_puts(title);
    uart_puts(" ===\n");
}

int bench_footer(const char *name, int fails)
{
    uart_puts(name);
    if (fails) {
        uart_puts(": FAIL (");
        uart_putint(fails);
        uart_puts(" checks)\n");
    } else {
        uart_puts(": PASS\n");
    }
    return fails;
}

/* "  branches N, mispredicts M, predictor hit rate xx.x%" */
void report_branches(uint32_t branches, uint32_t mispreds)
{
    uart_puts("  branches ");
    uart_putuint(branches);
    uart_puts(", mispredicts ");
    uart_putuint(mispreds);
    uart_puts(", hit rate ");
    uart_putpercent(branches > mispreds ? branches - mispreds : 0, branches);
    uart_putc('\n');
}

/* "  software N cycles, MAC M cycles, speedup x.yy" */
void report_speedup(uint32_t sw_cycles, uint32_t hw_cycles)
{
    uart_puts("  software ");
    uart_putuint(sw_cycles);
    uart_puts(" cycles, MAC ");
    uart_putuint(hw_cycles);
    uart_puts(" cycles, speedup ");
    uart_putratio(sw_cycles, hw_cycles);
    uart_puts("x\n");
}
