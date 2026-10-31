/* matmul.c - 8x8 int32 matrix product C = A * B (512 MUL instructions).
 * Verified with Freivalds' check: (A * B) x == A (B x) for two probe vectors
 * x (exact in modulo-2^32 arithmetic, so no stored reference is needed). */
#include "bench.h"

#define N 8

static int32_t A[N][N], B[N][N], C[N][N];

static void matvec(int32_t M[N][N], const int32_t *x, int32_t *y)
{
    for (int i = 0; i < N; i++) {
        int32_t s = 0;
        for (int j = 0; j < N; j++)
            s += M[i][j] * x[j];
        y[i] = s;
    }
}

static int freivalds(const int32_t *x)
{
    int32_t bx[N], abx[N], cx[N];
    matvec(B, x, bx);
    matvec(A, bx, abx);
    matvec(C, x, cx);
    for (int i = 0; i < N; i++)
        if (abx[i] != cx[i])
            return 0;
    return 1;
}

int bench_matmul(void)
{
    int fails = 0;
    bench_header("Matrix Multiply 8x8");

    for (int i = 0; i < N; i++)
        for (int j = 0; j < N; j++) {
            A[i][j] = (i * 7 + j * 3) % 11 - 5;
            B[i][j] = (i * 5 + j * 2) % 13 - 6;
        }
    led_progress(1);

    perf_clear();
    for (int i = 0; i < N; i++)
        for (int j = 0; j < N; j++) {
            int32_t s = 0;
            for (int k = 0; k < N; k++)
                s += A[i][k] * B[k][j];
            C[i][j] = s;
        }
    uint32_t cyc = *PERF_CYCLES;
    uint32_t ret = *PERF_INSTRET;
    uint32_t lu  = *PERF_STALL_LU;
    led_progress(2);

    uart_puts("  C[0][*] =");
    int32_t trace = 0;
    for (int j = 0; j < N; j++) {
        uart_putc(' ');
        uart_putint(C[0][j]);
        trace += C[j][j];
    }
    uart_putc('\n');
    report_int("  trace(C) = ", trace);
    uart_puts("  cycles ");
    uart_putuint(cyc);
    uart_puts(", instructions ");
    uart_putuint(ret);
    uart_puts(", CPI ");
    uart_putratio(cyc, ret);
    uart_puts(", load-use stalls ");
    uart_putuint(lu);
    uart_putc('\n');

    static const int32_t x1[N] = { 1, 2, 3, 4, 5, 6, 7, 8 };
    static const int32_t x2[N] = { 3, -1, 4, -1, 5, -9, 2, -6 };
    CHECK(freivalds(x1), "Freivalds check (x1)");
    CHECK(freivalds(x2), "Freivalds check (x2)");
    return bench_footer("matmul", fails);
}

BENCH_MAIN(bench_matmul)
