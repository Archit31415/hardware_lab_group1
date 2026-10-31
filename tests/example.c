/* Example self-checking C test: return 0 from main() to PASS. */
#include "rvsys.h"

static int fib(int n)
{
    return n < 2 ? n : fib(n - 1) + fib(n - 2);
}

static void sort(int *a, int n)
{
    for (int i = 1; i < n; i++) {
        int v = a[i], j = i - 1;
        while (j >= 0 && a[j] > v) {
            a[j + 1] = a[j];
            j--;
        }
        a[j + 1] = v;
    }
}

static const int expected_sorted[8] = { -40, -7, 0, 3, 12, 99, 1000, 2147483647 };
static int       data[8]            = { 12, -7, 2147483647, 0, 1000, -40, 3, 99 };

int main(void)
{
    puts("example: start");

    /* Recursion + stack */
    CHECK_EQ(fib(15), 610);

    /* Arrays, loads/stores, branches */
    sort(data, 8);
    for (int i = 0; i < 8; i++)
        CHECK_EQ(data[i], expected_sorted[i]);

    /* RV32M: volatile stops the compiler folding the constants */
    volatile int32_t  a = -100, b = 7, z = 0;
    volatile uint32_t ua = 0xFFFFFF9Cu, ub = 7;
    CHECK_EQ(a * b, -700);
    CHECK_EQ(a / b, -14);
    CHECK_EQ(a % b, -2);
    CHECK_EQ(ua / ub, 0x24924916u);
    CHECK_EQ(ua % ub, 2);
    CHECK_EQ(a / z, -1);                           /* RISC-V div-by-zero */
    CHECK_EQ((uint32_t)(((int64_t)a * b) >> 32), 0xFFFFFFFFu);   /* MULH */

    /* Bytes / halfwords */
    uint8_t  bytes[4] = { 0x80, 0x7F, 0xFF, 0x01 };
    int8_t  *sbytes   = (int8_t *)bytes;
    CHECK_EQ(sbytes[0], -128);
    CHECK_EQ(bytes[2], 255);
    CHECK(strcmp("pipeline", "pipeline") == 0);

    uint32_t t0 = rdcycle();
    volatile int sum = 0;
    for (int i = 0; i < 100; i++)
        sum += i;
    uint32_t t1 = rdcycle();
    CHECK_EQ(sum, 4950);

    printf("example: fib(15)=%d, sorted[0]=%d, loop took %u cycles\n",
           fib(15), data[0], t1 - t0);
    return 0;
}
