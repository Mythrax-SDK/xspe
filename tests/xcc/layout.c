/* SPDX-License-Identifier: GPL-3.0-or-later */
/* tools/xcc's types: what the target decides, as sizeof and _Alignof give it */
struct mixed {
	char c;
	long l;
	short s;
	void *p;
	unsigned bits : 3, more : 9;
};

union both {
	long double ld;
	char bytes[3];
};

unsigned long sizes[] = {
	sizeof(char), sizeof(short), sizeof(int), sizeof(long),
	sizeof(long long), sizeof(void *), sizeof(float), sizeof(double),
	sizeof(long double), sizeof(struct mixed), _Alignof(struct mixed),
	sizeof(union both), sizeof(sizeof(int)), sizeof((char *)0 - (char *)0)
};

int char_is_signed = (char)-1 < 0;
long wide = 2147483648;
unsigned long hex = 0x80000000;

#include <stddef.h>
#include <stdint.h>
#include <limits.h>

size_t a_size = SIZE_MAX;
ptrdiff_t a_difference;
intptr_t a_pointer = INTPTR_MAX;
int64_t a_quad = INT64_C(-1);
uint32_t a_word = UINT32_MAX;
long a_long = LONG_MAX;
int a_char = CHAR_MIN;
