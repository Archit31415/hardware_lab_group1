/* ===========================================================================
 * fp_test.h - shared helpers for the FP32 (Zfinx) C test suite tests/fp_*.c
 *
 * Values are IEEE-754 single-precision bit patterns held in uint32_t (Zfinx:
 * FP data lives in the integer registers). The arithmetic is done by the
 * SoC's FADD.S / FSUB.S / FMUL.S / FDIV.S instructions through the
 * fadd_s() ... fdiv_s() helpers of rvsys.h; nothing uses soft-float.
 *
 * Checks never stop the program: every failure is printed, counted, and
 * main() returns the failure count (0 = PASS).
 * ======================================================================== */
#ifndef FP_TEST_H
#define FP_TEST_H

#include "rvsys.h"
#include "fp_vectors.h"

static int fp_checks;
static int fp_failures;

/* FP32 array with float-literal initialisers: FP32_ARRAY(name, n) = { .f = {...} } */
#define FP32_ARRAY(name, n) union { float f[n]; uint32_t u[n]; } name

static inline uint32_t fp_exec(int op, uint32_t a, uint32_t b)
{
    switch (op) {
    case FP_ADD: return fadd_s(a, b);
    case FP_SUB: return fsub_s(a, b);
    case FP_MUL: return fmul_s(a, b);
    default:     return fdiv_s(a, b);
    }
}

static inline char fp_op_char(int op)
{
    return "+-*/"[op & 3];
}

static void fp_expect(const char *name, uint32_t got, uint32_t expect)
{
    fp_checks++;
    if (got != expect) {
        fp_failures++;
        printf("  FAIL %s: got 0x%08x, expected 0x%08x\n", name, got, expect);
    }
}

/* Print the summary line; the return value is main()'s exit code */
static int fp_report(const char *suite)
{
    printf("%s: %d / %d checks passed\n", suite, fp_checks - fp_failures, fp_checks);
    GPIO_LED = fp_failures ? 0xF000u : 0x00FFu;
    return fp_failures;
}

#endif /* FP_TEST_H */
