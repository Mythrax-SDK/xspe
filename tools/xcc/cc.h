/* SPDX-License-Identifier: GPL-3.0-or-later */
/*
 * cc: C source to the C bitcode of src/isa/cbc.
 *
 *   source --pp.c--> tokens --parse.c--> the tree, with each expression's
 *   C type, over a target given at run time (struct cc_target)
 *
 * The preprocessor and the parser are those of ucas's cfront (ScarletNX,
 * GPL-3.0-or-later, [UCAS-CFRONT] in docs/refs.md), without what served
 * its rewriting of C into C.
 *
 * Data layout: structures of arrays and handles (uint32_t indices).
 */
#ifndef CC_H
#define CC_H

#include <stdarg.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>

/* a handle is an index into its table; 0 is no handle, in every table */
#define CC_NONE 0u

/* ---- memory, string buffers, interned names (util.c) ---- */
void *xmalloc(size_t n);
void *xcalloc(size_t n, size_t sz);
void *xrealloc(void *p, size_t n);
char *xstrdup(const char *s);
uint32_t newcap(uint32_t cap, uint32_t need);

struct sbuf {
	char *p;
	size_t n, cap;
};
void sb_putc(struct sbuf *b, int c);
void sb_puts(struct sbuf *b, const char *s);
void sb_printf(struct sbuf *b, const char *fmt, ...);
void sb_clear(struct sbuf *b);
const char *sb_str(struct sbuf *b);

uint32_t sym_intern(const char *s, size_t n);
uint32_t sym_cstr(const char *s);
const char *sym_str(uint32_t id);

/* ---- a scalar's kind and width, in one word ---- */
typedef uint16_t ty_t;
enum { K_BOOL = 2, K_UINT, K_SINT, K_FLOAT = 7 };
#define TY(k, w) ((ty_t)(((k) << 8) | (w)))
#define TYK(t) ((t) >> 8)
#define TYW(t) ((t)&0xff)
#define TY_BOOL TY(K_BOOL, 1)
#define TY_F32 TY(K_FLOAT, 32)
#define TY_F64 TY(K_FLOAT, 64)
/* v as a value of the integer type t: wrapped, sign-extended */
int64_t int_norm(ty_t t, int64_t v);

/* ---- the target: what the C standard leaves to an implementation ---- */
struct cc_target {
	const char *name;
	/* bytes; each type's alignment is its size, up to max_align */
	uint8_t size_short, size_int, size_long, size_llong, size_ptr;
	uint8_t size_ldouble;
	uint8_t max_align;
	uint8_t char_signed;
	uint8_t big_endian;
	/* macros defined before the first line: name, value, ... , NULL */
	const char *const *predef;
};
/* the target of the unit being compiled (cf_preprocess sets it) */
extern const struct cc_target *cc_target;
const struct cc_target *cc_target_find(const char *name);
const struct cc_target *cc_target_nth(int i);

/* ---- tokens (after preprocessing) ---- */
enum {
	CK_NONE, CK_EOF, CK_ID, CK_NUM, CK_CHAR, CK_STR, CK_PUNCT, CK_KW
};
#define CTF_MACRO 1	/* came out of a macro expansion */
#define CTF_BOL 2	/* first on its line */
#define CTF_SPACE 4	/* whitespace before */
#define CTF_BUILTIN 8	/* from the built-in prelude (system headers) */
struct cf_toks {
	uint8_t *kind, *fl;
	uint16_t *file;		/* 0: the main file */
	uint32_t *off, *len;	/* in the file's text */
	uint32_t *line, *col;
	uint32_t *sym;		/* interned text (sym_intern) */
	uint32_t n, cap;
};

