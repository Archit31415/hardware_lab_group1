#!/usr/bin/env python3
"""
gen_fp_vectors.py - generate tests/fp_vectors.h, the expected-value tables for
the FP32 C test suite (tests/fp_*.c).

    python3 tests/gen_fp_vectors.py            (or: make fp-vectors)

Reference model of the SoC's FP32 unit (modules/rv32f_fpu.v):
  - round to nearest, ties to even
  - flush-to-zero: subnormal inputs are signed zeros, a result whose exponent
    underflows is a signed zero
  - every invalid operation returns the canonical quiet NaN 0x7FC00000
  - exact cancellation x - x returns +0
The arithmetic is done in Python doubles and rounded to single precision bit
by bit. Double rounding is innocuous for + - * / because 53 >= 2*24 + 2, so
this gives the correctly rounded FP32 result.

The script also prints the expected results of the algorithm test
(tests/fp_algorithms.c) so they can be cross-checked by hand.
"""
import os
import random
import struct
import sys

ADD, SUB, MUL, DIV = 0, 1, 2, 3
OP_NAME = {ADD: "+", SUB: "-", MUL: "*", DIV: "/"}
QNAN = 0x7FC00000


# ---------------------------------------------------------------------------
# Reference model
# ---------------------------------------------------------------------------
def bits_to_double(f):
    """Normal FP32 bit pattern -> Python float (exact)."""
    return struct.unpack("<f", struct.pack("<I", f))[0]


def double_to_f32(d):
    """Python float -> FP32 bits with RNE, flush-to-zero and overflow to Inf."""
    if d == 0.0:
        return 0x00000000                       # exact cancellation -> +0
    b = struct.unpack("<Q", struct.pack("<d", d))[0]
    sign = b >> 63
    e = ((b >> 52) & 0x7FF) - 1023 + 127
    frac = b & ((1 << 52) - 1)
    m = (1 << 23) | (frac >> 29)
    g = (frac >> 28) & 1
    sticky = (frac & ((1 << 28) - 1)) != 0
    if g and (sticky or (m & 1)):
        m += 1
    if m >> 24:
        e += 1
        m >>= 1
    if e >= 255:
        return (sign << 31) | 0x7F800000
    if e <= 0:
        return sign << 31
    return (sign << 31) | (e << 23) | (m & 0x7FFFFF)


def classify(x):
    exp = (x >> 23) & 0xFF
    frac = x & 0x7FFFFF
    return (exp == 0,                       # zero (FTZ)
            exp == 0xFF and frac == 0,      # inf
            exp == 0xFF and frac != 0)      # nan


def fp_ref(op, a, b):
    za, ia, na = classify(a)
    zb, ib, nb = classify(b)
    sa = a >> 31
    sb = (b >> 31) ^ (1 if op == SUB else 0)
    rs = (a >> 31) ^ (b >> 31)
    if op in (ADD, SUB):
        if na or nb or (ia and ib and sa != sb):
            return QNAN
        if ia:
            return (sa << 31) | 0x7F800000
        if ib:
            return (sb << 31) | 0x7F800000
        if za and zb:
            return (sa & sb) << 31
        if za:
            return (sb << 31) | (b & 0x7FFFFFFF)
        if zb:
            return a
        da, db = bits_to_double(a), bits_to_double(b)
        return double_to_f32(da - db if op == SUB else da + db)
    if op == MUL:
        if na or nb or (za and ib) or (ia and zb):
            return QNAN
        if ia or ib:
            return (rs << 31) | 0x7F800000
        if za or zb:
            return rs << 31
        return double_to_f32(bits_to_double(a) * bits_to_double(b))
    # DIV
    if na or nb or (za and zb) or (ia and ib):
        return QNAN
    if zb or ia:
        return (rs << 31) | 0x7F800000
    if za or ib:
        return rs << 31
    return double_to_f32(bits_to_double(a) / bits_to_double(b))


def f32(x):
    """Python float literal -> FP32 bits (the value must be exact in FP32)."""
    bits = struct.unpack("<I", struct.pack("<f", x))[0]
    assert bits_to_double(bits) == x, x
    return bits


