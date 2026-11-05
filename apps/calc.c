/* ===========================================================================
 * calc.c - keyboard calculator for the Nexys A7 (32-bit integer and IEEE-754
 *          FP32 modes) running on rv32im_soc_top.
 *
 * Input : a USB keyboard on the board's USB HID host port (ps2_kbd, KBD_DATA)
 *         or a serial terminal on the USB-UART (115200 8N1); both are polled.
 *         One operation per line, terminated by Enter; Backspace edits,
 *         Esc clears the line.
 * Output: 8-digit 7-segment display (BCD conversion by DIVU/REMU by 10, the
 *         decimal point for fractions, Err / nAn / Inf / OVErFLO), the full
 *         result + bit pattern + cycle count on the UART, flags on the LEDs.
 *
 * Syntax (case-insensitive, spaces optional):
 *   a OP b       binary: + - * / % & | ^ << >> >>> **      (& | ^ << >> >>> % int only)
 *   gcd a b      binary, int only
 *   neg a        unary: negate          abs a   absolute value
 *   sqr a        unary: square          sqrt a  square root
 *   inv a        unary: 1 / a (FP only) ~a      bitwise NOT (int only)
 *   a!           unary: factorial (int only)
 *   OP b         a line that starts with an operator uses the last result
 *                (write "- 5" with a space; "-5" is the number minus five)
 *   operands     decimal, 0x hex (FP mode: raw IEEE-754 bits), ans,
 *                FP mode also 1.5, 2.5e-3, pi, inf
 *   commands     int, float, hex, dec, clear, help
 *
 * Every arithmetic operation executes on the core's own hardware: MUL/MULH,
 * DIV/DIVU/REM/REMU (radix-2/4 divider), SLL/SRL/SRA and the Zfinx FPU
 * (FADD.S/FSUB.S/FMUL.S/FDIV.S). Integer results follow the RISC-V spec,
 * including x/0 = -1, x%0 = x and INT_MIN/-1 = INT_MIN, which are reported.
 *
 * LEDs: [15] FP mode, [14] error, [13] overflow, [12] RISC-V divide edge
 *       case, [11] hex display, [7:0] low byte of the result.
 * ======================================================================== */
#include "rvsys.h"

#define SEG_DIGITS   8
#define UART_DIGITS  16
#define LINE_MAX     47
#define INT_MIN32    ((int32_t)0x80000000)

#define FP_ONE       0x3F800000u
#define FP_TEN       0x41200000u
#define FP_INF       0x7F800000u
#define FP_QNAN      0x7FC00000u
#define FP_SIGN      0x80000000u

/* ---------------------------------------------------------------------------
 * RV32M / shift instructions with exact ISA semantics (no C undefined
 * behaviour for x/0, INT_MIN/-1 or out-of-range shift amounts)
 * ------------------------------------------------------------------------ */
#define RV_RR(name, insn)                                                    \
    static inline uint32_t name(uint32_t a, uint32_t b)                      \
    {                                                                        \
        uint32_t r;                                                          \
        __asm__ volatile(insn " %0, %1, %2" : "=r"(r) : "r"(a), "r"(b));     \
        return r;                                                            \
    }
RV_RR(hw_add,  "add")
RV_RR(hw_sub,  "sub")
RV_RR(hw_mul,  "mul")
RV_RR(hw_mulh, "mulh")
RV_RR(hw_div,  "div")
RV_RR(hw_divu, "divu")
RV_RR(hw_rem,  "rem")
RV_RR(hw_remu, "remu")
RV_RR(hw_sll,  "sll")
RV_RR(hw_srl,  "srl")
RV_RR(hw_sra,  "sra")

/* ---------------------------------------------------------------------------
 * Cycle measurement
 *
 * PERF_BEGIN / PERF_END bracket the timed call with compiler barriers (so the
 * arithmetic cannot be scheduled outside the window) and sample all six
 * performance counters: cycles, retired instructions, conditional branches,
 * mispredictions, divider stall cycles and load-use stall cycles. The counter
 * reads themselves cost cycles and instructions; that overhead is measured
 * once at boot on an empty window (perf_calibrate) and subtracted from every
 * counter, so a reported figure is the cost of the operation itself. Both
 * macros read the counters in the same order, so every counter's window
 * spans the same instructions.
 * Note ADD/MUL/shifts are single-cycle pipelined instructions: their
 * figure is software dispatch around one instruction. Only the divider (and
 * FP32 divide / sqrt) stalls the pipeline for long.
 * ------------------------------------------------------------------------ */
typedef struct {
    uint32_t cyc, ins, br, mis, sdiv, slu;
} perf_t;

#define COMPILER_BARRIER() __asm__ volatile("" ::: "memory")
#define PERF_BEGIN(p)                                                        \
    do {                                                                     \
        COMPILER_BARRIER();                                                  \
        (p).cyc  = PERF_CYCLES;                                              \
        (p).ins  = PERF_INSTRET;                                             \
        (p).br   = PERF_BRANCHES;                                            \
        (p).mis  = PERF_MISPREDS;                                            \
        (p).sdiv = PERF_STALL_DIV;                                           \
        (p).slu  = PERF_STALL_LU;                                            \
        COMPILER_BARRIER();                                                  \
    } while (0)
