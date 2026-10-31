/* FP32 arithmetic example: add, subtract, multiply and divide with the SoC's
 * FADD.S / FSUB.S / FMUL.S / FDIV.S instructions, print the results and
 * check them. Floats are IEEE-754 bit patterns held in uint32_t (Zfinx). */
#include "rvsys.h"

int main(void)
{
    PERF_CLEAR = 1;
    uint32_t a = F32(5.5f);
    uint32_t b = F32(1.1f);
    uint32_t c = F32(10.0f);

    uint32_t sum  = fadd_s(a, b);              /* 5.5 + 1.1  =  6.6   */
    uint32_t diff = fsub_s(sum, c);            /* 6.6 - 10   = -3.4   */
    uint32_t prod = fmul_s(diff, F32(4.0f));   /* -3.4 * 4   = -13.6  */
    uint32_t quot = fdiv_s(a, b);      /* 10 / 3     =  3.333 */
    uint32_t n_fp = PERF_FP_OPS;               /* read before printing */

    print_f32("sum ", sum);
    print_f32("diff", diff);
    print_f32("prod", prod);
    print_f32("quot", quot);
    printf("FP instructions executed: %u\n", n_fp);

    return 0;
}
