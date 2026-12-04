/* SPDX-License-Identifier: GPL-3.0-or-later */
/*
 * cc: memory, string buffers and interned names (from ucas's util.c,
 * [UCAS-CFRONT]), and the targets.
 */
#include <stdlib.h>
#include <string.h>

#include "cc.h"

void *
xmalloc(size_t n)
{
	void *p = malloc(n ? n : 1);

	if (p == NULL) {
		fprintf(stderr, "xcc: out of memory\n");
		exit(2);
	}
	return p;
}

void *
xcalloc(size_t n, size_t sz)
{
	void *p = calloc(n ? n : 1, sz ? sz : 1);

	if (p == NULL) {
		fprintf(stderr, "xcc: out of memory\n");
		exit(2);
	}
	return p;
}

void *
xrealloc(void *p, size_t n)
{
	p = realloc(p, n ? n : 1);
	if (p == NULL) {
		fprintf(stderr, "xcc: out of memory\n");
		exit(2);
	}
	return p;
}

uint32_t
newcap(uint32_t cap, uint32_t need)
{
	if (cap >= need)
		return cap;
	if (cap == 0)
		cap = 64;
	while (cap < need)
		cap *= 2;
	return cap;
}

/* ---- string buffers ---- */

static void
sb_reserve(struct sbuf *b, size_t extra)
{
	if (b->n + extra + 1 <= b->cap)
		return;
	if (b->cap == 0)
		b->cap = 64;
	while (b->n + extra + 1 > b->cap)
		b->cap *= 2;
	b->p = xrealloc(b->p, b->cap);
}

void
sb_putc(struct sbuf *b, int c)
{
	sb_reserve(b, 1);
	b->p[b->n++] = (char)c;
	b->p[b->n] = 0;
}

void
sb_puts(struct sbuf *b, const char *s)
{
	size_t n = strlen(s);

	sb_reserve(b, n);
	memcpy(b->p + b->n, s, n + 1);
	b->n += n;
}

void
sb_printf(struct sbuf *b, const char *fmt, ...)
{
	va_list ap;
	int n;

	va_start(ap, fmt);
	n = vsnprintf(NULL, 0, fmt, ap);
	va_end(ap);
	if (n < 0)
		return;
	sb_reserve(b, (size_t)n);
	va_start(ap, fmt);
	vsnprintf(b->p + b->n, (size_t)n + 1, fmt, ap);
	va_end(ap);
	b->n += (size_t)n;
}

void
sb_clear(struct sbuf *b)
{
	b->n = 0;
	if (b->p)
		b->p[0] = 0;
}

const char *
sb_str(struct sbuf *b)
{
	if (b->p == NULL)
		sb_reserve(b, 0), b->p[0] = 0;
	return b->p;
}

/* ---- interned names ---- */

static char **syms;
static uint32_t nsyms, symcap;
static uint32_t *symht;
static uint32_t symhtcap;

static uint32_t
fnv(const char *s, size_t n)
{
	uint32_t h = 2166136261u;
	size_t i;

	for (i = 0; i < n; i++)
		h = (h ^ (unsigned char)s[i]) * 16777619u;
	return h;
}

static void
sym_rehash(void)
{
	uint32_t i, j;

	free(symht);
	symhtcap = symhtcap ? symhtcap * 2 : 256;
	symht = xcalloc(symhtcap, sizeof *symht);
	for (i = 0; i < nsyms; i++) {
		j = fnv(syms[i], strlen(syms[i])) & (symhtcap - 1);
		while (symht[j])
			j = (j + 1) & (symhtcap - 1);
		symht[j] = i + 1;
	}
}

uint32_t
sym_intern(const char *s, size_t n)
{
	uint32_t j;

	/* id 0 is the empty name: 0 reads as "no name" */
	if (nsyms == 0 && n > 0)
		(void)sym_intern("", 0);
	if ((nsyms + 1) * 2 > symhtcap)
		sym_rehash();
	j = fnv(s, n) & (symhtcap - 1);
	while (symht[j]) {
		const char *t = syms[symht[j] - 1];
		if (strlen(t) == n && memcmp(t, s, n) == 0)
			return symht[j] - 1;
		j = (j + 1) & (symhtcap - 1);
	}
	if (nsyms == symcap) {
		symcap = newcap(symcap, nsyms + 1);
		syms = xrealloc(syms, symcap * sizeof *syms);
	}
	syms[nsyms] = xmalloc(n + 1);
	memcpy(syms[nsyms], s, n);
	syms[nsyms][n] = 0;
	symht[j] = ++nsyms;
	return nsyms - 1;
}

uint32_t
sym_cstr(const char *s)
{
	return sym_intern(s, strlen(s));
}

const char *
sym_str(uint32_t id)
{
	return id < nsyms ? syms[id] : "?";
}

/* ---- integers ---- */

int64_t
int_norm(ty_t t, int64_t v)
{
	int w = TYW(t);
	uint64_t x, m;

	switch (TYK(t)) {
	case K_BOOL:
		return v & 1;
	case K_UINT:
		if (w >= 64)
			return v;
		return (int64_t)((uint64_t)v & ((1ULL << w) - 1));
	case K_SINT:
		if (w >= 64)
			return v;
		m = 1ULL << (w - 1);
		x = (uint64_t)v & ((1ULL << w) - 1);
		return (int64_t)((x ^ m) - m);
	}
	return v;
}

/* ---- targets ---- */

static const char *const x86_64_predef[] = {
	"__x86_64__", "1", "__x86_64", "1", "__amd64__", "1", NULL
};
static const char *const aarch64_predef[] = {
	"__aarch64__", "1", NULL
};
static const char *const mipsel_predef[] = {
	"__mips__", "1", "__mips", "1", "_MIPSEL", "1", "__MIPSEL__", "1", NULL
};
static const char *const arm_predef[] = {
	"__arm__", "1", "__ARMEL__", "1", NULL
};
/* short, int, long, long long, pointer, long double, the greatest
 * alignment, char signed, big-endian */
static const struct cc_target targets[] = {
	/* [SYSV-AMD64] figure 3.1: LP64, char signed, long double the x87
	 * extended format in 16 bytes */
	{"x86_64-sysv", 2, 4, 8, 8, 8, 16, 16, 1, 0, x86_64_predef},
	/* [AAPCS64] 10.1: LP64, plain char unsigned, long double binary128 */
	{"aarch64-aapcs", 2, 4, 8, 8, 8, 16, 16, 0, 0, aarch64_predef},
	/* [MIPS-O32] the o32 ABI, little-endian: ILP32, long long and
	 * double aligned to 8, char signed, long double the double */
	{"mipsel-o32", 2, 4, 4, 8, 4, 8, 8, 1, 0, mipsel_predef},
	/* [AAPCS32] 7.1: ILP32, plain char unsigned, long long and double
	 * aligned to 8, long double the double */
	{"arm-aapcs", 2, 4, 4, 8, 4, 8, 8, 0, 0, arm_predef},
};

const struct cc_target *
cc_target_nth(int i)
{
	return i >= 0 && (size_t)i < sizeof targets / sizeof targets[0] ?
	    &targets[i] : NULL;
}

const struct cc_target *
cc_target_find(const char *name)
{
	size_t i;

	for (i = 0; i < sizeof targets / sizeof targets[0]; i++)
		if (strcmp(targets[i].name, name) == 0)
			return &targets[i];
	return NULL;
}

char *
xstrdup(const char *s)
{
	size_t n = strlen(s) + 1;

	return memcpy(xmalloc(n), s, n);
}