#define PERF_END(p)                                                          \
    do {                                                                     \
        COMPILER_BARRIER();                                                  \
        (p).cyc  = PERF_CYCLES    - (p).cyc;                                 \
        (p).ins  = PERF_INSTRET   - (p).ins;                                 \
        (p).br   = PERF_BRANCHES  - (p).br;                                  \
        (p).mis  = PERF_MISPREDS  - (p).mis;                                 \
        (p).sdiv = PERF_STALL_DIV - (p).sdiv;                                \
        (p).slu  = PERF_STALL_LU  - (p).slu;                                 \
        COMPILER_BARRIER();                                                  \
    } while (0)

static perf_t ovh;                           /* empty-window overhead       */

static uint32_t sub_sat(uint32_t v, uint32_t o)
{
    return v > o ? v - o : 0;
}

static uint32_t min_u32(uint32_t a, uint32_t b)
{
    return a < b ? a : b;
}

static void perf_calibrate(void)
{
    perf_t p;
    int    k;

    ovh.cyc = ovh.ins = ovh.br = ovh.mis = ovh.sdiv = ovh.slu = 0xFFFFFFFFu;
    for (k = 0; k < 4; k++) {                /* min of 4: ignore cold-start misses */
        PERF_BEGIN(p);
        PERF_END(p);
        ovh.cyc  = min_u32(ovh.cyc,  p.cyc);
        ovh.ins  = min_u32(ovh.ins,  p.ins);
        ovh.br   = min_u32(ovh.br,   p.br);
        ovh.mis  = min_u32(ovh.mis,  p.mis);
        ovh.sdiv = min_u32(ovh.sdiv, p.sdiv);
        ovh.slu  = min_u32(ovh.slu,  p.slu);
    }
}

/* ---------------------------------------------------------------------------
 * Calculator state
 * ------------------------------------------------------------------------ */
enum { MODE_INT, MODE_FP };

static int         mode;          /* MODE_INT / MODE_FP                       */
static int         hex_view;      /* 7-segment shows the result in hex        */
static uint32_t    ans;           /* last result: int32 or FP32 bit pattern   */
static char        shown[24];     /* what the display shows when idle         */

static const char *err;           /* error message of the current line        */
static const char *note;          /* RISC-V edge-case note of the current op  */
static int         ovf;           /* integer overflow in the current op       */

/* ---------------------------------------------------------------------------
 * 7-segment font and display
 * ------------------------------------------------------------------------ */
static const uint8_t font_digit[10] = {
    0x3F, 0x06, 0x5B, 0x4F, 0x66, 0x6D, 0x7D, 0x07, 0x7F, 0x6F
};
static const uint8_t font_alpha[26] = {     /* a .. z */
    0x77, 0x7C, 0x58, 0x5E, 0x79, 0x71, 0x3D, 0x74, 0x30, 0x1E, 0x75, 0x38, 0x37,
    0x54, 0x5C, 0x73, 0x67, 0x50, 0x6D, 0x78, 0x1C, 0x3E, 0x2A, 0x76, 0x6E, 0x5B
};

static uint8_t glyph(char c)
{
    if (c >= '0' && c <= '9')
        return font_digit[c - '0'];
    switch (c) {                       /* upper-case shapes that differ */
    case 'C': return 0x39;
    case 'O': return 0x3F;
    case 'U': return 0x3E;
    default:  break;
    }
    if (c >= 'a' && c <= 'z')
        return font_alpha[c - 'a'];
    if (c >= 'A' && c <= 'Z')
        return font_alpha[c - 'A'];
    switch (c) {
    case '-':  return 0x40;
    case '_':  return 0x08;
    case '=':  return 0x48;
    case '+':  return 0x46;
    case '*':  return 0x63;
    case '/':  return 0x52;
    case '\\': return 0x64;
    case '%':  return 0x49;
    case '&':  return 0x7B;
    case '|':  return 0x30;
    case '^':  return 0x23;
    case '~':  return 0x01;
    case '!':  return 0x82;
    case '<':  return 0x58;
    case '>':  return 0x4C;
    case '(':  return 0x39;
    case ')':  return 0x0F;
    case '?':  return 0x53;
    default:   return 0x00;
    }
}

/* Right-aligned; a '.' lights the decimal point of the character before it.
 * Strings longer than 8 positions show their last 8 (typing scrolls left). */
static void seg_show(const char *s)
{
    uint8_t d[SEG_DIGITS] = { 0 };
    int     i = (int)strlen(s) - 1;
    int     k = 0;

    while (i >= 0 && k < SEG_DIGITS) {
        if (s[i] == '.') {
            if (i > 0 && s[i - 1] != '.') {
                d[k++] = glyph(s[i - 1]) | 0x80;
                i -= 2;
            } else {
                d[k++] = 0x80;
                i--;
            }
        } else {
            d[k++] = glyph(s[i--]);
        }
    }
    SEG7_LO = (uint32_t)d[0] | ((uint32_t)d[1] << 8) | ((uint32_t)d[2] << 16) | ((uint32_t)d[3] << 24);
    SEG7_HI = (uint32_t)d[4] | ((uint32_t)d[5] << 8) | ((uint32_t)d[6] << 16) | ((uint32_t)d[7] << 24);
}