def f32r(x):
    """Python float literal -> nearest FP32 bits (inexact inputs like 0.1)."""
    return struct.unpack("<I", struct.pack("<f", x))[0]


# Convenience wrappers on bit patterns (model the exact instruction sequence)
def fadd(a, b): return fp_ref(ADD, a, b)
def fsub(a, b): return fp_ref(SUB, a, b)
def fmul(a, b): return fp_ref(MUL, a, b)
def fdiv(a, b): return fp_ref(DIV, a, b)


# ---------------------------------------------------------------------------
# Directed vectors: (op, a, b, description)
# ---------------------------------------------------------------------------
P0, N0 = 0x00000000, 0x80000000
PINF, NINF = 0x7F800000, 0xFF800000
MAXF, MINN = 0x7F7FFFFF, 0x00800000           # largest / smallest normal
SUBN = 0x00000001                             # smallest subnormal
SNAN = 0x7F800001                             # signalling-NaN pattern
ONE = f32(1.0)

DIRECTED = [
    # --- basic arithmetic (spec examples) -----------------------------------
    (ADD, f32(1.5),   f32(2.25),  "1.5 + 2.25 = 3.75"),
    (SUB, f32(3.75),  f32(5.0),   "3.75 - 5.0 = -1.25"),
    (MUL, f32(-1.25), f32(4.0),   "-1.25 * 4.0 = -5.0"),
    (DIV, f32(9.0),   f32(2.0),   "9.0 / 2.0 = 4.5"),
    (ADD, f32(-2.5),  f32(-0.75), "-2.5 + -0.75"),
    (SUB, f32(-2.5),  f32(-0.75), "-2.5 - -0.75"),
    (ADD, f32(100.0), f32(-0.01171875), "100 + -0.01171875"),
    (MUL, f32(-3.0),  f32(-7.0),  "-3 * -7 = 21"),
    (MUL, f32r(0.1),  f32(10.0),  "0.1 * 10 (rounded)"),
    (DIV, f32(-1.0),  f32(8.0),   "-1 / 8 = -0.125"),
    (DIV, f32(22.0),  f32(7.0),   "22 / 7"),
    (DIV, f32r(1e30), f32r(1e-5),  "1e30 / 1e-5 (large exp)"),
    # --- signed zeros --------------------------------------------------------
    (ADD, P0, P0, "+0 + +0 = +0"),
    (ADD, N0, N0, "-0 + -0 = -0"),
    (ADD, P0, N0, "+0 + -0 = +0"),
    (SUB, N0, P0, "-0 - +0 = -0"),
    (SUB, P0, P0, "+0 - +0 = +0"),
    (SUB, f32(4.5), f32(4.5), "x - x = +0"),
    (ADD, f32(-4.5), f32(4.5), "-x + x = +0"),
    (ADD, P0, f32(-3.0), "0 + -3 = -3"),
    (SUB, P0, f32(3.0), "0 - 3 = -3"),
    (ADD, f32(7.0), N0, "7 + -0 = 7"),
    (MUL, f32(4.5), P0, "4.5 * 0 = +0"),
    (MUL, f32(-4.5), P0, "-4.5 * 0 = -0"),
    (MUL, N0, N0, "-0 * -0 = +0"),
    (DIV, P0, f32(5.0), "0 / 5 = +0"),
    (DIV, P0, f32(-5.0), "0 / -5 = -0"),
    # --- infinities -------------------------------------------------------------
    (ADD, PINF, f32(1.0), "+Inf + 1 = +Inf"),
    (ADD, f32(1.0), NINF, "1 + -Inf = -Inf"),
    (SUB, f32(1.0), PINF, "1 - +Inf = -Inf"),
    (ADD, PINF, PINF, "+Inf + +Inf = +Inf"),
    (MUL, NINF, f32(2.0), "-Inf * 2 = -Inf"),
    (MUL, PINF, NINF, "+Inf * -Inf = -Inf"),
    (DIV, f32(1.0), P0, "1 / +0 = +Inf"),
    (DIV, f32(1.0), N0, "1 / -0 = -Inf"),
    (DIV, f32(-1.0), P0, "-1 / +0 = -Inf"),
    (DIV, PINF, f32(-2.0), "+Inf / -2 = -Inf"),
    (DIV, f32(-2.0), PINF, "-2 / +Inf = -0"),
    # --- invalid operations -> canonical QNaN ----------------------------------
    (DIV, P0, P0, "0 / 0 = QNaN"),
    (DIV, PINF, PINF, "Inf / Inf = QNaN"),
    (ADD, PINF, NINF, "+Inf + -Inf = QNaN"),
    (SUB, PINF, PINF, "+Inf - +Inf = QNaN"),
    (MUL, P0, PINF, "0 * Inf = QNaN"),
    (MUL, NINF, N0, "-Inf * -0 = QNaN"),
    (ADD, QNAN, f32(1.0), "QNaN + 1 = QNaN"),
    (MUL, f32(2.0), 0xFFC12345, "2 * -NaN = canonical QNaN"),
    (DIV, SNAN, f32(1.0), "sNaN / 1 = canonical QNaN"),
    (SUB, f32(1.0), SNAN, "1 - sNaN = canonical QNaN"),
    # --- overflow / underflow / flush-to-zero -----------------------------------
    (ADD, MAXF, MAXF, "max + max = +Inf"),
    (MUL, MAXF, f32(2.0), "max * 2 = +Inf"),
    (MUL, MAXF, f32(-2.0), "max * -2 = -Inf"),
    (DIV, MAXF, f32(0.5), "max / 0.5 = +Inf"),
    (MUL, MINN, f32(0.5), "min_normal * 0.5 -> +0 (FTZ)"),
    (DIV, MINN, f32(-2.0), "min_normal / -2 -> -0 (FTZ)"),
    (SUB, 0x00800001, MINN, "underflowing difference -> +0"),
    (ADD, SUBN, f32(1.0), "subnormal + 1 = 1 (FTZ input)"),
    (MUL, SUBN, f32r(1e30), "subnormal * 1e30 = +0 (FTZ input)"),
    (DIV, f32(1.0), SUBN, "1 / subnormal = +Inf (FTZ input)"),
    (ADD, MINN, MINN, "min_normal + min_normal"),
    (MUL, f32(2.0 ** 63), f32(2.0 ** 64), "2^63 * 2^64 = 2^127"),
    (MUL, f32(2.0 ** -63), f32(2.0 ** -63), "2^-63 * 2^-63 = 2^-126"),
    # --- rounding (round to nearest, ties to even) ------------------------------
    (DIV, ONE, f32(3.0), "1 / 3 rounds up (0x3EAAAAAB)"),
    (DIV, f32(2.0), f32(3.0), "2 / 3"),
    (DIV, ONE, f32(10.0), "1 / 10"),
    (ADD, ONE, f32(2.0 ** -24), "1 + 2^-24: tie -> even (1.0)"),
    (ADD, ONE + 1, f32(2.0 ** -24), "(1+ulp) + 2^-24: tie -> even (up)"),  # ONE + 1 = next float
    (ADD, ONE, 0x33800001, "1 + just over half ulp: up"),
    (ADD, ONE, f32(2.0 ** -25), "1 + quarter ulp: down"),
    (SUB, ONE, f32(2.0 ** -25), "1 - 2^-25: exact in FP32"),
    (SUB, ONE, f32(2.0 ** -26), "1 - 2^-26: rounds"),
    (ADD, 0x4B7FFFFF, f32(0.5), "16777215 + 0.5: carry on rounding"),
    (ADD, f32(16777216.0), ONE, "2^24 + 1: tie -> even"),
    (ADD, f32(16777216.0), f32(3.0), "2^24 + 3: tie -> even (up)"),
    (MUL, 0x3FFFFFFF, 0x3FFFFFFF, "1.99999988^2 (product in [2,4))"),
    (MUL, 0x3F800001, 0x3F800001, "(1+ulp)^2"),
    (DIV, ONE, 0x3F800001, "1 / (1+ulp): quotient < 1"),
    (DIV, 0x3FFFFFFF, ONE, "1.99999988 / 1"),
    (MUL, f32(3.0), 0x3EAAAAAB, "3 * fl(1/3)"),
    # --- cancellation / normalization -------------------------------------------
    (SUB, ONE, 0x3F7FFFFF, "1 - (1-ulp/2): massive cancellation"),
    (SUB, f32(1.0000001192092896), ONE, "(1+ulp) - 1 = 2^-23"),
    (SUB, f32(1024.0), f32(1023.9375), "1024 - 1023.9375"),
    (ADD, f32r(1e10), f32r(-1e10), "1e10 + -1e10 = +0"),
    (SUB, f32(3.0), f32(2.0 ** -30), "3 - tiny (sticky only)"),
    (ADD, f32(1.5), f32(2.0 ** -40), "1.5 + 2^-40 (shift > 27)"),
]

