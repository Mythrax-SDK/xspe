/* SPDX-License-Identifier: GPL-3.0-or-later */
/* tools/xcc's bitcode, a word a line: a loop, a call, a frame, an object */
#include <stdint.h>

static const uint8_t table[4] = {10, 20, 30, 250};

static uint32_t
sum(const uint8_t *p, unsigned long n)
{
	uint32_t s = 0;
	unsigned long i;

	for (i = 0; i < n; i++)
		s += p[i];
	return s;
}

int32_t
answer(void)
{
	return (int32_t)sum(table, 4) + (int8_t)table[3] / 3;
}
