/* SPDX-License-Identifier: GPL-3.0-or-later */
/* tools/xcc's lowering: check(k) is one answer of each kind of expression and
 * statement the bitcode has so far. tests/xcc/lower.lisp calls check for each
 * k and prints what r0 holds. The same file built by a C compiler gives the
 * values the golden file was checked against. */
#include <stdint.h>

struct point {
	int32_t x, y;
	uint8_t tag;
};

enum { FIRST = 3, SECOND };

static const uint8_t table[6] = {10, 20, 30, 250, 7, 9};
static int16_t grid[2][3] = {{1, -2, 3}, {-4, 5, -6}};
static struct point origin = {100, -100, 5};
static uint64_t big = 0x123456789ABCDEF0;
static int32_t counter;

static uint32_t
sum(const uint8_t *p, unsigned long n)
{
	uint32_t s = 0;
	unsigned long i;

	for (i = 0; i < n; i++)
		s += p[i];
	return s;
}

static int32_t
fact(int32_t n)
{
	return n <= 1 ? 1 : n * fact(n - 1);
}

static int64_t
mix(int8_t a, uint16_t b, int32_t c, int64_t d)
{
	return (a * b - c) * d;
}

static void
move(struct point *p, int32_t dx, int32_t dy)
{
	p->x += dx;
	p->y -= dy;
	p->tag++;
}

static int32_t
kind(int32_t v)
{
	int32_t r = 0;

	switch (v) {
	case -1:
		r = 11;
		break;
	case FIRST:
		r = 22;
		/* into the next */
	case SECOND:
		r += 33;
		break;
	default:
		r = 44;
	}
	return r;
}

static uint32_t
collatz(uint32_t n)
{
	uint32_t steps = 0;

	while (n != 1) {
		if (n % 2 == 0)
			n /= 2;
		else
			n = 3 * n + 1;
		steps++;
		if (steps > 1000)
			break;
	}
	return steps;
}

static int32_t
twice(int32_t (*f)(int32_t), int32_t v)
{
	return f(f(v));
}

static uint32_t
length(const char *s)
{
	uint32_t n = 0;

	while (*s++)
		n++;
	return n;
}

static const char msg[] = "x\x41\101\0z";
static char three[3] = "abc";

static int32_t
next(void)
{
	return ++counter;
}

uint64_t
check(uint32_t k)
{
	struct point p = {7, 8};
	int32_t a[5] = {5, 4, 3};
	int32_t *q = a + 1;
	int8_t sc = -6;
	uint8_t uc = 200;
	int16_t ss = -300;
	int32_t i, n;
	_Bool flag;
	char buf[8] = "ab\n";

	switch (k) {
	case 0: return sum(table, 4);
	case 1: return (uint64_t)(sc / 3);
	case 2: return (uint32_t)(sc / 3);
	case 3: return uc + uc;
	case 4: return (uint8_t)(uc + uc);
	case 5: return (uint64_t)(ss >> 2);
	case 6: return (uint16_t)ss >> 2;
	case 7: return (uint64_t)fact(10);
	case 8: return (uint64_t)mix(-3, 40000, 7, -5);
	case 9: move(&p, 3, 10); return (uint32_t)(p.x * 1000 + p.y * 10 + p.tag);
	case 10: return (uint64_t)kind(-1) * 1000000 + kind(3) * 10000 + kind(4) * 100 + kind(9);
	case 11: return collatz(27);
	case 12: return (uint64_t)twice(fact, 3);
	case 13: return (uint64_t)(grid[1][0] * grid[0][1] + grid[1][2]);
	case 14: return (uint64_t)(origin.x + origin.y + origin.tag);
	case 15: return big >> 4 ^ big << 60;
	case 16: return (uint64_t)(q[1] + *q + q[-1] + a[4]);
	case 17: return (uint64_t)(&a[4] - q);
	case 18: n = 0; for (i = 1; i < 10; i++) { if (i == 3) continue; if (i == 8) break; n += i; } return (uint64_t)n;
	case 19: n = 5; do n += n; while (n < 100); return (uint64_t)n;
	case 20: n = next(); n += next() * 10; n += next() * 100; return (uint64_t)n;
	case 21: flag = 256; return (uint64_t)flag + !uc + !!ss * 10;
	case 22: return (uint64_t)((sc < uc) + (sc < 0u) * 10 + ((int64_t)sc < (int64_t)ss) * 100);
	case 23: return (uint64_t)(-ss) + (uint32_t)~uc;
	case 24: i = 7; n = i++ + ++i; return (uint64_t)(n * 10 + i--);
	case 25: return (uint64_t)((1 && sc) + (0 || uc) * 2 + (0 && next()) * 4 + (uc ? ss : sc));
	case 26: a[2] *= 7; a[2] -= 1; a[2] <<= 3; a[2] %= 37; a[2] |= 64; return (uint64_t)a[2];
	case 27: return (uint64_t)((int32_t)0x80000000 / -1 == 0) + (uint64_t)(7 / -2) + (uint64_t)(-7 % 3);
	case 28: return sizeof(struct point) * 100 + sizeof a + (uint64_t)(uintptr_t)(q - a);
	case 29: return (uint64_t)(counter, sc * ss);
	case 30: return (uint64_t)(int16_t)40000 + (uint64_t)(uint32_t)-1 + (int8_t)uc;
	case 31: return 0x8000000000000000 / 3 + (uint64_t)((int64_t)-9000000000 / 7);
	case 32: return length("hello, \"C\"\t!") * 100000 + length(buf) * 10000 + sizeof msg * 1000 +
	    (uint64_t)msg[1] + "abc"[2] + sizeof "a\\b" * 100 + (uint64_t)three[2] + (uint64_t)buf[7];
	case 33: i = 3; n = 4; return (uint64_t)(fact(i) + i * 100 + fact(n + i) % 1000 * 1000 + twice(fact, i) + n);
	case 34: n = 0; for (i = 0; i < 4; i++) { int32_t sq = i * i; n += fact(sq % 5) + sq; } return (uint64_t)(n + i);
	case 35: { uint64_t acc = 1; uint8_t j; for (j = 250; j != 4; j++) acc = acc * 31 + j; return acc + length(msg) + j; }
	}
	return 0xDEAD;
}