/* ---------------------------------------------------------------------------
 * Number -> decimal text (shared by the 7-segment display and the UART)
 *
 * A value is a sign, significant digits d[0..nd-1] (d[0] != 0) and a decimal
 * exponent e10: value = d0.d1d2... x 10^e10. Fixed notation is used when it
 * fits in `width` digit positions (a '.' takes no position), otherwise
 * scientific notation d.ddd E exp.
 * ------------------------------------------------------------------------ */
static int u32_digits(uint32_t v, uint8_t *d)
{
    uint8_t t[10];
    int     n = 0, i;
    do {                                     /* BCD conversion on the divider */
        t[n++] = (uint8_t)hw_remu(v, 10);
        v      = hw_divu(v, 10);
    } while (v);
    for (i = 0; i < n; i++)
        d[i] = t[n - 1 - i];
    return n;
}

static int trim_zeros(const uint8_t *d, int nd)
{
    while (nd > 1 && d[nd - 1] == 0)
        nd--;
    return nd;
}

/* Round to `keep` significant digits (half up); a carry out of d[0] turns
 * 9.99.. into 1.0 and increments the exponent. */
static void round_digits(uint8_t *d, int *nd, int keep, int *e10)
{
    int i, up;
    if (keep < 1)
        keep = 1;
    if (*nd <= keep)
        return;
    up  = d[keep] >= 5;
    *nd = keep;
    for (i = keep - 1; up && i >= 0; i--) {
        if (d[i] == 9) {
            d[i] = 0;
        } else {
            d[i]++;
            up = 0;
        }
    }
    if (up) {
        d[0] = 1;
        (*e10)++;
    }
    *nd = trim_zeros(d, *nd);
}

static char *put_int(char *o, int v)
{
    uint8_t d[10];
    int     n, i;
    if (v < 0) {
        *o++ = '-';
        v    = -v;
    }
    n = u32_digits((uint32_t)v, d);
    for (i = 0; i < n; i++)
        *o++ = (char)('0' + d[i]);
    return o;
}

static int int_len(int v)
{
    char  b[12];
    return (int)(put_int(b, v) - b);
}

static void fmt_dec(char *o, int neg, uint8_t *d, int nd, int e10, int width, char ech)
{
    int avail = width - (neg ? 1 : 0);
    int i;

    if (neg)
        *o++ = '-';

    /* fixed notation */
    if (e10 >= 0 && e10 + 1 <= avail) {
        round_digits(d, &nd, avail, &e10);
        if (e10 + 1 <= avail) {
            for (i = 0; i <= e10; i++)
                *o++ = (char)('0' + (i < nd ? d[i] : 0));
            if (nd > e10 + 1) {
                *o++ = '.';
                for (i = e10 + 1; i < nd; i++)
                    *o++ = (char)('0' + d[i]);
            }
            *o = '\0';
            return;
        }
    } else if (e10 < 0) {
        int keep = avail + e10;              /* positions left after "0.00" */
        if (keep >= 1 && (keep >= nd || keep >= 4)) {
            round_digits(d, &nd, keep, &e10);
            if (e10 >= 0) {                  /* rounded up to 1 */
                *o++ = '1';
            } else {
                *o++ = '0';
                *o++ = '.';
                for (i = 0; i < -e10 - 1; i++)
                    *o++ = '0';
                for (i = 0; i < nd; i++)
                    *o++ = (char)('0' + d[i]);
            }
            *o = '\0';
            return;
        }
    }

    /* scientific notation */
    for (;;) {
        int before = e10;
        round_digits(d, &nd, avail - 1 - int_len(e10), &e10);
        if (e10 == before)
            break;
    }
    *o++ = (char)('0' + d[0]);
    if (nd > 1) {
        *o++ = '.';
        for (i = 1; i < nd; i++)
            *o++ = (char)('0' + d[i]);
    }
    *o++ = ech;
    o    = put_int(o, e10);
    *o   = '\0';
}

/* 10^n as FP32 (exact for n <= 10), by binary decomposition */
static uint32_t pow10_f32(int n)
{
    static const uint32_t p10[6] = {
        0x41200000u, 0x42C80000u, 0x461C4000u,      /* 1e1 1e2 1e4  */
        0x4CBEBC20u, 0x5A0E1BCAu, 0x749DC5AEu       /* 1e8 1e16 1e32 */
    };
    uint32_t r = FP_ONE;
    int      i;
    if (n >= 64)
        return FP_INF;
    for (i = 0; i < 6; i++)
        if (n & (1 << i))
            r = fmul_s(r, p10[i]);
    return r;
}

