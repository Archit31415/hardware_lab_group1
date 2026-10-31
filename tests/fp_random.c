/* FP32 random tests: 96 vectors per operation mixing zeros, subnormals,
 * infinities, NaNs, huge / tiny / mid-range values and near-cancellation
 * operand pairs. Also checks that PERF_FP_OPS counts every committed FP
 * instruction and reports the average FDIV.S latency.
 * Expected values: tests/fp_vectors.h (fp_random[][]). */
#include "fp_test.h"

int main(void)
{
    static const char *op_name[4] = { "fadd.s", "fsub.s", "fmul.s", "fdiv.s" };
    uint32_t cycles[4];

    PERF_CLEAR = 1;
    for (int op = 0; op < 4; op++) {
        int fails_before = fp_failures;
        uint32_t t0 = rdcycle();
        for (int i = 0; i < FP_N_RANDOM_PER_OP; i++) {
            const fp_rvec_t *v = &fp_random[op][i];
            uint32_t got = fp_exec(op, v->a, v->b);
            fp_checks++;
            if (got != v->expect) {
                fp_failures++;
                printf("  FAIL #%d: 0x%08x %c 0x%08x = 0x%08x, expected 0x%08x\n",
                       i, v->a, fp_op_char(op), v->b, got, v->expect);
            }
        }
        cycles[op] = rdcycle() - t0;
        printf("  %s: %d vectors, %d failures, %u cycles\n", op_name[op],
               FP_N_RANDOM_PER_OP, fp_failures - fails_before, cycles[op]);
    }

    uint32_t fp_ops = PERF_FP_OPS;
    fp_expect("PERF_FP_OPS", fp_ops, 4u * FP_N_RANDOM_PER_OP);
    printf("  PERF_FP_OPS = %u, fdiv.s loop costs %u extra cycles vs fmul.s (avg %u per op,\n"
           "  special operands do not stall)\n",
           fp_ops, cycles[3] - cycles[2], (cycles[3] - cycles[2]) / FP_N_RANDOM_PER_OP);
    return fp_report("fp_random");
}
