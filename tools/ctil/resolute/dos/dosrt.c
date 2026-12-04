/* dosrt.c - the C library functions a freestanding DOS program needs: the generated C and the
 * resolutes call memcpy, memset, memmove, memcmp and strlen (C99 7.21), and abort. The
 * compiler also emits calls to memcpy and memset for struct copies and clears. Floating-point
 * functions (math.h) come from the host's 32-bit libm.a and the 64-bit integer helpers
 * (__udivdi3 ...) from its libcompiler_rt.a, linked as archives (tools/dosload/dosprog.cmake);
 * the few math.h functions FreeBSD keeps in its libc instead (fabs, ldexp, modf) are here.
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
#include <math.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "dos.h"

void *memcpy(void *restrict d, const void *restrict s, size_t n)
{
	unsigned char *a = d;
	const unsigned char *b = s;
	size_t w = n >> 2;
	/* rep movsl, then the bytes left (an i486 has no faster copy) */
	__asm__ __volatile__("rep movsl" : "+D"(a), "+S"(b), "+c"(w) : : "memory");
	n &= 3;
	while (n--)
		*a++ = *b++;
	return d;
}

void *memmove(void *d, const void *s, size_t n)
{
	unsigned char *a = d;
	const unsigned char *b = s;
	if (a == b || n == 0)
		return d;
	if (a < b || a >= b + n)
		return memcpy(d, s, n);
	while (n--)
		a[n] = b[n];
	return d;
}

void *memset(void *d, int c, size_t n)
{
	unsigned char *a = d;
	uint32_t v = (unsigned char)c * 0x01010101u;
	size_t w = n >> 2;
	__asm__ __volatile__("rep stosl" : "+D"(a), "+c"(w) : "a"(v) : "memory");
	n &= 3;
	while (n--)
		*a++ = (unsigned char)c;
	return d;
}

int memcmp(const void *x, const void *y, size_t n)
{
	const unsigned char *a = x, *b = y;
	for (; n; n--, a++, b++)
		if (*a != *b)
			return *a - *b;
	return 0;
}

size_t strlen(const char *s)
{
	const char *p = s;
	while (*p)
		p++;
	return (size_t)(p - s);
}

int strcmp(const char *a, const char *b)
{
	while (*a && *a == *b)
		a++, b++;
	return (unsigned char)*a - (unsigned char)*b;
}

int strncmp(const char *a, const char *b, size_t n)
{
	for (; n; n--, a++, b++) {
		if (*a != *b)
			return (unsigned char)*a - (unsigned char)*b;
		if (!*a)
			return 0;
	}
	return 0;
}

void abort(void) { dos_fatal("abort", "a resolute"); }

/* libm's error reporting (FreeBSD's msun sets errno on a domain error) */
int errno;
int *__error(void) { return &errno; }

/* C99 7.12.7.2: |x|, the sign bit cleared */
double fabs(double x)
{
	uint64_t b;
	memcpy(&b, &x, 8);
	b &= ~(1ull << 63);
	memcpy(&x, &b, 8);
	return x;
}

/* C99 7.12.6.6: x * 2^n (scalbn of libm: FLT_RADIX is 2) */
double ldexp(double x, int n) { return scalbn(x, n); }

/* C99 7.12.6.12: the integral part to *ip (truncated, with x's sign), the fraction returned */
double modf(double x, double *ip)
{
	double t = trunc(x);
	*ip = t;
	return x - t == x - t ? x - t : copysign(0.0, x); /* (inf - inf: NaN for an infinite x) */
}

/* the stack protector of the host's libm.a (FreeBSD builds it with -fstack-protector): its guard
 * word and its failure, a fatal error */
uintptr_t __stack_chk_guard = 0x2F6D3E41u;
__attribute__((noreturn)) void __stack_chk_fail(void);
void __stack_chk_fail(void) { dos_fatal("a smashed stack", "the stack protector"); }