/* Positive normal FP32 -> 7 significant decimal digits */
static int f32_digits(uint32_t a, uint8_t *d, int *e10)
{
    int      e2 = (int)((a >> 23) & 0xFF) - 127;
    int      e  = (e2 * 1233) >> 12;         /* floor(e2 * log10(2)) */
    uint32_t y, m;

    y = e >= 0 ? fdiv_s(a, pow10_f32(e)) : fmul_s(a, pow10_f32(-e));
    if (y >= FP_TEN) {                       /* positive floats order as uints */
        y = fdiv_s(y, FP_TEN);
        e++;
    }
    if (y < FP_ONE) {
        y = fmul_s(y, FP_TEN);
        e--;
    }
    m = hw_divu((uint32_t)f2i(fmul_s(y, F32(1e7f))) + 5u, 10);   /* [1e6, 1e7] */
    if (m >= 10000000u) {
        m = 1000000u;
        e++;
    }
    *e10 = e;
    return trim_zeros(d, u32_digits(m, d));
}

static void fmt_hex(char *o, uint32_t v)
{
    static const char hx[] = "0123456789AbCdEF";
    int i = 28;
    while (i > 0 && !((v >> i) & 0xF))
        i -= 4;
    for (; i >= 0; i -= 4)
        *o++ = hx[(v >> i) & 0xF];
    *o = '\0';
}

/* Format v (in the current mode) into `width` digit positions */
static void fmt_value(char *o, uint32_t v, int width, char ech)
{
    uint8_t d[12];
    int     nd, e10, neg = (int)(v >> 31);

    if (mode == MODE_INT) {
        nd = u32_digits(neg ? 0u - v : v, d);
        e10 = nd - 1;
        fmt_dec(o, neg, d, trim_zeros(d, nd), e10, width, ech);
        return;
    }
    v &= ~FP_SIGN;
    if (((v >> 23) & 0xFF) == 0xFF) {
        const char *s = (v & 0x7FFFFFu) ? "nAn" : neg ? "-Inf" : "Inf";
        while ((*o++ = *s++))
            ;
        return;
    }
    if (((v >> 23) & 0xFF) == 0) {          /* zero (subnormals are flushed) */
        if (neg)
            *o++ = '-';
        *o++ = '0';
        *o   = '\0';
        return;
    }
    nd = f32_digits(v, d, &e10);
    fmt_dec(o, neg, d, nd, e10, width, ech);
}

/* ---------------------------------------------------------------------------
 * Parser
 * ------------------------------------------------------------------------ */
static const char *p;

static int is_digit(char c) { return c >= '0' && c <= '9'; }
static int is_alpha(char c) { return c >= 'a' && c <= 'z'; }

static void skip_ws(void)
{
    while (*p == ' ' || *p == '\t')
        p++;
}

/* Match a whole word (not followed by a letter) */
static int match_word(const char *w)
{
    const char *q;
    skip_ws();
    q = p;
    while (*w && *q == *w) {
        q++;
        w++;
    }
    if (*w || is_alpha(*q))
        return 0;
    p = q;
    return 1;
}

static int hex_val(char c)
{
    if (is_digit(c))
        return c - '0';
    if (c >= 'a' && c <= 'f')
        return c - 'a' + 10;
    return -1;
}

static int parse_hex(uint32_t *out)
{
    uint32_t v = 0;
    int      n = 0, h;
    while ((h = hex_val(*p)) >= 0) {
        if (++n > 8) {
            err = "hex number longer than 32 bits";
            return 0;
        }
        v = (v << 4) | (uint32_t)h;
        p++;
    }
    if (!n) {
        err = "expected hex digits after 0x";
        return 0;
    }
    *out = v;
    return 1;
}

static int parse_int(int neg, uint32_t *out)
{
    uint32_t v = 0;
    int      n = 0;
    while (is_digit(*p)) {
        uint32_t dg = (uint32_t)(*p++ - '0');
        if (v > 214748364u || (v == 214748364u && dg > 8u)) {
            err = "number does not fit in 32 bits";
            return 0;
        }
        v = v * 10u + dg;
        n++;
    }
    if (!n) {
        err = "expected a number";
        return 0;
    }
    if (*p == '.' || *p == 'e') {
        err = "fractions need float mode (type: float)";
        return 0;
    }
    if (v > (neg ? 0x80000000u : 0x7FFFFFFFu)) {
        err = "number does not fit in 32 bits";
        return 0;
    }
    *out = neg ? 0u - v : v;
    return 1;
}