for op, a, b, desc in DIRECTED:
    assert len(desc) < 48, desc


# ---------------------------------------------------------------------------
# Random vectors
# ---------------------------------------------------------------------------
def rnd_fp(r):
    s = r.getrandbits(1) << 31
    f = r.getrandbits(23)
    c = r.randrange(16)
    if c == 0: return s
    if c == 1: return s | (f | 1)                              # subnormal
    if c == 2: return s | 0x7F800000                           # inf
    if c == 3: return s | 0x7F800000 | (f | 1)                 # nan
    if c == 4: return s | ((254 - r.getrandbits(1)) << 23) | f # huge
    if c == 5: return s | ((1 + r.getrandbits(1)) << 23) | f   # tiny
    if c == 6: return s | (127 << 23) | (f & 0x7F0000)         # short mantissa
    if c in (7, 8, 9, 10):
        return s | ((112 + r.randrange(32)) << 23) | f         # mid range
    return s | (r.randrange(1, 255) << 23) | f                 # any normal


def near_fp(r, a):
    s = r.getrandbits(1) << 31
    c = r.randrange(5)
    e = (a >> 23) & 0xFF
    if c == 0: return a ^ 0x80000000                           # exact cancel
    if c == 1: return s | (a & 0x7FFFFF00) | r.getrandbits(8)  # close value
    if c == 2: return s | ((max(1, min(254, e + r.randrange(-2, 3)))) << 23) | r.getrandbits(23)
    if c == 3: return s | ((max(1, e - 24 - r.randrange(4))) << 23) | r.getrandbits(23)
    return a ^ r.getrandbits(3)