/* ---- C types ---- */
enum {
	CT_NONE, CT_VOID, CT_BOOL, CT_CHAR, CT_SCHAR, CT_UCHAR, CT_SHORT, CT_USHORT,
	CT_INT, CT_UINT, CT_LONG, CT_ULONG, CT_LLONG, CT_ULLONG,
	CT_FLOAT, CT_DOUBLE, CT_LDOUBLE,
	CT_PTR, CT_ARRAY, CT_FUNC, CT_STRUCT, CT_UNION, CT_ENUM,
	/* C23's _BitInt(N) and unsigned _BitInt(N): N in count */
	CT_SBITINT, CT_UBITINT,
	CT_VEC,			/* __m128i ... (opaque, by size) */
	CT_COMPLEX,		/* C99 _Complex (parsed, opaque to lowering) */
	CT_NKIND
};
#define CQ_CONST 1
#define CQ_VOLATILE 2
#define CQ_RESTRICT 4
struct cf_types {
	uint8_t *kind, *qual;
	uint32_t *base;		/* ptr/array: element; func: return */
	int64_t *count;		/* array: elements (-1 unknown) */
	uint32_t *size, *align;
	uint32_t *fst, *nf;	/* struct/union/func: fields/params in flist */
	uint32_t *tag;		/* struct/union/enum tag sym */
	uint8_t *variadic, *complete;
	uint32_t n, cap;
	/* fields and parameters */
	uint32_t *fname, *fty, *foff;
	uint32_t nfl, fcap;
	/* added: bit-fields: the width (0: not one) and the first bit in
	 * the storage unit of fty at foff (the System V x86-64 layout) */
	uint8_t *fbits, *fbit;
};
extern struct cf_types CT;
uint32_t ct_basic(int kind);
uint32_t ct_qual(uint32_t t, int q);
uint32_t ct_unqual(uint32_t t);
uint32_t ct_ptr(uint32_t base);
uint32_t ct_array(uint32_t base, int64_t n);
uint32_t ct_bitint(int n, int uns);	/* _BitInt(n), 1..64 */
int ct_is_int(uint32_t t);	/* integer types incl. bool, char, enum */
int ct_is_arith(uint32_t t);
int ct_is_scalar(uint32_t t);
int ct_is_signed(uint32_t t);
int ct_rank(uint32_t t);
uint32_t ct_promote(uint32_t t);
uint32_t ct_usual(uint32_t a, uint32_t b);
ty_t ct_scalar(uint32_t t);	/* integer C type -> its kind and width, float
				 * and double -> f32/f64; 0 if none */
int ct_is_lowered(uint32_t t);	/* an integer, float or double */
void ct_str(struct sbuf *b, uint32_t t, const char *name);  /* a declaration */

/* ---- the AST ---- */
enum {
	/* expressions */
	CA_NUM, CA_FNUM, CA_CHARLIT, CA_STR, CA_ID, CA_CALL, CA_INDEX,
	CA_MEMBER, CA_ARROW, CA_POSTINC, CA_POSTDEC, CA_PREINC, CA_PREDEC,
	CA_ADDR, CA_DEREF, CA_PLUS, CA_NEG, CA_BNOT, CA_LNOT, CA_SIZEOF_E,
	CA_SIZEOF_T, CA_CAST, CA_BIN, CA_LAND, CA_LOR, CA_COND, CA_ASSIGN,
	CA_COMMA, CA_COMPOUND, CA_INIT,	/* (T){...}, {...} */
	/* statements */
	CA_BLOCK, CA_EXPR, CA_IF, CA_WHILE, CA_DO, CA_FOR, CA_RETURN,
	CA_BREAK, CA_CONTINUE, CA_GOTO, CA_LABEL, CA_SWITCH, CA_CASE,
	CA_DEFAULT, CA_DECL, CA_EMPTY,
	/* top level */
	CA_FUNC, CA_GDECL, CA_TYPEDEF,
	CA_NKIND
};
/* CA_BIN, CA_ASSIGN: op in iv (C op: '+', '-', ... or CO_*) */
enum {
	CO_SHL = 256, CO_SHR, CO_LE, CO_GE, CO_EQ, CO_NE
};
struct cf_ast {
	uint8_t *kind;
	uint32_t *ty;		/* C type of an expression (after sema) */
	uint32_t *a, *b, *c, *d;
	uint32_t *t0, *t1;	/* first and last token */
	int64_t *iv;		/* literal, op, sym, flags */
	double *fv;
	uint32_t n, cap;
	uint32_t *lst;		/* child lists: a = start, b = count */
	uint32_t nlst, lcap;
};

