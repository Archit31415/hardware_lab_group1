/* FP32 pipeline hazard tests. Hand-scheduled inline assembly pins the exact
 * instruction order the C compiler would otherwise be free to change:
 *   - back-to-back RAW chain FADD.S -> FSUB.S -> FMUL.S -> FDIV.S (EX/MEM)
 *   - one / two independent instructions in between (MEM/WB, WB->ID bypass)
 *   - LW -> FADD.S load-use stall, FADD.S -> SW store-data forwarding
 *   - FDIV.S followed by integer DIV (both multi-cycle dividers in turn)
 *   - branch on an FDIV.S result, FP write to x0
 *   - wrong-path FADD.S (fetched after a taken branch) never commits
 * plus the FDIV.S stall cost measured with PERF_CYCLES. */
#include "fp_test.h"

#define F_1_5   0x3FC00000u
#define F_2_25  0x40100000u
#define F_3_75  0x40700000u
#define F_4     0x40800000u
#define F_4_5   0x40900000u
#define F_5     0x40A00000u
#define F_9     0x41100000u
#define F_2     0x40000000u
#define F_M2    0xC0000000u
#define F_M1_25 0xBFA00000u
#define F_M5    0xC0A00000u
#define F_2_5   0x40200000u

#define FADD(rd, rs1, rs2) ".insn r 0x53, 0, 0x00, " rd ", " rs1 ", " rs2 "\n\t"
#define FSUB(rd, rs1, rs2) ".insn r 0x53, 0, 0x04, " rd ", " rs1 ", " rs2 "\n\t"
#define FMUL(rd, rs1, rs2) ".insn r 0x53, 0, 0x08, " rd ", " rs1 ", " rs2 "\n\t"
#define FDIV(rd, rs1, rs2) ".insn r 0x53, 0, 0x0C, " rd ", " rs1 ", " rs2 "\n\t"

static volatile uint32_t buf[4];