/* Decimal text -> FP32: up to 9 significant digits, scaled by 10^exp */
static int parse_f32(int neg, uint32_t *out)
{
    uint32_t m = 0, x;
    int      sig = 0, e10 = 0, seen = 0, dot = 0;

    for (;; p++) {
        if (is_digit(*p)) {
            uint32_t dg = (uint32_t)(*p - '0');
            seen = 1;
            if (m == 0 && dg == 0) {
                if (dot)
                    e10--;
            } else if (sig < 9) {
                m = m * 10u + dg;
                sig++;
                if (dot)
                    e10--;
            } else if (!dot) {
                e10++;
            }
        } else if (*p == '.' && !dot) {
            dot = 1;
        } else {
            break;
        }
    }
    if (!seen) {
        err = "expected a number";
        return 0;
    }
    if (*p == 'e' && (is_digit(p[1]) || ((p[1] == '-' || p[1] == '+') && is_digit(p[2])))) {
        int eneg = 0, ev = 0;
        p++;
        if (*p == '-' || *p == '+')
            eneg = *p++ == '-';
        while (is_digit(*p)) {
            if (ev < 1000)
                ev = ev * 10 + (*p - '0');
            p++;
        }
        e10 += eneg ? -ev : ev;
    }
    if (m == 0) {
        x = 0;
    } else {
        x = i2f((int32_t)m);
        if (e10 > 0)
            x = fmul_s(x, pow10_f32(e10));
        else if (e10 < 0)
            x = fdiv_s(x, pow10_f32(-e10));
    }
    *out = neg ? x ^ FP_SIGN : x;
    return 1;
}

static int parse_operand(uint32_t *out)
{
    int neg = 0;

    skip_ws();
    if (*p == '-') {
        p++;
        if (!is_digit(*p) && *p != '.') {    /* -ans, -pi, --5 */
            uint32_t v;
            if (!parse_operand(&v))
                return 0;
            *out = mode == MODE_FP ? v ^ FP_SIGN : 0u - v;
            return 1;
        }
        neg = 1;
    }
    if (match_word("ans")) {
        *out = ans;
        return 1;
    }
    if (mode == MODE_FP && match_word("pi")) {
        *out = F32(3.14159265f);
        return 1;
    }
    if (mode == MODE_FP && match_word("inf")) {
        *out = FP_INF;
        return 1;
    }
    if (p[0] == '0' && p[1] == 'x') {
        uint32_t v;
        p += 2;
        if (!parse_hex(&v))
            return 0;
        *out = neg ? (mode == MODE_FP ? v ^ FP_SIGN : 0u - v) : v;
        return 1;
    }
    if (mode == MODE_INT) {
        if (*p == '.') {
            err = "fractions need float mode (type: float)";
            return 0;
        }
        return parse_int(neg, out);
    }
    return parse_f32(neg, out);
}


/* ---------------------------------------------------------------------------
 * Operations
 * ------------------------------------------------------------------------ */
enum {
    OP_NONE, OP_ADD, OP_SUB, OP_MUL, OP_DIV, OP_REM, OP_AND, OP_OR, OP_XOR,
    OP_SLL, OP_SRA, OP_SRL, OP_POW, OP_GCD,
    OP_NEG, OP_NOT, OP_ABS, OP_SQR, OP_SQRT, OP_INV, OP_FACT, OP_VALUE
};

static int parse_binop(void)
{
    skip_ws();
    if (p[0] == '*' && p[1] == '*') { p += 2; return OP_POW; }
    if (p[0] == '<' && p[1] == '<') { p += 2; return OP_SLL; }
    if (p[0] == '>' && p[1] == '>' && p[2] == '>') { p += 3; return OP_SRL; }
    if (p[0] == '>' && p[1] == '>') { p += 2; return OP_SRA; }
    switch (*p) {
    case '+': p++; return OP_ADD;
    case '-': p++; return OP_SUB;
    case '*': p++; return OP_MUL;
    case '/': p++; return OP_DIV;
    case '%': p++; return OP_REM;
    case '&': p++; return OP_AND;
    case '|': p++; return OP_OR;
    case '^': p++; return OP_XOR;
    default:  return OP_NONE;
    }
}

static uint32_t mul_chk(uint32_t a, uint32_t b)
{
    uint32_t lo = hw_mul(a, b);
    if (hw_mulh(a, b) != (uint32_t)((int32_t)lo >> 31))
        ovf = 1;
    return lo;
}

