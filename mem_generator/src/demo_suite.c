/* ===========================================================================
 * demo_suite.c - interactive live-FPGA demo for the Nexys A7 board.
 *
 * The slide switches select the test, the LEDs show progress and the report
 * is printed over the USB-UART (115200 8N1, view with `make uart_monitor`):
 *
 *   SW[2:0] = 0  Fibonacci & Bubble Sort (sorted array, cycles, BHT+BTB hit rate)
 *   SW[2:0] = 1  GCD division benchmark (GCD results, PERF_STALL_DIV)
 *   SW[2:0] = 2  Dot product: software RV32IM vs integer MAC (cycles, speedup)
 *   SW[2:0] = 3  IEEE-754 FP32 CPU instructions & software FP32 vs FP32 MAC
 *   SW[2:0] = 4  8x8 matrix multiply
 *   SW[2:0] = 5  16-tap FIR filter, software vs MAC
 *   SW[2:0] = 6  Branch predictor patterns (BHT / BTB / RAS)
 *   SW[2:0] = 7  run all of the above
 *
 *   SW[15] = 0   interactive: after a test, change SW[2:0] (or press any key
 *                in the serial terminal) to run again
 *   SW[15] = 1   single-shot: run the selected test once and halt
 *                (used by the simulation testbench)
 *
 * LEDs: led[15:8] one-hot test number while running, led[7:0] progress bar;
 * after a test led[7:0] = 0xFF (pass) or 0x55 (fail). After a single-shot
 * run crt0 shows led[15] = 1 and led[14:0] = failure count.
 * ======================================================================== */
#include "bench.h"

static const char *const test_name[8] = {
    "Fibonacci & Bubble Sort",
    "GCD Division Benchmark",
    "Dot Product: Software RV32IM vs Integer MAC",
    "IEEE-754 FP32 CPU & FP32 MAC",
    "Matrix Multiply",
    "FIR Filter",
    "Branch Predictor",
    "Run all tests",
};

static int run_test(unsigned sel)
{
    int fails = 0;
    switch (sel) {
    case 0: fails += bench_fibonacci(); fails += bench_bubble_sort(); break;
    case 1: fails += bench_gcd(); break;
    case 2: fails += bench_mac_int(); break;
    case 3: fails += bench_fpu_test(); fails += bench_mac_fp32(); break;
    case 4: fails += bench_matmul(); break;
    case 5: fails += bench_fir_filter(); break;
    case 6: fails += bench_bht_btb(); break;
    default:
        for (unsigned t = 0; t < 7; t++) {
            *GPIO_LED = 1u << (8 + t);
            fails += run_test(t);
        }
        break;
    }
    return fails;
}

int main(void)
{
    uart_puts("\n==============================================\n");
    uart_puts(" RV32IMF 5-stage SoC - Nexys A7 live demo suite\n");
    uart_puts(" SW[2:0] selects the test, SW[15] = single-shot\n");
    uart_puts("==============================================\n");

    for (;;) {
        uint32_t sw  = *GPIO_SW;
        unsigned sel = sw & 7u;

        uart_puts("\n>>> Test ");
        uart_putuint(sel);
        uart_puts(": ");
        uart_puts(test_name[sel]);
        uart_putc('\n');
        *GPIO_LED = 1u << (8 + sel);

        int fails = run_test(sel);

        *GPIO_LED = (1u << (8 + sel)) | (fails ? 0x55u : 0xFFu);
        uart_puts(">>> Test ");
        uart_putuint(sel);
        uart_puts(fails ? " FAILED\n" : " PASSED\n");

        if (sw & 0x8000u)
            return fails;                    /* single-shot */

        uart_puts("Change SW[2:0] or press any key to run again.\n");
        while ((*GPIO_SW & 7u) == sel && uart_getc_nb() < 0)
            ;
    }
}