int main(void)
{
    uint32_t r0, r1, r2, r3;

    /* ---- back-to-back RAW chain (EX/MEM -> EX forwarding every step) ---- */
    for (int iter = 0; iter < 3; iter++) {          /* also with a warm predictor */
        __asm__ volatile(
            FADD("t0", "%[a]", "%[b]")              /* 1.5 + 2.25  = 3.75  */
            FSUB("t1", "t0", "%[c]")                /* 3.75 - 5    = -1.25 */
            FMUL("t2", "t1", "%[d]")                /* -1.25 * 4   = -5    */
            FDIV("%[r3]", "t2", "%[e]")             /* -5 / -2     = 2.5   */
            "mv %[r0], t0\n\t"
            "mv %[r1], t1\n\t"
            "mv %[r2], t2\n\t"
            : [r0] "=&r"(r0), [r1] "=&r"(r1), [r2] "=&r"(r2), [r3] "=&r"(r3)
            : [a] "r"(F_1_5), [b] "r"(F_2_25), [c] "r"(F_5), [d] "r"(F_4), [e] "r"(F_M2)
            : "t0", "t1", "t2");
        fp_expect("chain fadd.s", r0, F_3_75);
        fp_expect("chain fsub.s (EX/MEM fwd)", r1, F_M1_25);
        fp_expect("chain fmul.s (EX/MEM fwd)", r2, F_M5);
        fp_expect("chain fdiv.s (EX/MEM fwd)", r3, F_2_5);
    }

    /* ---- MEM/WB forwarding and WB->ID bypass distances --------------------- */
    __asm__ volatile(
        FADD("t0", "%[a]", "%[b]")                  /* 3.75 */
        "nop\n\t"
        FMUL("t1", "t0", "%[d]")                    /* MEM/WB: 3.75 * 4 = 15 */
        "nop\n\t"
        "nop\n\t"
        FSUB("%[r1]", "t1", "t0")                   /* WB->ID: 15 - 3.75 = 11.25 */
        "mv %[r0], t1\n\t"
        : [r0] "=&r"(r0), [r1] "=&r"(r1)
        : [a] "r"(F_1_5), [b] "r"(F_2_25), [d] "r"(F_4)
        : "t0", "t1");
    fp_expect("fmul.s MEM/WB forward", r0, 0x41700000u);
    fp_expect("fsub.s WB->ID bypass", r1, 0x41340000u);

    /* ---- LW -> FADD.S load-use, FADD.S -> SW store data ------------------------ */
    buf[0] = F_2_25;
    uint32_t lu0 = PERF_STALL_LU;
    __asm__ volatile(
        "lw t0, 0(%[p])\n\t"
        FADD("t1", "t0", "t0")                      /* load-use stall: 4.5 */
        "sw t1, 4(%[p])\n\t"                        /* forwarded store data */
        FMUL("t2", "t1", "t1")                      /* 20.25 */
        "sw t2, 8(%[p])\n\t"
        "lw %[r0], 4(%[p])\n\t"
        "lw %[r1], 8(%[p])\n\t"
        : [r0] "=&r"(r0), [r1] "=&r"(r1)
        : [p] "r"(buf)
        : "t0", "t1", "t2", "memory");
    uint32_t lu1 = PERF_STALL_LU;
    fp_expect("lw -> fadd.s load-use", r0, F_4_5);
    fp_expect("fmul.s -> sw", r1, 0x41A20000u);
    fp_expect("load-use stall counted", lu1 - lu0 >= 1, 1);

    /* ---- FDIV.S then integer DIV, results consumed immediately ---------------- */
    __asm__ volatile(
        FDIV("t0", "%[fa]", "%[fb]")                /* 9 / 2 = 4.5 */
        "div t1, %[ia], %[ib]\n\t"                  /* -1071 / 462 = -2 */
        FADD("%[r0]", "t0", "t0")                   /* 9.0 */
        "add %[r1], t1, t1\n\t"                     /* -4 */
        : [r0] "=&r"(r0), [r1] "=&r"(r1)
        : [fa] "r"(F_9), [fb] "r"(F_2), [ia] "r"(-1071), [ib] "r"(462)
        : "t0", "t1");
    fp_expect("fdiv.s -> fadd.s after div", r0, F_9);
    fp_expect("div after fdiv.s", r1, (uint32_t)-4);

    /* ---- branch on an FDIV.S result ---------------------------------------------- */
    __asm__ volatile(
        "li %[r0], 0\n\t"
        FDIV("t0", "%[a]", "%[b]")
        "bne t0, %[e], 1f\n\t"
        "li %[r0], 1\n"
        "1:\n\t"
        : [r0] "=&r"(r0)
        : [a] "r"(F_9), [b] "r"(F_2), [e] "r"(F_4_5)
        : "t0");
    fp_expect("branch on fdiv.s result", r0, 1);

    /* ---- FP write to x0 is discarded --------------------------------------------- */
    __asm__ volatile(
        FADD("x0", "%[a]", "%[b]")
        "mv %[r0], x0\n\t"
        : [r0] "=r"(r0)
        : [a] "r"(F_1_5), [b] "r"(F_2_25));
    fp_expect("fadd.s into x0", r0, 0);

    /* ---- wrong-path FADD.S must not commit -------------------------------------- */
    PERF_CLEAR = 1;
    __asm__ volatile(
        "li %[r0], 0x123\n\t"
        "beq x0, x0, 1f\n\t"
        FADD("%[r0]", "%[a]", "%[b]")               /* skipped */
        "1:\n\t"
        : [r0] "=&r"(r0)
        : [a] "r"(F_1_5), [b] "r"(F_2_25)
        : "memory");
    uint32_t wrong_ops = PERF_FP_OPS;
    fp_expect("wrong-path fadd.s not executed", r0, 0x123);
    fp_expect("wrong-path fadd.s not counted", wrong_ops, 0);

    /* ---- FDIV.S stall cost: 8 dependent FDIV.S vs 8 dependent FMUL.S -------------- */
    uint32_t t0 = rdcycle();
    __asm__ volatile(
        FMUL("t0", "%[a]", "%[b]") FMUL("t0", "t0", "%[b]") FMUL("t0", "t0", "%[b]")
        FMUL("t0", "t0", "%[b]")   FMUL("t0", "t0", "%[b]") FMUL("t0", "t0", "%[b]")
        FMUL("t0", "t0", "%[b]")   FMUL("%[r0]", "t0", "%[b]")
        : [r0] "=&r"(r0) : [a] "r"(F_9), [b] "r"(F_2) : "t0");
    uint32_t t1 = rdcycle();
    __asm__ volatile(
        FDIV("t0", "%[a]", "%[b]") FDIV("t0", "t0", "%[b]") FDIV("t0", "t0", "%[b]")
        FDIV("t0", "t0", "%[b]")   FDIV("t0", "t0", "%[b]") FDIV("t0", "t0", "%[b]")
        FDIV("t0", "t0", "%[b]")   FDIV("%[r1]", "t0", "%[b]")
        : [r1] "=&r"(r1) : [a] "r"(F_9), [b] "r"(F_2) : "t0");
    uint32_t t2 = rdcycle();
    fp_expect("9 * 2^8", r0, 0x45100000u);          /* 2304 */
    fp_expect("9 / 2^8", r1, 0x3D100000u);          /* 0.03515625 */
    uint32_t mul_c = t1 - t0, div_c = t2 - t1;
    printf("  8x fmul.s: %u cycles, 8x fdiv.s: %u cycles -> %u stall cycles per fdiv.s\n",
           mul_c, div_c, (div_c - mul_c) / 8);
    fp_expect("fdiv.s stalls the pipeline", div_c > mul_c + 8 * 10, 1);

    return fp_report("fp_hazards");
}
