/* SPDX-License-Identifier: GPL-3.0-or-later */
/* tools/xcc refuses a member a struct does not have, with its place */
struct point {
	int x, y;
};

int
third(struct point *p)
{
	return p->z;
}