static uint32_t int_op(int op, uint32_t a, uint32_t b)
{
    int32_t  sa = (int32_t)a, sb = (int32_t)b;
    uint32_t r;

    switch (op) {
    case OP_VALUE: return a;
    case OP_ADD:
        r = a + b;
        if ((int32_t)((a ^ r) & (b ^ r)) < 0)
            ovf = 1;
        return r;
    case OP_SUB:
        r = a - b;
        if ((int32_t)((a ^ b) & (a ^ r)) < 0)
            ovf = 1;
        return r;
    case OP_MUL: return mul_chk(a, b);
    case OP_DIV:
        if (b == 0)
            note = "divide by zero: RISC-V DIV returns -1 (all ones)";
        else if (sa == INT_MIN32 && sb == -1)
            note = "signed overflow: RISC-V DIV returns -2^31";
        return hw_div(a, b);
    case OP_REM:
        if (b == 0)
            note = "remainder by zero: RISC-V REM returns the dividend";
        else if (sa == INT_MIN32 && sb == -1)
            note = "signed overflow: RISC-V REM returns 0";
        return hw_rem(a, b);
    case OP_AND: return a & b;
    case OP_OR:  return a | b;
    case OP_XOR: return a ^ b;
    case OP_SLL:
    case OP_SRA:
    case OP_SRL:
        if (b > 31)
            note = "shift amount taken from its low 5 bits (RISC-V)";
        return op == OP_SLL ? hw_sll(a, b) : op == OP_SRA ? hw_sra(a, b) : hw_srl(a, b);
    case OP_POW:
        if (sb < 0) {
            if (sa == 0) {
                err = "0 to a negative power";
                return 0;
            }
            if (sa == 1)
                return 1;
            if (sa == -1)
                return (b & 1) ? 0xFFFFFFFFu : 1u;
            return 0;                         /* |a| > 1: integer result 0 */
        }
        r = 1;
        while (b) {                           /* square and multiply */
            if (b & 1)
                r = mul_chk(r, a);
            b >>= 1;
            if (b)
                a = mul_chk(a, a);
        }
        return r;
    case OP_GCD:
        a = sa < 0 ? 0u - a : a;              /* magnitudes (2^31 allowed) */
        b = sb < 0 ? 0u - b : b;
        while (b) {
            r = hw_remu(a, b);
            a = b;
            b = r;
        }
        if (a == 0x80000000u)
            ovf = 1;
        return a;
    case OP_NEG:
        if (sa == INT_MIN32)
            ovf = 1;
        return 0u - a;
    case OP_NOT: return ~a;
    case OP_ABS:
        if (sa == INT_MIN32)
            ovf = 1;
        return sa < 0 ? 0u - a : a;
    case OP_SQR: return mul_chk(a, a);
    case OP_SQRT: {
        uint32_t bit = 1u << 30, res = 0;
        if (sa < 0) {
            err = "square root of a negative number";
            return 0;
        }
        while (bit > a)                       /* shift-subtract integer sqrt */
            bit >>= 2;
        while (bit) {
            if (a >= res + bit) {
                a  -= res + bit;
                res = (res >> 1) + bit;
            } else {
                res >>= 1;
            }
            bit >>= 2;
        }
        return res;
    }
    case OP_FACT:
        if (sa < 0) {
            err = "factorial of a negative number";
            return 0;
        }
        if (sa > 12) {
            ovf = 1;
            return 0;
        }
        for (r = 1; a > 1; a--)
            r = hw_mul(r, a);
        return r;
    default:
        err = "float mode only (type: float)";
        return 0;
    }
}

/* Newton-Raphson y <- (y + x / y) / 2 on the FPU, from an exponent-halving
 * first guess (< 4 % error, 5 iterations reach FP32 precision) */
static uint32_t f32_sqrt(uint32_t x)
{
    uint32_t y;
    int      i;
    if ((x & ~FP_SIGN) == 0)
        return x;                             /* +-0 */
    if (x >> 31)
        return FP_QNAN;                       /* negative */
    if (((x >> 23) & 0xFF) == 0xFF)
        return x;                             /* +Inf, NaN */
    y = (x >> 1) + 0x1FBD1DF5u;
    for (i = 0; i < 5; i++)
        y = fmul_s(F32(0.5f), fadd_s(y, fdiv_s(x, y)));
    return y;
}

static uint32_t fp_op(int op, uint32_t a, uint32_t b)
{
    switch (op) {
    case OP_VALUE: return a;
    case OP_ADD:  return fadd_s(a, b);
    case OP_SUB:  return fsub_s(a, b);
    case OP_MUL:  return fmul_s(a, b);
    case OP_DIV:  return fdiv_s(a, b);
    case OP_NEG:  return a ^ FP_SIGN;
    case OP_ABS:  return a & ~FP_SIGN;
    case OP_SQR:  return fmul_s(a, a);
    case OP_SQRT: return f32_sqrt(a);
    case OP_INV:  return fdiv_s(FP_ONE, a);
    case OP_POW: {
        int32_t  n = f2i(b);
        uint32_t r = FP_ONE, k;
        if ((b & ~FP_SIGN) != 0 &&            /* +-0 -> n = 0 */
            (((b >> 23) & 0xFF) == 0xFF || i2f(n) != b || n == 0x7FFFFFFF)) {
            err = "float power needs an integer exponent";
            return 0;
        }
        k = n < 0 ? 0u - (uint32_t)n : (uint32_t)n;
        while (k) {                           /* square and multiply */
            if (k & 1)
                r = fmul_s(r, a);
            k >>= 1;
            if (k)
                a = fmul_s(a, a);
        }
        return n < 0 ? fdiv_s(FP_ONE, r) : r;
    }
    default:
        err = "integer mode only (type: int)";
        return 0;
    }
}


/* ---------------------------------------------------------------------------
 * Line evaluation
 * ------------------------------------------------------------------------ */
static int expect_end(void)
{
    skip_ws();
    if (*p) {
        err = "unexpected character";
        return 0;
    }
    return 1;
}

static int starts_with_binop(void)
{
    skip_ws();
    switch (*p) {
    case '+': case '*': case '/': case '%': case '&': case '|': case '^':
    case '<': case '>':
        return 1;
    case '-':
        return p[1] == ' ';
    default:
        return 0;
    }
}

