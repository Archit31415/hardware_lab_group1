/* MAC accelerator vs. software dot product, timed with the perf counters. */
#include "rvsys.h"

#define N 3

static int32_t va[N], vb[N];

int main(void)
{
    for (int i = 0; i < N; i++) {
        va[i] = (i * 37 % 201) - 100;          /* values in [-100, 100] */
        vb[i] = 3000 - i * 97;
    }

    uint32_t t0 = rdcycle();
    int32_t sw = 0;
    for (int i = 0; i < N; i++)
        sw += va[i] * vb[i];
    uint32_t t1 = rdcycle();
    int32_t hw = mac_dot(va, vb, N);
    uint32_t t2 = rdcycle();

    CHECK_EQ(hw, sw);
    printf("dot = %d, software %u cycles, MAC %u cycles\n", sw, t1 - t0, t2 - t1);
    GPIO_LED = 0x00FF;
    return 0;
}