/* a declared object or function */
#define CS_PARAM 1
#define CS_LOCAL 2
#define CS_GLOBAL 3
#define CS_FUNC 4
#define CS_ENUMC 5
#define CS_TYPEDEF 6
struct cf_syms {
	uint32_t *name, *ty, *scope;
	uint8_t *kind, *stclass;	/* stclass: 's' static, 'e' extern */
	uint8_t *addr_taken, *assigned;
	int64_t *val;			/* enum constants */
	uint32_t *decl;			/* AST node */
	uint32_t n, cap;
};

/* one translation unit */
struct cf_unit {
	const char *path;
	char *text;			/* the main file */
	int nfiles;
	char **ftext;			/* every file's text, [0] = main */
	char **fname;
	struct cf_toks tk;
	struct cf_ast A;
	struct cf_syms S;
	uint32_t top;			/* the top-level list */
	uint32_t *fns;			/* CA_FUNC nodes */
	int nfn;
	struct sbuf includes;		/* system #include lines, in order */
	int c23;			/* the text uses C23: the host cc is asked
					 * for it (cf_check.c) */
	struct sbuf err;
	/* macro names defined anywhere (an emitted identifier must not
	 * collide with one) */
	uint32_t *macros;
	int nmacro;
	/* per token: the main-file extent of its origin (itself, or the
	 * outermost macro invocation it came out of) and that invocation's
	 * group (0 none, ~0 an invocation that cannot be mapped back) */
	uint32_t *tk_o0, *tk_o1, *tk_grp;
	int synfile;
};
int cf_tspan(const struct cf_unit *u, uint32_t t0, uint32_t t1,
    uint32_t *from, uint32_t *to);

/* cf_pp.c: the preprocessor and lexer */
int cf_preprocess(struct cf_unit *u, const char *path, const char *text,
    const struct cc_target *t);
const char *cf_tok_text(const struct cf_unit *u, uint32_t i, size_t *n);
int cf_is_macro(const struct cf_unit *u, uint32_t sym);
/* a number's text without C23's digit separators (0: too long, or one is
 * not between two digits), and its integer value up to *end */
int cf_num_text(const char *s, size_t len, char *buf, size_t sz);
uint64_t cf_num_value(const char *buf, char **end);
/* added: C text preprocessed after the main file as the file
 * "<contract>" (the macro rewrite's models); NULL: none */
extern const char *cf_pp_tail;
/* added: extra search directory for quoted #include "..." */
extern const char *cf_pp_incdir;

/* cf_parse.c: the parser and the type checker */
int cf_parse(struct cf_unit *u);
void cf_unit_free(struct cf_unit *u);
uint32_t ca_new(struct cf_ast *A, int kind);
#define CA_LIST(u, n, k) ((u)->A.lst[(u)->A.a[n] + (k)])

/* the span of an AST node in the main file: 0 if it is not one
 * contiguous piece of the main file without macros or directives */
int cf_span(const struct cf_unit *u, uint32_t node, uint32_t *from,
    uint32_t *to);

/* the bytes of a string literal's tokens, escapes done, no final 0: 0 if
 * it has a prefix other than u8 or an escape not known */
int cf_str_bytes(const struct cf_unit *u, uint32_t t0, uint32_t t1, struct sbuf *b);
/* a constant integer expression's value: 0 if n is not one */
int cf_const_int(struct cf_unit *u, uint32_t n, int64_t *v);

/* lower.c: the tree as words of the C bitcode (src/isa/cbc) */
struct cc_image {
	uint64_t base;
	uint64_t *word;			/* the code, then the data */
	uint32_t nword, ncode;
	struct cc_image_sym {
		const char *name;
		uint64_t addr;
		int func;
	} *sym;				/* what is not static */
	uint32_t nsym;
};
int cc_lower(struct cf_unit *u, const struct cc_target *tg, uint64_t base,
    struct cc_image *img, struct sbuf *listing, int objects_in_registers);

#endif
