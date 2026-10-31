/* Zfinx FP32 instructions and the FP32 MAC accelerator vs. a software
 * FMUL.S / FADD.S dot product (IEEE-754 bit patterns, no soft-float). */
#include "rvsys.h"

#define N 4

static uint32_t va[N] = { 0x3F800000u, 0x40000000u, 0x40400000u, 0x40800000u }; /* 1, 2, 3, 4 */
static uint32_t vb[N] = { 0x3F000000u, 0x3FC00000u, 0xBF800000u, 0x40000000u }; /* .5, 1.5, -1, 2 */

int main(void)
{
    CHECK_EQ(fadd_s(0x3FC00000u, 0x40100000u), 0x40700000u);   /* 1.5 + 2.25 = 3.75   */
    CHECK_EQ(fsub_s(0x40700000u, 0x40A00000u), 0xBFA00000u);   /* 3.75 - 5   = -1.25  */
    CHECK_EQ(fmul_s(0xBFA00000u, 0x40800000u), 0xC0A00000u);   /* -1.25 * 4  = -5     */
    CHECK_EQ(fdiv_s(0x41100000u, 0x40000000u), 0x40900000u);   /* 9 / 2      = 4.5    */
    CHECK_EQ(fdiv_s(0x3F800000u, 0x00000000u), 0x7F800000u);   /* 1 / 0      = +Inf   */
    CHECK_EQ(fdiv_s(0x00000000u, 0x00000000u), 0x7FC00000u);   /* 0 / 0      = QNaN   */

    PERF_CLEAR = 1;
    uint32_t t0 = rdcycle();
    uint32_t sw = 0;
    for (int i = 0; i < N; i++)
        sw = fadd_s(sw, fmul_s(va[i], vb[i]));
    uint32_t t1 = rdcycle();
    uint32_t fp_ops = PERF_FP_OPS;
    uint32_t hw = mac_dot_f32(va, vb, N);
    uint32_t t2 = rdcycle();

    CHECK_EQ(sw, 0x41080000u);                                 /* 8.5 */
    CHECK_EQ(hw, sw);
    CHECK_EQ(fp_ops, 2u * N);
    printf("fp32 dot = 0x%08x, software %u cycles, MAC %u cycles, %u FP ops\n",
           hw, t1 - t0, t2 - t1, fp_ops);
    GPIO_LED = 0x00FF;
    return 0;
}
