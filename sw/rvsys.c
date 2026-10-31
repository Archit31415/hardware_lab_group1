/* ===========================================================================
 * rvsys.c - minimal bare-metal runtime (UART console, printf, MAC helper,
 *           mem/str helpers).
 * ======================================================================== */
#include "rvsys.h"

int putchar(int c)
{
    while (UART_STATUS & UART_TX_BUSY)
        ;
    UART_TX_DATA = (uint32_t)(unsigned char)c;
    return c;
}

int getchar(void)
{
    while (!(UART_STATUS & UART_RX_VALID))
        ;
    return (int)(UART_RX_DATA & 0xFFu);
}

int32_t mac_dot(const int32_t *a, const int32_t *b, uint32_t n)
{
    MAC_A_BASE = (uint32_t)(uintptr_t)a;
    MAC_B_BASE = (uint32_t)(uintptr_t)b;
    MAC_LEN    = n;
    MAC_CTRL   = MAC_CTRL_START;
    while (!(MAC_STATUS & MAC_STATUS_DONE))
        ;
    return (int32_t)MAC_RESULT;
}

uint32_t mac_dot_f32(const uint32_t *a, const uint32_t *b, uint32_t n)
{
    MAC_A_BASE = (uint32_t)(uintptr_t)a;
    MAC_B_BASE = (uint32_t)(uintptr_t)b;
    MAC_LEN    = n;
    MAC_CTRL   = MAC_CTRL_START | MAC_CTRL_FP;
    while (!(MAC_STATUS & MAC_STATUS_DONE))
        ;
    return MAC_RESULT;
}

uint32_t i2f(int32_t v)
{
    if (v == 0)
        return 0;
    uint32_t sign = v < 0 ? 0x80000000u : 0;
    uint32_t m    = v < 0 ? 0u - (uint32_t)v : (uint32_t)v;
    int      p    = 31;
    while (!(m >> p))
        p--;                                    /* position of the leading 1 */
    uint32_t exp = 127 + p, mant;
    if (p <= 23) {
        mant = m << (23 - p);
    } else {                                    /* more than 24 bits: round */
        int      sh   = p - 23;
        uint32_t rem  = m & ((1u << sh) - 1);
        uint32_t half = 1u << (sh - 1);
        mant = m >> sh;
        if (rem > half || (rem == half && (mant & 1)))
            mant++;
        if (mant >> 24) {
            mant >>= 1;
            exp++;
        }
    }
    return sign | (exp << 23) | (mant & 0x7FFFFFu);
}

int32_t f2i(uint32_t x)
{
    int exp = (x >> 23) & 0xFF;
    if (exp < 127)
        return 0;                               /* |x| < 1 */
    if (exp >= 158)
        return (x >> 31) ? (int32_t)0x80000000 : 0x7FFFFFFF;
    uint32_t m = 0x800000u | (x & 0x7FFFFFu);
    int      e = exp - 127;
    uint32_t v = e >= 23 ? m << (e - 23) : m >> (23 - e);
    return (x >> 31) ? -(int32_t)v : (int32_t)v;
}

void print_f32(const char *label, uint32_t x)
{
    uint32_t bits = x;
    printf("%s = ", label);
    if (((x >> 23) & 0xFF) == 0xFF) {
        printf((x & 0x7FFFFF) ? "NaN" : (x >> 31) ? "-Inf" : "+Inf");
    } else {
        if (x >> 31) {
            putchar('-');
            x &= 0x7FFFFFFFu;                   /* absolute value */
        }
        int32_t  ip   = f2i(x);
        uint32_t frac = fsub_s(x, i2f(ip));     /* fractional part */
        printf("%d.%04d", ip, f2i(fmul_s(frac, F32(10000.0f))));
    }
    printf("   (0x%08x)\n", bits);
}

int puts(const char *s)
{
    while (*s)
        putchar(*s++);
    putchar('\n');
    return 0;
}

uint32_t rdcycle(void)
{
    return PERF_CYCLES;
}

static void print_uint(uint32_t v, unsigned base, int upper, int width, char pad)
{
    const char *digits = upper ? "0123456789ABCDEF" : "0123456789abcdef";
    char buf[32];
    int  n = 0;

    do {
        buf[n++] = digits[v % base];
        v /= base;
    } while (v);
    while (n < width && n < (int)sizeof(buf))
        buf[n++] = pad;
    while (n)
        putchar(buf[--n]);
}

int printf(const char *fmt, ...)
{
    va_list ap;
    va_start(ap, fmt);

    for (; *fmt; fmt++) {
        if (*fmt != '%') {
            putchar(*fmt);
            continue;
        }
        fmt++;
        char pad = ' ';
        int  width = 0;
        if (*fmt == '0') {
            pad = '0';
            fmt++;
        }
        while (*fmt >= '0' && *fmt <= '9')
            width = width * 10 + (*fmt++ - '0');
        while (*fmt == 'l')
            fmt++;

        switch (*fmt) {
        case 'd':
        case 'i': {
            int32_t v = va_arg(ap, int32_t);
            if (v < 0) {
                putchar('-');
                if (width)
                    width--;
                print_uint((uint32_t)(-(v + 1)) + 1u, 10, 0, width, pad);
            } else {
                print_uint((uint32_t)v, 10, 0, width, pad);
            }
            break;
        }
        case 'u': print_uint(va_arg(ap, uint32_t), 10, 0, width, pad); break;
        case 'x': print_uint(va_arg(ap, uint32_t), 16, 0, width, pad); break;
        case 'X': print_uint(va_arg(ap, uint32_t), 16, 1, width, pad); break;
        case 'p':
            putchar('0');
            putchar('x');
            print_uint((uint32_t)(uintptr_t)va_arg(ap, void *), 16, 0, 8, '0');
            break;
        case 'c': putchar(va_arg(ap, int)); break;
        case 's': {
            const char *s = va_arg(ap, const char *);
            if (!s)
                s = "(null)";
            while (*s)
                putchar(*s++);
            break;
        }
        case '%': putchar('%'); break;
        case '\0': fmt--; break;
        default:
            putchar('%');
            putchar(*fmt);
            break;
        }
    }

    va_end(ap);
    return 0;
}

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
    const unsigned char *x = a, *y = b;
    for (; n; n--, x++, y++)
        if (*x != *y)
            return *x - *y;
    return 0;
}

size_t strlen(const char *s)
{
    size_t n = 0;
    while (s[n])
        n++;
    return n;
}

int strcmp(const char *a, const char *b)
{
    while (*a && *a == *b) {
        a++;
        b++;
    }
    return (unsigned char)*a - (unsigned char)*b;
}