def random_vectors(n_per_op, seed=2026):
    r = random.Random(seed)
    vec = []
    for op in (ADD, SUB, MUL, DIV):
        for k in range(n_per_op):
            a = rnd_fp(r)
            b = near_fp(r, a) if (op in (ADD, SUB) and k % 2) else rnd_fp(r)
            vec.append((op, a, b))
    return vec


RANDOM = random_vectors(96)


# ---------------------------------------------------------------------------
# Algorithm test expectations (must mirror tests/fp_algorithms.c exactly)
# ---------------------------------------------------------------------------
def algo_expectations():
    out = {}
    # Newton-Raphson sqrt(2): x = 0.5 * (x + 2 / x), 6 iterations from 1.0
    x, two, half = f32(1.0), f32(2.0), f32(0.5)
    for _ in range(6):
        x = fmul(half, fadd(x, fdiv(two, x)))
    out["SQRT2"] = x
    out["SQRT2_SQ"] = fmul(x, x)

    # Horner evaluation of the degree-6 Taylor polynomial of e^x at x = 0.5
    coef = [f32(1.0), f32(1.0), f32(0.5), fdiv(f32(1.0), f32(6.0)),
            fdiv(f32(1.0), f32(24.0)), fdiv(f32(1.0), f32(120.0)),
            fdiv(f32(1.0), f32(720.0))]
    p, xv = coef[6], f32(0.5)
    for c in reversed(coef[:6]):
        p = fadd(fmul(p, xv), c)
    out["EXP_HALF"] = p

    # Harmonic number H_32 = sum_{k=1..32} 1/k, summed upwards
    h, kf = f32(0.0), f32(0.0)
    for _ in range(32):
        kf = fadd(kf, f32(1.0))
        h = fadd(h, fdiv(f32(1.0), kf))
    out["H32"] = h

    # 4x4 matrix product C = A * B, A[i][j] = (i + 1) * 0.5 - j * 0.25,
    # B[i][j] = (i - j) * 0.75 + 0.125; sum computed in index order from +0
    A = [[f32((i + 1) * 0.5 - j * 0.25) for j in range(4)] for i in range(4)]
    B = [[f32((i - j) * 0.75 + 0.125) for j in range(4)] for i in range(4)]
    C = [[0] * 4 for _ in range(4)]
    for i in range(4):
        for j in range(4):
            acc = f32(0.0)
            for k in range(4):
                acc = fadd(acc, fmul(A[i][k], B[k][j]))
            C[i][j] = acc
    trace = f32(0.0)
    for i in range(4):
        trace = fadd(trace, C[i][i])
    out["MAT_TRACE"] = trace
    out["MAT_C03"] = C[0][3]

    # Mean and variance of data[i] = 1.25 * i - 3.0, i = 0..15
    data = [f32(1.25 * i - 3.0) for i in range(16)]
    s = f32(0.0)
    for d in data:
        s = fadd(s, d)
    mean = fdiv(s, f32(16.0))
    v = f32(0.0)
    for d in data:
        dd = fsub(d, mean)
        v = fadd(v, fmul(dd, dd))
    out["MEAN"] = mean
    out["VAR"] = fdiv(v, f32(16.0))
    return out