/* Parse the line into op, a, b. Returns 0 on a syntax error. */
static int parse_line(int *op, uint32_t *a, uint32_t *b)
{
    static const struct { const char *w; int op; } unary[] = {
        { "neg", OP_NEG }, { "abs", OP_ABS }, { "sqrt", OP_SQRT },
        { "sqr", OP_SQR }, { "inv", OP_INV }
    };
    unsigned i;

    *b = 0;
    if (match_word("gcd")) {
        *op = OP_GCD;
        return parse_operand(a) && parse_operand(b) && expect_end();
    }
    for (i = 0; i < sizeof(unary) / sizeof(unary[0]); i++) {
        if (match_word(unary[i].w)) {
            *op = unary[i].op;
            return parse_operand(a) && expect_end();
        }
    }
    skip_ws();
    if (*p == '~') {
        p++;
        *op = OP_NOT;
        return parse_operand(a) && expect_end();
    }
    if (starts_with_binop())
        *a = ans;
    else if (!parse_operand(a))
        return 0;

    skip_ws();
    if (*p == '\0') {
        *op = OP_VALUE;
        return 1;
    }
    if (*p == '!') {
        p++;
        *op = OP_FACT;
        return expect_end();
    }
    if ((*op = parse_binop()) == OP_NONE) {
        err = "expected an operator";
        return 0;
    }
    return parse_operand(b) && expect_end();
}

static void show_result(void)
{
    if (hex_view)
        fmt_hex(shown, ans);
    else
        fmt_value(shown, ans, SEG_DIGITS, 'E');
    seg_show(shown);
}

static void set_leds(int error)
{
    GPIO_LED = (mode == MODE_FP ? 0x8000u : 0) | (error ? 0x4000u : 0) |
               (ovf ? 0x2000u : 0) | (note ? 0x1000u : 0) |
               (hex_view ? 0x0800u : 0) | (ans & 0xFFu);
}

static void print_help(void)
{
    puts("binary : a + b  a - b  a * b  a / b  a ** b      (int and float)");
    puts("         a % b  a & b  a | b  a ^ b  a << b  a >> b  a >>> b  gcd a b   (int)");
    puts("unary  : neg a  abs a  sqr a  sqrt a              (int and float)");
    puts("         ~a  a!   (int)        inv a   (float)");
    puts("values : 42  -7  0x1F  ans  |  float: 1.5  2.5e-3  pi  inf  0x3F800000");
    puts("chain  : start a line with an operator to use the last result (\"- 5\", \"* 2\")");
    puts("modes  : int  float  hex  dec  clear  help");
}

static int is_cmd(const char *s, const char *c)
{
    return strcmp(s, c) == 0;
}

/* Cost of the one hardware instruction behind + - * / (integer ADD/SUB/MUL/DIV
 * and the Zfinx FADD.S/FSUB.S/FMUL.S/FDIV.S). Every instruction gets its own
 * identical straight-line probe: PERF_BEGIN, the instruction, PERF_END. A
 * probe returns the raw cycle delta; the ADD probe is the baseline, so
 *     hw cycles = 1 + (probe(op) - probe(ADD))
 * i.e. the instruction's issue slot plus whatever extra time it holds the
 * pipeline (divider iterations, FPU latency). Returns -1 for any other op. */
#define PROBE_FN(name, insn)                                                 \
    __attribute__((noinline)) static uint32_t name(uint32_t a, uint32_t b)   \
    {                                                                        \
        perf_t p;                                                            \
        PERF_BEGIN(p);                                                       \
        (void)insn(a, b);                                                    \
        PERF_END(p);                                                         \
        return p.cyc;                                                        \
    }
PROBE_FN(probe_add,  hw_add)
PROBE_FN(probe_sub,  hw_sub)
PROBE_FN(probe_mul,  hw_mul)
PROBE_FN(probe_div,  hw_div)
PROBE_FN(probe_fadd, fadd_s)
PROBE_FN(probe_fsub, fsub_s)
PROBE_FN(probe_fmul, fmul_s)
PROBE_FN(probe_fdiv, fdiv_s)

static int hw_probe(int fp, int op, uint32_t a, uint32_t b)
{
    uint32_t c, base;

    switch (op) {
    case OP_ADD: c = fp ? probe_fadd(a, b) : probe_add(a, b); break;
    case OP_SUB: c = fp ? probe_fsub(a, b) : probe_sub(a, b); break;
    case OP_MUL: c = fp ? probe_fmul(a, b) : probe_mul(a, b); break;
    case OP_DIV: c = fp ? probe_fdiv(a, b) : probe_div(a, b); break;
    default:     return -1;
    }
    base = probe_add(a, b);
    return (int)(1u + sub_sat(c, base));
}

