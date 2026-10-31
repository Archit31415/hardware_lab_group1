/* ===========================================================================
 * soc_lib.c - runtime library for programs on the RV32IMF SoC:
 *   UART console printing, FP32 conversion / printing, MAC driver
 *   (declared in soc_io.h), and the freestanding memcpy / memset /
 *   memmove / memcmp that GCC may call for struct copies and array
 *   initialisation even with -fno-builtin.
 * Kept out of line (not static inline) so every program stays small.
 * ======================================================================== */
#include <stddef.h>
#include "soc_io.h"

/* ---- UART console ------------------------------------------------------------ */
void uart_puts(const char *s)
{
    while (*s)
        uart_putc(*s++);
}

void uart_puthex(uint32_t val)        /* 0x%08x */
{
    uart_puts("0x");
    for (int i = 28; i >= 0; i -= 4)
        uart_putc("0123456789abcdef"[(val >> i) & 0xFu]);
}

void uart_putuint(uint32_t val)
{
    char buf[10];
    int  n = 0;
    do {
        buf[n++] = (char)('0' + val % 10u);
        val /= 10u;
    } while (val);
    while (n)
        uart_putc(buf[--n]);
}

void uart_putint(int val)
{
    if (val < 0) {
        uart_putc('-');
        uart_putuint(0u - (uint32_t)val);
    } else {
        uart_putuint((uint32_t)val);
    }
}

/* "label: value\n" helpers for reports */
void report_uint(const char *label, uint32_t v)
{
    uart_puts(label);
    uart_putuint(v);
    uart_putc('\n');
}

void report_int(const char *label, int v)
{
    uart_puts(label);
    uart_putint(v);
    uart_putc('\n');
}

/* Prints num/den as "x.yy" (e.g. a speedup factor) */
void uart_putratio(uint32_t num, uint32_t den)
{
    if (den == 0) {
        uart_puts("inf");
        return;
    }
    while (num > 0xFFFFFFFFu / 100u) {      /* keep num * 100 in 32 bits */
        num >>= 1;
        den >>= 1;
    }
    if (den == 0)
        den = 1;
    uint32_t r100 = num * 100u / den;
    uart_putuint(r100 / 100u);
    uart_putc('.');
    uart_putc((char)('0' + (r100 / 10u) % 10u));
    uart_putc((char)('0' + r100 % 10u));
}

/* Prints part/whole as a percentage "xx.y%" */
void uart_putpercent(uint32_t part, uint32_t whole)
{
    if (whole == 0) {
        uart_puts("n/a");
        return;
    }
    while (part > 0xFFFFFFFFu / 1000u) {    /* keep part * 1000 in 32 bits */
        part >>= 1;
        whole >>= 1;
    }
    uint32_t p10 = part * 1000u / whole;
    uart_putuint(p10 / 10u);
    uart_putc('.');
    uart_putc((char)('0' + p10 % 10u));
    uart_putc('%');
}

/* ---- FP32 conversion / printing ------------------------------------------------- */
/* int -> FP32 (round to nearest even), integer-only code */
uint32_t i2f(int32_t v)
{
    if (v == 0)
        return 0;
    uint32_t sign = v < 0 ? 0x80000000u : 0;
    uint32_t m    = v < 0 ? 0u - (uint32_t)v : (uint32_t)v;
    int      p    = 31;
    while (!(m >> p))
        p--;
    uint32_t exp = 127u + (uint32_t)p, mant;
    if (p <= 23) {
        mant = m << (23 - p);
    } else {
        int      sh   = p - 23;
        uint32_t rem  = m & ((1u << sh) - 1u);
        uint32_t half = 1u << (sh - 1);
        mant = m >> sh;
        if (rem > half || (rem == half && (mant & 1u)))
            mant++;
        if (mant >> 24) {
            mant >>= 1;
            exp++;
        }
    }
    return sign | (exp << 23) | (mant & 0x7FFFFFu);
}

/* FP32 -> int, truncating toward zero (saturates on overflow / NaN) */
int32_t f2i(uint32_t x)
{
    int exp = (int)((x >> 23) & 0xFFu);
    if (exp < 127)
        return 0;
    if (exp >= 158)
        return (x >> 31) ? (int32_t)0x80000000u : 0x7FFFFFFF;
    uint32_t m = 0x800000u | (x & 0x7FFFFFu);
    int      e = exp - 127;
    uint32_t v = e >= 23 ? m << (e - 23) : m >> (23 - e);
    return (x >> 31) ? -(int32_t)v : (int32_t)v;
}

/* Prints an FP32 value as "-12.3456" (4 decimals, truncated), Inf / NaN */
void uart_putf32(uint32_t x)
{
    if (((x >> 23) & 0xFFu) == 0xFFu) {
        uart_puts((x & 0x7FFFFFu) ? "NaN" : (x >> 31) ? "-Inf" : "+Inf");
        return;
    }
    if (x >> 31) {
        uart_putc('-');
        x &= 0x7FFFFFFFu;
    }
    int32_t  ip   = f2i(x);
    uint32_t frac = f2i(fmul_s(fsub_s(x, i2f(ip)), 0x461C4000u));   /* * 10000.0 */
    uart_putint(ip);
    uart_putc('.');
    uart_putc((char)('0' + (frac / 1000u) % 10u));
    uart_putc((char)('0' + (frac / 100u) % 10u));
    uart_putc((char)('0' + (frac / 10u) % 10u));
    uart_putc((char)('0' + frac % 10u));
}

/* ---- MAC accelerator ------------------------------------------------------------- */
uint32_t mac_run(const void *a, const void *b, uint32_t n, uint32_t ctrl)
{
    *MAC_A_BASE = (uint32_t)(uintptr_t)a;
    *MAC_B_BASE = (uint32_t)(uintptr_t)b;
    *MAC_LEN    = n;
    *MAC_CTRL   = ctrl | MAC_START;
    while (!(*MAC_STATUS & MAC_DONE))
        ;
    return *MAC_RESULT;
}

/* ---- Freestanding C library ------------------------------------------------------ */

void *memcpy(void *dst, const void *src, size_t n)
{
    unsigned char       *d = dst;
    const unsigned char *s = src;
    while (n--)
        *d++ = *s++;
    return dst;
}

void *memmove(void *dst, const void *src, size_t n)
{
    unsigned char       *d = dst;
    const unsigned char *s = src;
    if (d < s) {
        while (n--)
            *d++ = *s++;
    } else {
        while (n--)
            d[n] = s[n];
    }
    return dst;
}

void *memset(void *dst, int c, size_t n)
{
    unsigned char *d = dst;
    while (n--)
        *d++ = (unsigned char)c;
    return dst;
}

int memcmp(const void *a, const void *b, size_t n)
{
    const unsigned char *p = a, *q = b;
    for (; n; n--, p++, q++)
        if (*p != *q)
            return *p - *q;
    return 0;
}