# ---------------------------------------------------------------------------
# Header writer
# ---------------------------------------------------------------------------
def main():
    here = os.path.dirname(os.path.abspath(__file__))
    path = os.path.join(here, "fp_vectors.h")
    algo = algo_expectations()
    L = []
    L.append("/* fp_vectors.h - GENERATED by tests/gen_fp_vectors.py, do not edit.")
    L.append(" * Expected FP32 results (RNE, flush-to-zero, canonical QNaN) for the")
    L.append(" * FP32 C test suite. Regenerate with: make fp-vectors */")
    L.append("#ifndef FP_VECTORS_H")
    L.append("#define FP_VECTORS_H")
    L.append("")
    L.append("#include <stdint.h>")
    L.append("")
    L.append("enum { FP_ADD = 0, FP_SUB = 1, FP_MUL = 2, FP_DIV = 3 };")
    L.append("")
    L.append("typedef struct { uint8_t op; uint32_t a, b, expect; const char *name; } fp_dvec_t;")
    L.append("typedef struct { uint32_t a, b, expect; } fp_rvec_t;")
    L.append("")
    L.append(f"#define FP_N_DIRECTED {len(DIRECTED)}")
    L.append("static const fp_dvec_t fp_directed[FP_N_DIRECTED] = {")
    for op, a, b, desc in DIRECTED:
        e = fp_ref(op, a, b)
        L.append(f'    {{ {op}, 0x{a:08X}u, 0x{b:08X}u, 0x{e:08X}u, "{desc}" }},')
    L.append("};")
    L.append("")
    n = len(RANDOM) // 4
    L.append(f"/* Random vectors, {n} per operation (seed 2026), grouped by op */")
    L.append(f"#define FP_N_RANDOM_PER_OP {n}")
    L.append("static const fp_rvec_t fp_random[4][FP_N_RANDOM_PER_OP] = {")
    for op in (ADD, SUB, MUL, DIV):
        L.append("    {")
        for o, a, b in RANDOM:
            if o == op:
                L.append(f"        {{ 0x{a:08X}u, 0x{b:08X}u, 0x{fp_ref(op, a, b):08X}u }},")
        L.append("    },")
    L.append("};")
    L.append("")
    L.append("/* Algorithm test expectations (tests/fp_algorithms.c) */")
    for k, v in algo.items():
        L.append(f"#define FP_EXPECT_{k:<10} 0x{v:08X}u   /* {bits_to_double(v)!r} */")
    L.append("")
    L.append("#endif /* FP_VECTORS_H */")
    with open(path, "w") as fh:
        fh.write("\n".join(L) + "\n")
    print(f"wrote {path}: {len(DIRECTED)} directed, {len(RANDOM)} random vectors")
    for k, v in algo.items():
        print(f"  {k:<10} 0x{v:08X}  {bits_to_double(v)!r}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