static void process(char *s)
{
    uint32_t a, b, r;
    perf_t   pf;
    int      hw;
    int      op;
    char     buf[24];
    char    *q;

    for (q = s; *q; q++)                      /* case-insensitive */
        if (*q >= 'A' && *q <= 'Z')
            *q = (char)(*q - 'A' + 'a');
    while (*s == ' ')
        s++;
    for (q = s + strlen(s); q > s && q[-1] == ' '; q--)
        q[-1] = '\0';

    err  = 0;
    note = 0;
    ovf  = 0;

    if (!*s) {
        show_result();
        return;
    }
    if (is_cmd(s, "help") || is_cmd(s, "?")) {
        print_help();
        return;
    }
    if (is_cmd(s, "int") || is_cmd(s, "float") || is_cmd(s, "fp")) {
        int fp = s[0] != 'i';
        if (fp && mode == MODE_INT)
            ans = i2f((int32_t)ans);
        else if (!fp && mode == MODE_FP)
            ans = (uint32_t)f2i(ans);
        mode = fp ? MODE_FP : MODE_INT;
        puts(fp ? "mode: float (IEEE-754 FP32)" : "mode: int (32-bit signed)");
        seg_show(fp ? "FLOAt" : "Int");
        set_leds(0);
        return;
    }
    if (is_cmd(s, "hex") || is_cmd(s, "dec")) {
        hex_view = s[0] == 'h';
        puts(hex_view ? "display: hex" : "display: decimal");
        show_result();
        set_leds(0);
        return;
    }
    if (is_cmd(s, "clear") || is_cmd(s, "c")) {
        ans = 0;
        puts("= 0");
        show_result();
        set_leds(0);
        return;
    }

    p = s;
    if (!parse_line(&op, &a, &b)) {
        printf("error: %s\n", err);
        seg_show("Err");
        set_leds(1);
        return;
    }

    PERF_BEGIN(pf);
    r = mode == MODE_INT ? int_op(op, a, b) : fp_op(op, a, b);
    PERF_END(pf);
    pf.cyc  = sub_sat(pf.cyc,  ovh.cyc);
    pf.ins  = sub_sat(pf.ins,  ovh.ins);
    pf.br   = sub_sat(pf.br,   ovh.br);
    pf.mis  = sub_sat(pf.mis,  ovh.mis);
    pf.sdiv = sub_sat(pf.sdiv, ovh.sdiv);
    pf.slu  = sub_sat(pf.slu,  ovh.slu);
    hw  = hw_probe(mode == MODE_FP, op, a, b);

    if (err) {
        printf("error: %s\n", err);
        seg_show("Err");
        set_leds(1);
        return;
    }
    ans = r;
    if (mode == MODE_INT) {
        printf("= %d\n", (int32_t)r);
        printf("  int32 0x%08x | %u cycles", r, pf.cyc);
        if (hw >= 0)
            printf(" | hw op: %d cycle%s", hw, hw == 1 ? "" : "s");
        putchar('\n');
    } else {
        fmt_value(buf, r, UART_DIGITS, 'e');
        printf("= %s\n", buf);
        printf("  fp32 0x%08x | %u cycles", r, pf.cyc);
        if (hw >= 0)
            printf(" | hw op: %d cycle%s", hw, hw == 1 ? "" : "s");
        putchar('\n');
    }
    /* Same window as the cycle count; parsed by the desktop app (gui/) */
    printf("  perf: inst=%u br=%u mis=%u div=%u lu=%u\n",
           pf.ins, pf.br, pf.mis, pf.sdiv, pf.slu);
    if (note)
        printf("  note: %s\n", note);
    if (ovf) {
        const char *o = "OVErFLO";
        puts("  overflow: result does not fit in 32 bits");
        for (q = shown; (*q++ = *o++);)
            ;
        seg_show(shown);
        set_leds(0);
        return;
    }
    show_result();
    set_leds(0);
}

/* ---------------------------------------------------------------------------
 * Input: PS/2 keyboard FIFO and UART receiver, polled
 * ------------------------------------------------------------------------ */
static int read_key(void)
{
    for (;;) {
        uint32_t k = KBD_DATA;
        if (k & KBD_VALID)
            return (int)(k & 0xFFu);
        if (UART_STATUS & UART_RX_VALID)
            return (int)(UART_RX_DATA & 0xFFu);
    }
}

int main(void)
{
    char line[LINE_MAX + 1];
    int  len = 0, last = 0;

    mode     = MODE_INT;
    ans      = 0;
    GPIO_LED = 0;
    perf_calibrate();
    seg_show("CALC Int");
    fmt_value(shown, 0, SEG_DIGITS, 'E');
    puts("\nRV32IM + FP32 calculator (type help)");
    printf("> ");

    for (;;) {
        int c = read_key();
        if (c == '\n' && last == '\r') {     /* CR LF from a terminal */
            last = c;
            continue;
        }
        last = c;
        if (c == '\r' || c == '\n') {
            putchar('\n');
            line[len] = '\0';
            process(line);
            len = 0;
            printf("> ");
        } else if (c == 0x08 || c == 0x7F) {
            if (len) {
                len--;
                printf("\b \b");
            }
            line[len] = '\0';
            if (len)
                seg_show(line);
            else
                seg_show(shown);
        } else if (c == 0x1B) {
            len = 0;
            printf(" (cleared)\n> ");
            seg_show(shown);
        } else if (c >= ' ' && c < 0x7F && len < LINE_MAX) {
            line[len++] = (char)c;
            line[len]   = '\0';
            putchar(c);
            seg_show(line);
        }
    }
}










