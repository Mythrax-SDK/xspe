/* SPDX-License-Identifier: GPL-3.0-or-later */
/*
 * cc: the command line.
 *
 *   xcc [-t TARGET] --tree FILE.c    the tree, a node a line, no handles
 *   xcc --targets                    the targets it knows
 */
#include <stdlib.h>
#include <string.h>

#include "cc.h"

static const char *const kind_name[CA_NKIND] = {
	"num", "fnum", "charlit", "str", "id", "call", "index", "member",
	"arrow", "postinc", "postdec", "preinc", "predec", "addr", "deref",
	"plus", "neg", "bnot", "lnot", "sizeof-e", "sizeof-t", "cast", "bin",
	"land", "lor", "cond", "assign", "comma", "compound", "init",
	"block", "expr", "if", "while", "do", "for", "return", "break",
	"continue", "goto", "label", "switch", "case", "default", "decl",
	"empty", "func", "gdecl", "typedef"
};

/* which of a, b, c, d are nodes: one bit each; lists apart */
static unsigned
children(int k)
{
	switch (k) {
	case CA_INDEX: case CA_BIN: case CA_LAND: case CA_LOR: case CA_ASSIGN:
	case CA_COMMA: case CA_WHILE: case CA_DO: case CA_SWITCH:
		return 3;
	case CA_COND: case CA_IF:
		return 7;
	case CA_FOR:
		return 15;
	case CA_NUM: case CA_FNUM: case CA_CHARLIT: case CA_STR: case CA_ID:
	case CA_SIZEOF_T: case CA_BREAK: case CA_CONTINUE: case CA_GOTO:
	case CA_EMPTY: case CA_TYPEDEF: case CA_INIT: case CA_BLOCK:
		return 0;
	}
	return 1;
}

static void
op_text(struct sbuf *b, int64_t op)
{
	static const char *const two[] = {"<<", ">>", "<=", ">=", "==", "!="};

	if (op >= CO_SHL && op <= CO_NE)
		sb_printf(b, " %s", two[op - CO_SHL]);
	else if (op > 32 && op < 127)
		sb_printf(b, " %c", (int)op);
	else if (op)
		sb_printf(b, " op%lld", (long long)op);
}

static void
tree(const struct cf_unit *u, struct sbuf *b, uint32_t n, int depth)
{
	const struct cf_ast *A = &u->A;
	int k = A->kind[n];
	unsigned ch = children(k), i;
	const uint32_t *f[4];

	f[0] = A->a, f[1] = A->b, f[2] = A->c, f[3] = A->d;
	sb_printf(b, "%*s%s", depth * 2, "", kind_name[k]);
	switch (k) {
	case CA_NUM: case CA_CHARLIT: case CA_CASE:
		sb_printf(b, " %lld", (long long)A->iv[n]);
		break;
	case CA_FNUM:
		sb_printf(b, " %a", A->fv[n]);
		break;
	case CA_ID: case CA_DECL: case CA_GDECL: case CA_FUNC: case CA_TYPEDEF:
		sb_printf(b, " %s", sym_str(u->S.name[A->iv[n]]));
		break;
	case CA_GOTO: case CA_LABEL:
		sb_printf(b, " %s", sym_str((uint32_t)A->iv[n]));
		break;
	case CA_MEMBER: case CA_ARROW:
		sb_printf(b, " %s", sym_str(CT.fname[A->iv[n]]));
		break;
	case CA_BIN: case CA_ASSIGN:
		op_text(b, A->iv[n]);
		break;
	case CA_CAST:
		if (A->iv[n])
			sb_puts(b, " implicit");
		break;
	}
	if (k < CA_BLOCK || k == CA_FUNC || k == CA_DECL || k == CA_GDECL ||
	    k == CA_TYPEDEF) {
		uint32_t ty = k < CA_BLOCK || k == CA_FUNC ? A->ty[n] :
		    u->S.ty[A->iv[n]];

		if (ty) {
			sb_puts(b, " : ");
			ct_str(b, ty, "");
		}
	}
	sb_putc(b, '\n');
	for (i = 0; i < 4; i++)
		if (ch & (1u << i)) {
			if (f[i][n])
				tree(u, b, f[i][n], depth + 1);
			else if (ch >> (i + 1))
				sb_printf(b, "%*s-\n", depth * 2 + 2, "");
		}
	if (k == CA_CALL)
		for (i = 0; i < A->c[n]; i++)
			tree(u, b, A->lst[A->b[n] + i], depth + 1);
	if (k == CA_INIT || k == CA_BLOCK)
		for (i = 0; i < A->b[n]; i++)
			tree(u, b, A->lst[A->a[n] + i], depth + 1);
}

static char *
slurp(const char *path)
{
	FILE *fp = fopen(path, "rb");
	struct sbuf b = {0};
	int c;

	if (fp == NULL)
		return NULL;
	while ((c = getc(fp)) != EOF)
		sb_putc(&b, c);
	fclose(fp);
	return (char *)sb_str(&b);
}

static int
usage(void)
{
	fprintf(stderr, "usage: xcc [-t TARGET] --tree FILE.c\n"
	    "       xcc --targets\n");
	return 2;
}

int
main(int argc, char **argv)
{
	const struct cc_target *tg = cc_target_nth(0);
	const char *path = NULL;
	struct cf_unit u;
	struct sbuf out = {0};
	char *text;
	uint32_t i;
	int a, want_tree = 0;

	for (a = 1; a < argc; a++) {
		if (strcmp(argv[a], "--targets") == 0) {
			for (i = 0; cc_target_nth((int)i); i++)
				puts(cc_target_nth((int)i)->name);
			return 0;
		} else if (strcmp(argv[a], "-t") == 0 && a + 1 < argc) {
			tg = cc_target_find(argv[++a]);
			if (tg == NULL) {
				fprintf(stderr, "xcc: no target %s\n", argv[a]);
				return 2;
			}
		} else if (strcmp(argv[a], "--tree") == 0) {
			want_tree = 1;
		} else if (argv[a][0] != '-' && path == NULL) {
			path = argv[a];
		} else {
			return usage();
		}
	}
	if (path == NULL || !want_tree)
		return usage();
	text = slurp(path);
	if (text == NULL) {
		fprintf(stderr, "xcc: cannot read %s\n", path);
		return 1;
	}
	memset(&u, 0, sizeof u);
	if (!cf_preprocess(&u, path, text, tg) || !cf_parse(&u)) {
		fprintf(stderr, "%s\n", sb_str(&u.err));
		return 1;
	}
	/* not what the built-in headers declare */
	for (i = 0; i < u.A.d[0]; i++) {
		uint32_t n = u.A.lst[u.top + i];

		if (!(u.tk.fl[u.A.t0[n]] & CTF_BUILTIN))
			tree(&u, &out, n, 0);
	}
	fputs(sb_str(&out), stdout);
	return 0;
}
