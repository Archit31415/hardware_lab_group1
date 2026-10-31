/* FP32 algorithm tests: real numeric kernels built from FADD.S / FSUB.S /
 * FMUL.S / FDIV.S, checked bit-exactly against the reference model
 * (tests/gen_fp_vectors.py replays the identical operation sequence):
 *   - Newton-Raphson sqrt(2)
 *   - Horner evaluation of the e^x Taylor polynomial at x = 0.5
 *   - harmonic number H_32
 *   - 4x4 matrix product, software vs FP32 MAC accelerator (bit-identical)
 *   - mean and variance of a data set
 * plus PERF_FP_OPS for an exactly known instruction count. */
#include "fp_test.h"

#define F_0     0x00000000u
#define F_0_5   0x3F000000u
#define F_1     0x3F800000u
#define F_2     0x40000000u
#define F_16    0x41800000u

/* Matrices live in data BRAM (the MAC reads it through port B).
 * A[i][j] = (i + 1) * 0.5 - j * 0.25, B[i][j] = (i - j) * 0.75 + 0.125;
 * BT is B transposed so a column of B is a contiguous MAC vector. */
static FP32_ARRAY(A, 16) = { .f = {
    0.5f,  0.25f, 0.0f, -0.25f,
    1.0f,  0.75f, 0.5f,  0.25f,
    1.5f,  1.25f, 1.0f,  0.75f,
    2.0f,  1.75f, 1.5f,  1.25f } };
static FP32_ARRAY(BT, 16) = { .f = {
    0.125f, 0.875f,  1.625f,  2.375f,
   -0.625f, 0.125f,  0.875f,  1.625f,
   -1.375f, -0.625f, 0.125f,  0.875f,
   -2.125f, -1.375f, -0.625f, 0.125f } };
static uint32_t C_sw[16], C_hw[16];

static FP32_ARRAY(data, 16) = { .f = {
   -3.0f, -1.75f, -0.5f, 0.75f, 2.0f, 3.25f, 4.5f, 5.75f,
    7.0f,  8.25f,  9.5f, 10.75f, 12.0f, 13.25f, 14.5f, 15.75f } };

static uint32_t newton_sqrt2(void)
{
    uint32_t x = F_1;
    for (int i = 0; i < 6; i++)
        x = fmul_s(F_0_5, fadd_s(x, fdiv_s(F_2, x)));
    return x;
}

static uint32_t exp_half(void)
{
    uint32_t c[7] = { F_1, F_1, F_0_5,
                      fdiv_s(F_1, 0x40C00000u),      /* 1/6   */
                      fdiv_s(F_1, 0x41C00000u),      /* 1/24  */
                      fdiv_s(F_1, 0x42F00000u),      /* 1/120 */
                      fdiv_s(F_1, 0x44340000u) };    /* 1/720 */
    uint32_t p = c[6];
    for (int k = 5; k >= 0; k--)
        p = fadd_s(fmul_s(p, F_0_5), c[k]);
    return p;
}

static uint32_t harmonic32(void)
{
    uint32_t h = F_0, k = F_0;
    for (int i = 0; i < 32; i++) {
        k = fadd_s(k, F_1);
        h = fadd_s(h, fdiv_s(F_1, k));
    }
    return h;
}

int main(void)
{
    /* ---- scalar kernels ------------------------------------------------ */
    uint32_t s2 = newton_sqrt2();
    fp_expect("newton sqrt(2)", s2, FP_EXPECT_SQRT2);
    fp_expect("sqrt(2)^2", fmul_s(s2, s2), FP_EXPECT_SQRT2_SQ);
    fp_expect("taylor e^0.5", exp_half(), FP_EXPECT_EXP_HALF);
    fp_expect("harmonic H_32", harmonic32(), FP_EXPECT_H32);

    /* ---- 4x4 matrix product: software loop vs FP32 MAC --------------------- */
    uint32_t t0 = rdcycle();
    for (int i = 0; i < 4; i++)
        for (int j = 0; j < 4; j++) {
            uint32_t acc = F_0;
            for (int k = 0; k < 4; k++)
                acc = fadd_s(acc, fmul_s(A.u[i * 4 + k], BT.u[j * 4 + k]));
            C_sw[i * 4 + j] = acc;
        }
    uint32_t t1 = rdcycle();
    for (int i = 0; i < 4; i++)
        for (int j = 0; j < 4; j++)
            C_hw[i * 4 + j] = mac_dot_f32(&A.u[i * 4], &BT.u[j * 4], 4);
    uint32_t t2 = rdcycle();

    int mismatches = 0;
    for (int i = 0; i < 16; i++)
        if (C_sw[i] != C_hw[i]) {
            mismatches++;
            printf("  FAIL C[%d][%d]: software 0x%08x, MAC 0x%08x\n",
                   i / 4, i % 4, C_sw[i], C_hw[i]);
        }
    fp_expect("matrix: MAC mismatches", (uint32_t)mismatches, 0);
    uint32_t trace = F_0;
    for (int i = 0; i < 4; i++)
        trace = fadd_s(trace, C_sw[i * 5]);
    fp_expect("matrix trace", trace, FP_EXPECT_MAT_TRACE);
    fp_expect("matrix C[0][3]", C_sw[3], FP_EXPECT_MAT_C03);
    printf("  4x4 matmul: software %u cycles, MAC %u cycles\n", t1 - t0, t2 - t1);

    /* ---- statistics + exact PERF_FP_OPS count ------------------------------- */
    PERF_CLEAR = 1;
    uint32_t sum = F_0;
    for (int i = 0; i < 16; i++)
        sum = fadd_s(sum, data.u[i]);                /* 16 ops */
    uint32_t mean = fdiv_s(sum, F_16);               /*  1 op  */
    uint32_t var = F_0;
    for (int i = 0; i < 16; i++) {
        uint32_t d = fsub_s(data.u[i], mean);
        var = fadd_s(var, fmul_s(d, d));             /* 48 ops */
    }
    var = fdiv_s(var, F_16);                         /*  1 op  */
    uint32_t fp_ops = PERF_FP_OPS;
    fp_expect("mean", mean, FP_EXPECT_MEAN);
    fp_expect("variance", var, FP_EXPECT_VAR);
    fp_expect("PERF_FP_OPS (statistics)", fp_ops, 66);

    return fp_report("fp_algorithms");
}
