/* SPDX-License-Identifier: GPL-3.0-or-later */
/* tools/xcc's tree: declarations, each statement, each kind of expression */
#include <stdint.h>

#define SCALE(x) ((x) << SHIFT)
#define SHIFT 3

typedef struct point {
	int32_t x, y;
} point;

enum colour { RED, GREEN = 4, BLUE };

static const uint8_t table[4] = {1, 2, 3, 4};
static point origin = {.x = 1, .y = -1};

static uint32_t
sum(const uint8_t *p, unsigned long n)
{
	uint32_t s = 0;
	unsigned long i;

	for (i = 0; i < n; i++)
		s += p[i];
	return s;
}

int
walk(point *p, enum colour c, double f)
{
	int k = 0;

	while (p->x > 0 && k < 8) {
		p->x -= SCALE(1);
		k++;
	}
	do {
		p->y = p->y * 3 / 2 % 7;
	} while (--k);
	switch (c) {
	case RED:
		return (int)sum(table, sizeof table);
	case GREEN:
	case BLUE:
		break;
	default:
		goto out;
	}
	if (f > 1.5f || !p)
		k = origin.x ? ~k : -k;
	else
		k = (int)(f * 2) ^ (c == BLUE);
out:
	return k, *&k;
}
