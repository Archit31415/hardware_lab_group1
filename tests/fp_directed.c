/* FP32 directed tests: basic arithmetic, signed zeros, infinities, invalid
 * operations (canonical QNaN), overflow / underflow / flush-to-zero,
 * round-to-nearest-even ties and carries, cancellation and normalization.
 * Expected values: tests/fp_vectors.h (fp_directed[]). */
#include "fp_test.h"

int main(void)
{
    uint32_t per_op[4] = { 0, 0, 0, 0 };

    for (int i = 0; i < FP_N_DIRECTED; i++) {
        const fp_dvec_t *v = &fp_directed[i];
        uint32_t got = fp_exec(v->op, v->a, v->b);
        fp_expect(v->name, got, v->expect);
        per_op[v->op]++;
    }
    printf("fp_directed: %u add, %u sub, %u mul, %u div vectors\n",
           per_op[FP_ADD], per_op[FP_SUB], per_op[FP_MUL], per_op[FP_DIV]);
    return fp_report("fp_directed");
}
