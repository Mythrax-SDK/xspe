/* SPDX-License-Identifier: GPL-3.0-or-later */
/*
 * lower.c: the typed tree to the C bitcode of src/isa/cbc (its README.md is
 * the specification of the instructions).
 *
 * The convention is this file's, not the ISA's:
 *   r0..r7     the arguments and, in r0, the result, each zero-extended
 *              from the width of its C type
 *   r16..r79   the values of the expression being worked out: the value at
 *              depth d is in r(16 + d)
 *   r254       the return address (the ISA's), r255 the stack pointer
 * A function's frame, from r255 up: the return address, a slot for each
 * expression value that a call has to keep, then a slot for every parameter
 * and local object. A scalar object whose address is not taken can live in a
 * register, r80 to r252, while it is live ("objects in registers" below);
 * its slot then holds it only while a call runs.
 *
 * The unit is lowered twice. The first pass gives each label its address and
 * each function its frame; the second writes the words. Both passes write the
 * same number of words: a constant's length depends on its value alone, and
 * an address is always one li.
 *
 * What it cannot lower it refuses, with a name.
 */
#include <setjmp.h>
#include <stdarg.h>
#include <stdlib.h>
#include <string.h>

#include "cc.h"

enum {
	O_ADD = 0x01, O_SUB, O_MUL, O_DIVU, O_DIVS, O_REMU, O_REMS, O_AND, O_OR,
	O_XOR, O_SHL, O_SHRU, O_SHRS,
	O_EQ = 0x10, O_NE, O_LTU, O_LTS, O_LEU, O_LES,
	O_ZEXT = 0x18, O_SEXT, O_LI, O_LIH, O_ADDI,
	O_LD = 0x20, O_ST,
	O_BR = 0x30, O_BNZ, O_BZ, O_CALL, O_CALLR, O_JR,
	O_HALT = 0x3F
};
enum { SH_DAB, SH_DA, SH_DAI, SH_IAB, SH_DI, SH_AI, SH_I, SH_A };
static const struct {
	uint8_t op, shape, wide;
	const char *name;
} insn[] = {
	{O_ADD, SH_DAB, 1, "add"}, {O_SUB, SH_DAB, 1, "sub"}, {O_MUL, SH_DAB, 1, "mul"},
	{O_DIVU, SH_DAB, 1, "divu"}, {O_DIVS, SH_DAB, 1, "divs"},
	{O_REMU, SH_DAB, 1, "remu"}, {O_REMS, SH_DAB, 1, "rems"},
	{O_AND, SH_DAB, 1, "and"}, {O_OR, SH_DAB, 1, "or"}, {O_XOR, SH_DAB, 1, "xor"},
	{O_SHL, SH_DAB, 1, "shl"}, {O_SHRU, SH_DAB, 1, "shru"}, {O_SHRS, SH_DAB, 1, "shrs"},
	{O_EQ, SH_DAB, 1, "eq"}, {O_NE, SH_DAB, 1, "ne"}, {O_LTU, SH_DAB, 1, "ltu"},
	{O_LTS, SH_DAB, 1, "lts"}, {O_LEU, SH_DAB, 1, "leu"}, {O_LES, SH_DAB, 1, "les"},
	{O_ZEXT, SH_DA, 1, "zext"}, {O_SEXT, SH_DA, 1, "sext"},
	{O_LI, SH_DI, 0, "li"}, {O_LIH, SH_DI, 0, "lih"}, {O_ADDI, SH_DAI, 0, "addi"},
	{O_LD, SH_DAI, 1, "ld"}, {O_ST, SH_IAB, 1, "st"},
	{O_BR, SH_I, 0, "br"}, {O_BNZ, SH_AI, 0, "bnz"}, {O_BZ, SH_AI, 0, "bz"},
	{O_CALL, SH_I, 0, "call"}, {O_CALLR, SH_A, 0, "callr"}, {O_JR, SH_A, 0, "jr"},
};

#define R_LR 254
#define R_SP 255
#define R_T 16			/* the first expression register */
#define MAXD 60			/* the deepest expression value */
#define R_OBJ 80			/* the first register of an object */
#define R_OBJ_END 253		/* one past the last */
#define MAXARG 8
#define NOOFF 0xffffffffu

static struct {
	struct cf_unit *u;
	const struct cc_target *tg;
	int pass;
	uint64_t base;
	uint64_t *w;
	uint32_t nw, cw;
	uint32_t codewords;		/* of pass 1 */
	struct sbuf *lst;
	uint32_t *lab, nlab, clab;	/* a label's word */
	uint32_t *symoff;		/* a symbol's place: frame or data */
	uint32_t *fnlab;		/* a function symbol's label */
	uint32_t *caselab;		/* a case node's label */
	uint32_t *stroff;		/* a string node's place in the data */
	/* objects in registers (the analysis below) */
	uint8_t *symreg;		/* a symbol's register, 0: the frame */
	uint32_t *sdecl, *shi;		/* where it is declared and last live */
	uint64_t *sweight;		/* its uses, weighted by loop depth */
	uint32_t *npos;			/* a node's position in its function */
	uint32_t *regsym, nregsym, cregsym;	/* the symbols with a register */
	uint32_t *fregs;		/* a function's first entry in regsym */
	uint8_t *data;
	uint32_t ndata, cdata;
	/* the function being lowered */
	uint32_t fi, floc, fsave, *locs, *saves, cfn;
	uint32_t fty, retlab;
	uint32_t brk[64], cnt[64];
	int nbrk, ncnt;
	const char *fname;
	jmp_buf jb;
	struct sbuf *err;
} L;

#define A_ (L.u->A)
#define S_ (L.u->S)

#if defined(__GNUC__)
__attribute__((noreturn))
#endif
static void
refuse(const char *fmt, ...)
{
	va_list ap;
	char buf[256];

	va_start(ap, fmt);
	vsnprintf(buf, sizeof buf, fmt, ap);
	va_end(ap);
	sb_printf(L.err, "%s: not lowered%s%s: %s", L.u->path,
	    L.fname ? ", in " : "", L.fname ? L.fname : "", buf);
	longjmp(L.jb, 1);
}

/* ---- words ---- */

static void
word(int op, int w, uint32_t d, uint32_t a, uint32_t b)
{
	uint64_t v = (uint64_t)op << 56 | (uint64_t)w << 52 |
	    (uint64_t)(d & 0xffff) << 32 | (uint64_t)(a & 0xffff) << 16 | (b & 0xffff);

	if (L.nw == L.cw) {
		L.cw = newcap(L.cw, L.nw + 1);
		L.w = xrealloc(L.w, L.cw * sizeof *L.w);
	}
	if (L.pass == 2 && L.lst) {
		size_t i;
		int32_t imm = (int32_t)(a << 16 | (b & 0xffff));

		for (i = 0; insn[i].op != op && i < sizeof insn / sizeof *insn; i++)
			;
		sb_printf(L.lst, "%08llx %016llx  ", (unsigned long long)(L.base +
		    8ull * L.nw), (unsigned long long)v);
		if (op == O_HALT) {
			sb_puts(L.lst, "halt\n");
		} else {
			sb_puts(L.lst, insn[i].name);
			if (insn[i].wide)
				sb_printf(L.lst, "%d", 8 << w);
			switch (insn[i].shape) {
			case SH_DAB: sb_printf(L.lst, " r%u, r%u, r%u", d, a, b); break;
			case SH_DA: sb_printf(L.lst, " r%u, r%u", d, a); break;
			case SH_DAI:
				if (op == O_LD)
					sb_printf(L.lst, " r%u, %d(r%u)", d, (int16_t)b, a);
				else
					sb_printf(L.lst, " r%u, r%u, %d", d, a, (int16_t)b);
				break;
			case SH_IAB: sb_printf(L.lst, " r%u, %d(r%u)", b, (int16_t)d, a); break;
			case SH_DI: sb_printf(L.lst, " r%u, %d", d, imm); break;
			case SH_AI:
				sb_printf(L.lst, " r%u, %08llx", d, (unsigned long long)
				    (L.base + 8ull * L.nw + (int64_t)imm));
				break;
			case SH_I:
				sb_printf(L.lst, " %08llx", (unsigned long long)
				    (L.base + 8ull * L.nw + (int64_t)imm));
				break;
			case SH_A: sb_printf(L.lst, " r%u", a); break;
			}
			sb_putc(L.lst, '\n');
		}
	}
	L.w[L.nw++] = v;
}

static void
imm32(int op, uint32_t d, int64_t v)
{
	word(op, 0, d, (uint32_t)((uint64_t)v >> 16) & 0xffff, (uint32_t)v & 0xffff);
}

/* a 64-bit value: li, and lih where the sign of the low half is not the rest */
static void
konst(uint32_t r, uint64_t v)
{
	imm32(O_LI, r, (int64_t)v);
	if ((uint64_t)(int64_t)(int32_t)v != v)
		imm32(O_LIH, r, (int64_t)(v >> 32));
}

/* an address: always one li, so that both passes have the same length */
static void
address(uint32_t r, uint64_t v)
{
	if (L.pass == 2 && v > 0x7fffffffull)
		refuse("an address above 2^31");
	imm32(O_LI, r, (int64_t)v);
}

static void
move(uint32_t d, uint32_t a)
{
	if (d != a)
		word(O_ZEXT, 3, d, a, 0);
}

static uint32_t
newlab(void)
{
	if (++L.nlab >= L.clab) {
		uint32_t old = L.clab;

		L.clab = newcap(L.clab, L.nlab + 1);
		L.lab = xrealloc(L.lab, L.clab * sizeof *L.lab);
		memset(L.lab + old, 0, (L.clab - old) * sizeof *L.lab);
	}
	return L.nlab;
}

static void
setlab(uint32_t l)
{
	L.lab[l] = L.nw;
}

static void
branch(int op, uint32_t r, uint32_t l)
{
	int64_t rel = L.pass == 2 ? ((int64_t)L.lab[l] - (int64_t)L.nw) * 8 : 0;

	if (op == O_BR || op == O_CALL)
		imm32(op, 0, rel);
	else
		imm32(op, r, rel);
}

static void
mem(int op, int w, uint32_t r, uint32_t base, int64_t off)
{
	if (off < -32768 || off > 32767)
		refuse("a frame or an offset above 32767 bytes");
	if (op == O_ST)
		word(O_ST, w, (uint32_t)off, base, r);
	else
		word(op, w, r, base, (uint32_t)off);
}

/* ---- types ---- */

static int
isptr(uint32_t t)
{
	int k = CT.kind[ct_unqual(t)];

	return k == CT_PTR || k == CT_ARRAY || k == CT_FUNC;
}

/* the unsigned integer type of a pointer's size */
static uint32_t
ptrint(void)
{
	if (L.tg->size_ptr == L.tg->size_int)
		return ct_basic(CT_UINT);
	return ct_basic(L.tg->size_ptr == L.tg->size_long ? CT_ULONG : CT_ULLONG);
}

static int
wcode(unsigned bytes)
{
	return bytes == 1 ? 0 : bytes == 2 ? 1 : bytes == 4 ? 2 : bytes == 8 ? 3 : -1;
}

/* the width code of a value of type t and whether it is signed; -1: a type
 * with no value in a register */
static int
tw(uint32_t t, int *sgn)
{
	ty_t s;

	t = ct_unqual(t);
	if (sgn)
		*sgn = 0;
	if (isptr(t))
		return wcode(L.tg->size_ptr);
	if (!ct_is_int(t))
		return -1;
	s = ct_scalar(t);
	if (s == 0)
		return -1;
	if (sgn)
		*sgn = TYK(s) == K_SINT;
	if (TYK(s) == K_BOOL)
		return 0;
	return TYW(s) % 8 ? -1 : wcode(TYW(s) / 8);
}

static int
need(uint32_t t, int *sgn, const char *what)
{
	int w = tw(t, sgn);

	if (w < 0) {
		struct sbuf b = {0};

		ct_str(&b, t, "");
		refuse("%s of type %s", what, sb_str(&b));
	}
	return w;
}

static int
isbool(uint32_t t)
{
	return CT.kind[ct_unqual(t)] == CT_BOOL;
}

static uint32_t
objsize(uint32_t t, const char *what)
{
	t = ct_unqual(t);
	if (CT.kind[t] == CT_VOID || CT.kind[t] == CT_FUNC)
		return 1;		/* GNU C's arithmetic on void * */
	if (CT.size[t] == 0 || (CT.kind[t] == CT_ARRAY && CT.count[t] < 0))
		refuse("%s of a type with no size", what);
	return CT.size[t];
}

/* the value in r, of type from, as a value of type to; s is free */
static void
conv(uint32_t r, uint32_t from, uint32_t to, uint32_t s)
{
	int fs, ts, fw, tw_;

	if (CT.kind[ct_unqual(to)] == CT_VOID || CT.kind[ct_unqual(from)] == CT_VOID)
		return;
	fw = need(from, &fs, "a conversion from a value");
	tw_ = need(to, &ts, "a conversion to a value");
	if (isbool(to)) {
		if (!isbool(from)) {
			imm32(O_LI, s, 0);
			word(O_NE, fw, r, r, s);
		}
		return;
	}
	if (tw_ < fw) {
		word(O_ZEXT, tw_, r, r, 0);
	} else if (tw_ > fw && fs) {
		word(O_SEXT, fw, r, r, 0);
		if (tw_ < 3)
			word(O_ZEXT, tw_, r, r, 0);
	}
}

/* ---- objects ---- */

static uint32_t
frame_alloc(uint32_t size, uint32_t align)
{
	uint32_t at;

	if (align == 0)
		align = 1;
	at = (L.floc + align - 1) / align * align;
	L.floc = at + size;
	return at;
}

static int64_t
local_off(uint32_t s)
{
	return 8 + 8ll * (L.pass == 2 ? L.saves[L.fi] : 0) + L.symoff[s];
}

static uint32_t
data_alloc(uint32_t s)
{
	uint32_t t = S_.ty[s], size = objsize(t, "an object"), al = CT.align[ct_unqual(t)];
	uint32_t at;

	if (al == 0)
		al = 1;
	at = (L.ndata + al - 1) / al * al;
	if (at + size > L.cdata) {
		uint32_t old = L.cdata;

		L.cdata = newcap(L.cdata, at + size);
		L.data = xrealloc(L.data, L.cdata);
		memset(L.data + old, 0, L.cdata - old);
	}
	L.ndata = at + size;
	return at;
}

static uint32_t
data_room(uint32_t size, uint32_t al)
{
	uint32_t at = (L.ndata + al - 1) / al * al;

	if (at + size > L.cdata) {
		uint32_t old = L.cdata;

		L.cdata = newcap(L.cdata, at + size);
		L.data = xrealloc(L.data, L.cdata);
		memset(L.data + old, 0, L.cdata - old);
	}
	L.ndata = at + size;
	return at;
}

/* the bytes of the string literal n and their number, the final 0 with them */
static const char *
string(uint32_t n, uint32_t *len)
{
	static struct sbuf sb;

	sb_clear(&sb);
	if (!cf_str_bytes(L.u, A_.t0[n], A_.t1[n], &sb))
		refuse("a string literal with a prefix or an escape not known");
	*len = (uint32_t)sb.n + 1;
	sb_putc(&sb, 0);
	return sb.p;
}

/* a string literal is an object of its own in the data */
static uint64_t
string_addr(uint32_t n)
{
	if (L.stroff[n] == NOOFF) {
		uint32_t len;
		const char *s = string(n, &len);

		L.stroff[n] = data_room(len, 1);
		memcpy(L.data + L.stroff[n], s, len);
	}
	return L.base + 8ull * L.codewords + L.stroff[n];
}

/* an array of characters from a string literal: its bytes, to at most the
 * array's size (the final 0 has no place in char a[3] = "abc") */
static const char *
string_init(uint32_t t, uint32_t n, uint32_t *len)
{
	const char *s = string(n, len);

	if (CT.size[ct_unqual(CT.base[t])] != 1)
		refuse("a string literal for an array that is not of characters");
	if (CT.count[t] >= 0 && *len > (uint32_t)CT.count[t]) {
		if (*len - 1 > (uint32_t)CT.count[t])
			refuse("a string literal longer than its array");
		*len = (uint32_t)CT.count[t];
	}
	return s;
}

static uint64_t
data_addr(uint32_t s)
{
	if (S_.stclass[s] == 'e' && S_.decl[s] && A_.a[S_.decl[s]] == 0 &&
	    L.symoff[s] == NOOFF)
		refuse("the object %s, which another unit defines", sym_str(S_.name[s]));
	if (L.symoff[s] == NOOFF)
		L.symoff[s] = data_alloc(s);
	return L.base + 8ull * L.codewords + L.symoff[s];
}

/* an initialiser of an object with static storage: constants, by position */
static void
init_data(uint32_t t, uint32_t n, uint32_t off)
{
	uint32_t i;
	int64_t v;

	t = ct_unqual(t);
	if (A_.kind[n] == CA_INIT) {
		for (i = 0; i < A_.b[n]; i++) {
			uint32_t e = A_.lst[A_.a[n] + i];

			if (A_.d[e] && A_.kind[e] != CA_COND && A_.kind[e] != CA_FOR)
				refuse("an initialiser with a designator");
			if (CT.kind[t] == CT_ARRAY) {
				if (CT.count[t] >= 0 && (int64_t)i >= CT.count[t])
					refuse("more initialisers than elements");
				init_data(CT.base[t], e, off + i * objsize(CT.base[t], "an element"));
			} else if (CT.kind[t] == CT_STRUCT || CT.kind[t] == CT_UNION) {
				uint32_t f = CT.fst[t] + i;

				if (i >= CT.nf[t] || (CT.kind[t] == CT_UNION && i > 0))
					refuse("more initialisers than members");
				if (CT.fbits[f])
					refuse("a bit-field");
				init_data(CT.fty[f], e, off + CT.foff[f]);
			} else if (i == 0) {
				init_data(t, e, off);
			} else {
				refuse("more than one initialiser of a scalar");
			}
		}
		return;
	}
	if (CT.kind[t] == CT_ARRAY && A_.kind[n] == CA_STR) {
		uint32_t len;
		const char *s = string_init(t, n, &len);

		memcpy(L.data + off, s, len);
		return;
	}
	if (tw(t, NULL) < 0 || CT.kind[t] == CT_ARRAY)
		refuse("an initialiser of an aggregate without braces");
	if (!cf_const_int(L.u, n, &v))
		refuse("an initialiser of a static object that is not an integer constant");
	for (i = 0; i < CT.size[t]; i++)
		L.data[off + i] = (uint8_t)((uint64_t)v >> (8 * i));
}

/* ---- objects in registers ----
 *
 * A scalar parameter or local object whose address is not taken can live in
 * a register for as long as it is live. Each node of a function gets a
 * position in the order of the text. An object is live from its declaration
 * to its last use; a use inside a loop that the declaration is outside of
 * keeps it live to the end of that loop. The positions follow the order in
 * which gen() works an expression out, so that a read after a call in the
 * code is after it here too. A use counts 8 times more for each
 * loop around it. A call inside the live range costs a store and a load, with
 * the same weight, since the callee has the same registers and the caller
 * keeps what is live. The objects with the largest gain get registers first;
 * two objects share a register when their live ranges do not meet. An object
 * with no gain, or with no register left, stays in the frame.
 */
static struct {
	uint32_t *sym, n, cap;		/* the candidates of the function */
	uint32_t *cpos, ncall, ccall;	/* each call's position and weight */
	uint64_t *cw;
	uint32_t counter;
} AN;

static int
candidate(uint32_t s)
{
	uint32_t t = ct_unqual(S_.ty[s]);
	int k = CT.kind[t];

	return (S_.kind[s] == CS_LOCAL || S_.kind[s] == CS_PARAM) && !S_.addr_taken[s] &&
	    k != CT_ARRAY && k != CT_FUNC && tw(t, NULL) >= 0 &&
	    !(CT.qual[S_.ty[s]] & CQ_VOLATILE);
}

static void
an_add(uint32_t s, uint32_t pos)
{
	if (AN.n == AN.cap) {
		AN.cap = newcap(AN.cap, AN.n + 1);
		AN.sym = xrealloc(AN.sym, AN.cap * sizeof *AN.sym);
	}
	AN.sym[AN.n++] = s;
	L.sdecl[s] = L.shi[s] = pos;
	L.sweight[s] = 0;
	L.symreg[s] = 1;		/* a candidate, until the choice */
}

static uint64_t
weight(int depth)
{
	return 1ull << (3 * (depth > 6 ? 6 : depth));
}

static void
an_walk(uint32_t n, int depth)
{
	uint32_t pos, i, s, st;
	int k;

	if (n == 0)
		return;
	pos = ++AN.counter;
	L.npos[n] = pos;
	k = A_.kind[n];
	switch (k) {
	case CA_NUM: case CA_FNUM: case CA_CHARLIT: case CA_STR: case CA_SIZEOF_T:
	case CA_BREAK: case CA_CONTINUE: case CA_GOTO: case CA_EMPTY: case CA_TYPEDEF:
		return;
	case CA_ID:
		s = (uint32_t)A_.iv[n];
		if (L.symreg[s]) {
			L.shi[s] = pos;
			L.sweight[s] += weight(depth);
		}
		return;
	case CA_DECL: case CA_GDECL:
		s = (uint32_t)A_.iv[n];
		if (candidate(s) && !(A_.a[n] && (A_.kind[A_.a[n]] == CA_INIT ||
		    A_.kind[A_.a[n]] == CA_STR)))
			an_add(s, pos);
		an_walk(A_.a[n], depth);
		if (L.symreg[s] && A_.a[n])
			L.sweight[s] += weight(depth);
		return;
	case CA_BLOCK: case CA_INIT:
		for (i = 0; i < A_.b[n]; i++)
			an_walk(A_.lst[A_.a[n] + i], depth);
		return;
	case CA_CALL:
		/* in the order call() works them out: the arguments, then
		 * the callee */
		for (i = 0; i < A_.c[n]; i++)
			an_walk(A_.lst[A_.b[n] + i], depth);
		an_walk(A_.a[n], depth);
		/* the call itself comes after its arguments */
		L.npos[n] = ++AN.counter;
		if (AN.ncall == AN.ccall) {
			AN.ccall = newcap(AN.ccall, AN.ncall + 1);
			AN.cpos = xrealloc(AN.cpos, AN.ccall * sizeof *AN.cpos);
			AN.cw = xrealloc(AN.cw, AN.ccall * sizeof *AN.cw);
		}
		AN.cpos[AN.ncall] = L.npos[n];
		AN.cw[AN.ncall++] = weight(depth);
		return;
	case CA_WHILE: case CA_DO: case CA_FOR:
		if (k == CA_FOR) {
			an_walk(A_.a[n], depth);
			st = ++AN.counter;
			an_walk(A_.b[n], depth + 1);
			an_walk(A_.c[n], depth + 1);
			an_walk(A_.d[n], depth + 1);
		} else {
			st = pos;
			an_walk(A_.a[n], depth + 1);
			an_walk(A_.b[n], depth + 1);
		}
		/* what is used in the loop and declared before it is live to
		 * the loop's end: the next turn reads it */
		for (i = 0; i < AN.n; i++) {
			s = AN.sym[i];
			if (L.shi[s] >= st && L.sdecl[s] < st)
				L.shi[s] = AN.counter;
		}
		return;
	case CA_COND: case CA_IF:
		an_walk(A_.a[n], depth);
		an_walk(A_.b[n], depth);
		an_walk(A_.c[n], depth);
		return;
	case CA_INDEX:
		/* as addr() does: the pointer first, also in i[p] */
		if (!isptr(A_.ty[A_.a[n]])) {
			an_walk(A_.b[n], depth);
			an_walk(A_.a[n], depth);
			return;
		}
		an_walk(A_.a[n], depth);
		an_walk(A_.b[n], depth);
		return;
	case CA_BIN: case CA_LAND: case CA_LOR: case CA_ASSIGN: case CA_COMMA:
	case CA_SWITCH:
		an_walk(A_.a[n], depth);
		an_walk(A_.b[n], depth);
		return;
	}
	an_walk(A_.a[n], depth);
}

/* the registers of function fn's objects */
static void
analyse(uint32_t fn)
{
	uint32_t i, j, k, r;

	AN.n = AN.ncall = AN.counter = 0;
	for (i = 0; i < A_.d[fn]; i++) {
		uint32_t ps = A_.lst[A_.c[fn] + i];

		if (candidate(ps))
			an_add(ps, 0);
	}
	an_walk(A_.a[fn], 0);
	L.fregs[L.fi] = L.nregsym;
	/* the gain: the uses, less a store and a load at each call it is
	 * live at */
	for (i = 0; i < AN.n; i++) {
		uint32_t s = AN.sym[i];
		uint64_t cost = 0;

		for (j = 0; j < AN.ncall; j++)
			if (L.sdecl[s] < AN.cpos[j] && AN.cpos[j] <= L.shi[s])
				cost += 2 * AN.cw[j];
		L.symreg[s] = 0;
		L.sweight[s] = L.sweight[s] > cost ? L.sweight[s] - cost : 0;
	}
	/* the largest gain first (a selection sort: the lists are short);
	 * equal gains in the order of declaration */
	for (i = 0; i < AN.n; i++) {
		uint32_t best = i, s;

		for (j = i + 1; j < AN.n; j++)
			if (L.sweight[AN.sym[j]] > L.sweight[AN.sym[best]])
				best = j;
		s = AN.sym[best];
		for (j = best; j > i; j--)
			AN.sym[j] = AN.sym[j - 1];
		AN.sym[i] = s;
		if (L.sweight[s] == 0)
			continue;
		for (r = R_OBJ; r < R_OBJ_END; r++) {
			for (k = L.fregs[L.fi]; k < L.nregsym; k++) {
				uint32_t o = L.regsym[k];

				if (L.symreg[o] == r && L.sdecl[s] <= L.shi[o] &&
				    L.sdecl[o] <= L.shi[s])
					break;
			}
			if (k == L.nregsym)
				break;
		}
		if (r == R_OBJ_END)
			continue;
		L.symreg[s] = (uint8_t)r;
		if (L.nregsym == L.cregsym) {
			L.cregsym = newcap(L.cregsym, L.nregsym + 1);
			L.regsym = xrealloc(L.regsym, L.cregsym * sizeof *L.regsym);
		}
		L.regsym[L.nregsym++] = s;
	}
	L.fi++;
	L.fregs[L.fi] = L.nregsym;
}

/* the objects in registers that are live at the call n: kept in their
 * frame slots while the callee runs */
static void
keep(uint32_t n, int op)
{
	uint32_t k, p = L.npos[n];

	for (k = L.fregs[L.fi]; k < L.fregs[L.fi + 1]; k++) {
		uint32_t s = L.regsym[k];

		if (L.sdecl[s] < p && p <= L.shi[s])
			mem(op, tw(S_.ty[s], NULL), L.symreg[s], R_SP, local_off(s));
	}
}

/* ---- expressions ---- */

static void gen(uint32_t n, int d);
static void stmt(uint32_t n);

#define R(d) ((uint32_t)(R_T + (d)))

static void
deep(int d)
{
	if (d + 5 > MAXD)
		refuse("an expression deeper than %d values", MAXD - 5);
}

/* the address of an lvalue to R(d) */
static void
addr(uint32_t n, int d)
{
	uint32_t s, f;

	deep(d);
	switch (A_.kind[n]) {
	case CA_ID:
		s = (uint32_t)A_.iv[n];
		switch (S_.kind[s]) {
		case CS_LOCAL: case CS_PARAM:
			mem(O_ADDI, 0, R(d), R_SP, local_off(s));
			return;
		case CS_GLOBAL:
			address(R(d), data_addr(s));
			return;
		case CS_FUNC:
			if (L.fnlab[s] == 0)
				refuse("the function %s, which another unit defines",
				    sym_str(S_.name[s]));
			address(R(d), L.base + 8ull * L.lab[L.fnlab[s]]);
			return;
		}
		break;
	case CA_DEREF:
		gen(A_.a[n], d);
		return;
	case CA_STR:
		address(R(d), string_addr(n));
		return;
	case CA_INDEX: {
		uint32_t a = A_.a[n], b = A_.b[n], size;

		if (!isptr(A_.ty[a])) {		/* i[p] */
			a = A_.b[n];
			b = A_.a[n];
		}
		size = objsize(A_.ty[n], "an element");
		gen(a, d);
		gen(b, d + 1);
		conv(R(d + 1), A_.ty[b], ptrint(), R(d + 2));
		if (size != 1) {
			konst(R(d + 2), size);
			word(O_MUL, wcode(L.tg->size_ptr), R(d + 1), R(d + 1), R(d + 2));
		}
		word(O_ADD, wcode(L.tg->size_ptr), R(d), R(d), R(d + 1));
		return;
	}
	case CA_MEMBER: case CA_ARROW:
		f = (uint32_t)A_.iv[n];
		if (CT.fbits[f])
			refuse("a bit-field");
		if (A_.kind[n] == CA_ARROW)
			gen(A_.a[n], d);
		else
			addr(A_.a[n], d);
		if (CT.foff[f]) {
			konst(R(d + 1), CT.foff[f]);
			word(O_ADD, wcode(L.tg->size_ptr), R(d), R(d), R(d + 1));
		}
		return;
	case CA_CAST:
		/* an array or a function that decays */
		if (isptr(A_.ty[A_.a[n]]) && CT.kind[ct_unqual(A_.ty[A_.a[n]])] != CT_PTR) {
			addr(A_.a[n], d);
			return;
		}
		break;
	}
	refuse("the address of this kind of expression (%d)", A_.kind[n]);
}

/* an object of type t at the address in R(d): its value, or for an array, a
 * struct or a function the address itself */
static void
load(uint32_t t, int d)
{
	int k = CT.kind[ct_unqual(t)];

	if (k == CT_ARRAY || k == CT_FUNC || k == CT_STRUCT || k == CT_UNION)
		return;
	mem(O_LD, need(t, NULL, "a value"), R(d), R(d), 0);
}

/* whether conv() writes an instruction for this pair of types */
static int
converts(uint32_t from, uint32_t to)
{
	int fs, fw, tw_;

	if (CT.kind[ct_unqual(to)] == CT_VOID || CT.kind[ct_unqual(from)] == CT_VOID)
		return 0;
	fw = need(from, &fs, "a conversion from a value");
	tw_ = need(to, NULL, "a conversion to a value");
	if (isbool(to))
		return !isbool(from);
	return tw_ < fw || (tw_ > fw && fs);
}

/* the value in src as a value of type to: src itself where no instruction
 * is needed (src can be an object's register, which is not written), else
 * dst */
static uint32_t
cv(uint32_t src, uint32_t dst, uint32_t from, uint32_t to, uint32_t s)
{
	if (!converts(from, to))
		return src;
	move(dst, src);
	conv(dst, from, to, s);
	return dst;
}

/* an expression's value: the register of an object that lives in one, with
 * no instruction, else R(d) */
static uint32_t
val(uint32_t n, int d)
{
	if (A_.kind[n] == CA_ID && L.symreg[A_.iv[n]])
		return L.symreg[A_.iv[n]];
	gen(n, d);
	return R(d);
}

/* an operand that nothing can change or clobber: the other operand can be
 * read first */
static int
simple(uint32_t n)
{
	return A_.kind[n] == CA_NUM || A_.kind[n] == CA_CHARLIT || A_.kind[n] == CA_ID;
}

/* op on the value in ra of type ta and the value in rb of type tb, to R(d);
 * R(d + 1) and R(d + 2) are free. The result's type. ra and rb are read
 * only. */
static uint32_t
binary(int64_t op, uint32_t ta, uint32_t tb, int d, uint32_t ra, uint32_t rb)
{
	uint32_t a = ra, b = rb, o = R(d), s = R(d + 2), tu;
	int pw = wcode(L.tg->size_ptr), w, sg;

	if ((op == '+' || op == '-') && isptr(ta) && !isptr(tb)) {
		uint32_t size = objsize(CT.base[ct_unqual(ta)], "pointer arithmetic");

		b = cv(b, R(d + 1), tb, ptrint(), s);
		if (size != 1) {
			konst(s, size);
			word(O_MUL, pw, R(d + 1), b, s);
			b = R(d + 1);
		}
		word(op == '+' ? O_ADD : O_SUB, pw, o, a, b);
		return CT.kind[ct_unqual(ta)] == CT_PTR ? ta : ct_ptr(CT.base[ct_unqual(ta)]);
	}
	if (op == '+' && isptr(tb) && !isptr(ta)) {
		uint32_t size = objsize(CT.base[ct_unqual(tb)], "pointer arithmetic");

		a = cv(a, o, ta, ptrint(), s);
		if (size != 1) {
			konst(s, size);
			word(O_MUL, pw, o, a, s);
			a = o;
		}
		word(O_ADD, pw, o, a, b);
		return CT.kind[ct_unqual(tb)] == CT_PTR ? tb : ct_ptr(CT.base[ct_unqual(tb)]);
	}
	if (op == '-' && isptr(ta) && isptr(tb)) {
		uint32_t size = objsize(CT.base[ct_unqual(ta)], "pointer arithmetic");

		word(O_SUB, pw, o, a, b);
		if (size != 1) {
			konst(s, size);
			word(O_DIVS, pw, o, o, s);
		}
		return ct_basic(L.tg->size_ptr == L.tg->size_int ? CT_INT :
		    L.tg->size_ptr == L.tg->size_long ? CT_LONG : CT_LLONG);
	}
	switch (op) {
	case CO_SHL: case CO_SHR:
		tu = ct_promote(ta);
		a = cv(a, o, ta, tu, s);
		w = need(tu, &sg, "a shift");
		word(op == CO_SHL ? O_SHL : sg ? O_SHRS : O_SHRU, w, o, a, b);
		return tu;
	case '<': case '>': case CO_LE: case CO_GE: case CO_EQ: case CO_NE:
		if (isptr(ta) || isptr(tb)) {
			tu = ptrint();
			if (!isptr(ta))
				a = cv(a, o, ta, tu, s);
			if (!isptr(tb))
				b = cv(b, R(d + 1), tb, tu, s);
		} else {
			tu = ct_usual(ta, tb);
			a = cv(a, o, ta, tu, s);
			b = cv(b, R(d + 1), tb, tu, s);
		}
		w = need(tu, &sg, "a comparison");
		switch (op) {
		case '<': word(sg ? O_LTS : O_LTU, w, o, a, b); break;
		case '>': word(sg ? O_LTS : O_LTU, w, o, b, a); break;
		case CO_LE: word(sg ? O_LES : O_LEU, w, o, a, b); break;
		case CO_GE: word(sg ? O_LES : O_LEU, w, o, b, a); break;
		case CO_EQ: word(O_EQ, w, o, a, b); break;
		default: word(O_NE, w, o, a, b); break;
		}
		return ct_basic(CT_INT);
	}
	tu = ct_usual(ta, tb);
	a = cv(a, o, ta, tu, s);
	b = cv(b, R(d + 1), tb, tu, s);
	w = need(tu, &sg, "arithmetic");
	switch (op) {
	case '+': word(O_ADD, w, o, a, b); break;
	case '-': word(O_SUB, w, o, a, b); break;
	case '*': word(O_MUL, w, o, a, b); break;
	case '/': word(sg ? O_DIVS : O_DIVU, w, o, a, b); break;
	case '%': word(sg ? O_REMS : O_REMU, w, o, a, b); break;
	case '&': word(O_AND, w, o, a, b); break;
	case '|': word(O_OR, w, o, a, b); break;
	case '^': word(O_XOR, w, o, a, b); break;
	default: refuse("the operator %lld", (long long)op);
	}
	return tu;
}

static void
call(uint32_t n, int d)
{
	uint32_t callee = A_.a[n], ft = ct_unqual(A_.ty[callee]), na = A_.c[n], i;
	uint32_t direct = 0;
	int j;

	if (CT.kind[ft] == CT_PTR)
		ft = ct_unqual(CT.base[ft]);
	if (CT.kind[ft] != CT_FUNC)
		refuse("a call of what is not a function");
	if (CT.variadic[ft])
		refuse("a call of a function with variable arguments");
	if (na > MAXARG)
		refuse("a call with more than %d arguments", MAXARG);
	if (CT.kind[ct_unqual(CT.base[ft])] != CT_VOID)
		need(CT.base[ft], NULL, "a function's result");
	deep(d + (int)na + 1);
	for (i = 0; i < na; i++) {
		uint32_t a = A_.lst[A_.b[n] + i];
		uint32_t pt = i < CT.nf[ft] ? CT.fty[CT.fst[ft] + i] :
		    isptr(A_.ty[a]) ? ptrint() : ct_promote(A_.ty[a]);

		need(pt, NULL, "an argument");
		gen(a, d + (int)i);
		conv(R(d + (int)i), A_.ty[a], pt, R(d + (int)i + 1));
	}
	if (A_.kind[callee] == CA_ID && S_.kind[A_.iv[callee]] == CS_FUNC) {
		direct = L.fnlab[A_.iv[callee]];
		if (direct == 0)
			refuse("the function %s, which another unit defines",
			    sym_str(S_.name[A_.iv[callee]]));
	} else {
		gen(callee, d + (int)na);
	}
	/* the values below d are in use: the callee has the same registers */
	for (j = 0; j < d; j++)
		mem(O_ST, 3, R(j), R_SP, 8 + 8 * j);
	if ((uint32_t)d > L.fsave)
		L.fsave = (uint32_t)d;
	keep(n, O_ST);
	for (i = 0; i < na; i++)
		move(i, R(d + (int)i));
	if (direct)
		branch(O_CALL, 0, direct);
	else
		word(O_CALLR, 0, 0, R(d + (int)na), 0);
	move(R(d), 0);
	keep(n, O_LD);
	for (j = 0; j < d; j++)
		mem(O_LD, 3, R(j), R_SP, 8 + 8 * j);
}

/* the value of an expression to R(d), zero-extended from its type's width */
static void
gen(uint32_t n, int d)
{
	uint32_t t = A_.ty[n], a = A_.a[n], b = A_.b[n], l1, l2, tr;
	int k = A_.kind[n], w, sg;

	deep(d);
	switch (k) {
	case CA_NUM: case CA_CHARLIT:
		w = need(t, NULL, "a constant");
		konst(R(d), w == 3 ? (uint64_t)A_.iv[n] :
		    (uint64_t)A_.iv[n] & ((1ull << (8 << w)) - 1));
		return;
	case CA_ID:
		if (S_.kind[A_.iv[n]] == CS_ENUMC) {
			w = need(t, NULL, "a constant");
			konst(R(d), w == 3 ? (uint64_t)S_.val[A_.iv[n]] :
			    (uint64_t)S_.val[A_.iv[n]] & ((1ull << (8 << w)) - 1));
			return;
		}
		if (L.symreg[A_.iv[n]]) {
			move(R(d), L.symreg[A_.iv[n]]);
			return;
		}
		if ((S_.kind[A_.iv[n]] == CS_LOCAL || S_.kind[A_.iv[n]] == CS_PARAM) &&
		    tw(t, NULL) >= 0 && !isptr(t)) {
			mem(O_LD, tw(t, NULL), R(d), R_SP, local_off((uint32_t)A_.iv[n]));
			return;
		}
		addr(n, d);
		load(t, d);
		return;
	case CA_INDEX: case CA_MEMBER: case CA_ARROW: case CA_DEREF:
		addr(n, d);
		load(t, d);
		return;
	case CA_ADDR:
		addr(a, d);
		return;
	case CA_CALL:
		call(n, d);
		return;
	case CA_CAST:
		if (isptr(A_.ty[a]) && CT.kind[ct_unqual(A_.ty[a])] != CT_PTR &&
		    A_.kind[a] != CA_CALL) {
			addr(a, d);
			conv(R(d), ptrint(), t, R(d + 1));
			return;
		}
		gen(a, d);
		conv(R(d), A_.ty[a], t, R(d + 1));
		return;
	case CA_PLUS:
		gen(a, d);
		conv(R(d), A_.ty[a], t, R(d + 1));
		return;
	case CA_NEG: case CA_BNOT:
		gen(a, d);
		conv(R(d), A_.ty[a], t, R(d + 1));
		w = need(t, NULL, "arithmetic");
		imm32(O_LI, R(d + 1), k == CA_NEG ? 0 : -1);
		if (k == CA_NEG)
			word(O_SUB, w, R(d), R(d + 1), R(d));
		else
			word(O_XOR, w, R(d), R(d), R(d + 1));
		return;
	case CA_LNOT:
		gen(a, d);
		w = need(A_.ty[a], NULL, "a test");
		imm32(O_LI, R(d + 1), 0);
		word(O_EQ, w, R(d), R(d), R(d + 1));
		return;
	case CA_BIN: {
		uint32_t ra, rb;

		/* the left operand's register is read after the right one
		 * is worked out: only where that changes nothing */
		if (simple(b)) {
			ra = val(a, d);
		} else {
			gen(a, d);
			ra = R(d);
		}
		rb = val(b, d + 1);
		tr = binary(A_.iv[n], A_.ty[a], A_.ty[b], d, ra, rb);
		conv(R(d), tr, t, R(d + 1));
		return;
	}
	case CA_LAND: case CA_LOR:
		l1 = newlab();
		l2 = newlab();
		need(A_.ty[a], NULL, "a test");
		need(A_.ty[b], NULL, "a test");
		gen(a, d);
		branch(k == CA_LAND ? O_BZ : O_BNZ, R(d), l1);
		gen(b, d);
		branch(k == CA_LAND ? O_BZ : O_BNZ, R(d), l1);
		imm32(O_LI, R(d), k == CA_LAND ? 1 : 0);
		branch(O_BR, 0, l2);
		setlab(l1);
		imm32(O_LI, R(d), k == CA_LAND ? 0 : 1);
		setlab(l2);
		return;
	case CA_COND:
		l1 = newlab();
		l2 = newlab();
		need(A_.ty[a], NULL, "a test");
		gen(a, d);
		branch(O_BZ, R(d), l1);
		gen(b, d);
		conv(R(d), A_.ty[b], t, R(d + 1));
		branch(O_BR, 0, l2);
		setlab(l1);
		gen(A_.c[n], d);
		conv(R(d), A_.ty[A_.c[n]], t, R(d + 1));
		setlab(l2);
		return;
	case CA_COMMA:
		gen(a, d);
		gen(b, d);
		return;
	case CA_ASSIGN:
		w = need(A_.ty[a], NULL, "an assignment to an object");
		if (A_.kind[a] == CA_ID && L.symreg[A_.iv[a]]) {
			uint32_t r = L.symreg[A_.iv[a]];

			if (A_.iv[n] == '=' || A_.iv[n] == 0) {
				gen(b, d);
				conv(R(d), A_.ty[b], A_.ty[a], R(d + 1));
			} else {
				uint32_t ra = r, rb;

				if (!simple(b)) {
					move(R(d), r);
					ra = R(d);
				}
				rb = val(b, d + 1);
				tr = binary(A_.iv[n], A_.ty[a], A_.ty[b], d, ra, rb);
				conv(R(d), tr, A_.ty[a], R(d + 1));
			}
			move(r, R(d));
			return;
		}
		addr(a, d);
		if (A_.iv[n] == '=' || A_.iv[n] == 0) {
			gen(b, d + 1);
			conv(R(d + 1), A_.ty[b], A_.ty[a], R(d + 2));
		} else {
			mem(O_LD, w, R(d + 1), R(d), 0);
			gen(b, d + 2);
			tr = binary(A_.iv[n], A_.ty[a], A_.ty[b], d + 1, R(d + 1), R(d + 2));
			conv(R(d + 1), tr, A_.ty[a], R(d + 2));
		}
		mem(O_ST, w, R(d + 1), R(d), 0);
		move(R(d), R(d + 1));
		return;
	case CA_PREINC: case CA_PREDEC: case CA_POSTINC: case CA_POSTDEC:
		w = need(A_.ty[a], &sg, "an increment of an object");
		if (isbool(A_.ty[a]))
			refuse("an increment of a bool");
		if (A_.kind[a] == CA_ID && L.symreg[A_.iv[a]]) {
			uint32_t r = L.symreg[A_.iv[a]];

			move(R(d + 1), r);
			konst(R(d + 2), isptr(A_.ty[a]) ?
			    objsize(CT.base[ct_unqual(A_.ty[a])], "pointer arithmetic") : 1);
			word(k == CA_PREINC || k == CA_POSTINC ? O_ADD : O_SUB, w, r,
			    R(d + 1), R(d + 2));
			move(R(d), k == CA_PREINC || k == CA_PREDEC ? r : R(d + 1));
			return;
		}
		addr(a, d);
		mem(O_LD, w, R(d + 1), R(d), 0);
		konst(R(d + 2), isptr(A_.ty[a]) ?
		    objsize(CT.base[ct_unqual(A_.ty[a])], "pointer arithmetic") : 1);
		word(k == CA_PREINC || k == CA_POSTINC ? O_ADD : O_SUB, w, R(d + 3),
		    R(d + 1), R(d + 2));
		mem(O_ST, w, R(d + 3), R(d), 0);
		move(R(d), k == CA_PREINC || k == CA_PREDEC ? R(d + 3) : R(d + 1));
		return;
	case CA_STR:
		addr(n, d);
		return;
	case CA_FNUM:
		refuse("a floating constant");
	}
	refuse("this kind of expression (%d)", k);
}

/* ---- statements ---- */

/* an initialiser of a local object at frame offset off */
static void
init_local(uint32_t t, uint32_t n, int64_t off)
{
	uint32_t i;

	t = ct_unqual(t);
	if (A_.kind[n] == CA_INIT) {
		for (i = 0; i < A_.b[n]; i++) {
			uint32_t e = A_.lst[A_.a[n] + i];

			if (A_.d[e] && A_.kind[e] != CA_COND && A_.kind[e] != CA_FOR)
				refuse("an initialiser with a designator");
			if (CT.kind[t] == CT_ARRAY) {
				if (CT.count[t] >= 0 && (int64_t)i >= CT.count[t])
					refuse("more initialisers than elements");
				init_local(CT.base[t], e, off + i * objsize(CT.base[t], "an element"));
			} else if (CT.kind[t] == CT_STRUCT || CT.kind[t] == CT_UNION) {
				uint32_t f = CT.fst[t] + i;

				if (i >= CT.nf[t] || (CT.kind[t] == CT_UNION && i > 0))
					refuse("more initialisers than members");
				if (CT.fbits[f])
					refuse("a bit-field");
				init_local(CT.fty[f], e, off + CT.foff[f]);
			} else if (i == 0) {
				init_local(t, e, off);
			} else {
				refuse("more than one initialiser of a scalar");
			}
		}
		return;
	}
	if (CT.kind[t] == CT_ARRAY && A_.kind[n] == CA_STR) {
		uint32_t len;
		const char *s = string_init(t, n, &len);

		for (i = 0; i < len; i++) {
			imm32(O_LI, R(0), (unsigned char)s[i]);
			mem(O_ST, 0, R(0), R_SP, off + i);
		}
		return;
	}
	if (CT.kind[t] == CT_ARRAY || tw(t, NULL) < 0)
		refuse("an initialiser of an aggregate without braces");
	gen(n, 0);
	conv(R(0), A_.ty[n], t, R(1));
	mem(O_ST, tw(t, NULL), R(0), R_SP, off);
}

static void
decl(uint32_t n)
{
	uint32_t s = (uint32_t)A_.iv[n], t = S_.ty[s], init = A_.a[n];

	if (S_.kind[s] == CS_GLOBAL) {		/* static storage in a block */
		(void)data_addr(s);
		if (init)
			init_data(t, init, L.symoff[s]);
		return;
	}
	if (S_.kind[s] != CS_LOCAL)
		return;				/* a function, an enum constant */
	L.symoff[s] = frame_alloc(objsize(t, "an object"), CT.align[ct_unqual(t)]);
	if (init == 0)
		return;
	if (L.symreg[s]) {
		gen(init, 0);
		conv(R(0), A_.ty[init], t, R(1));
		move(L.symreg[s], R(0));
		return;
	}
	if (A_.kind[init] == CA_INIT || A_.kind[init] == CA_STR) {
		/* the members with no initialiser are zero */
		uint32_t size = CT.size[ct_unqual(t)], at = 0;

		imm32(O_LI, R(0), 0);
		while (at < size) {
			int w = size - at >= 8 && CT.align[ct_unqual(t)] >= 8 ? 3 :
			    size - at >= 4 && CT.align[ct_unqual(t)] >= 4 ? 2 :
			    size - at >= 2 && CT.align[ct_unqual(t)] >= 2 ? 1 : 0;

			mem(O_ST, w, R(0), R_SP, local_off(s) + at);
			at += 1u << w;
		}
	}
	init_local(t, init, local_off(s));
}

/* a label for each case and default of the switch whose body is n */
static void
cases(uint32_t n, int d, uint32_t *deflab)
{
	uint32_t i;

	if (n == 0)
		return;
	switch (A_.kind[n]) {
	case CA_BLOCK:
		for (i = 0; i < A_.b[n]; i++)
			cases(A_.lst[A_.a[n] + i], d, deflab);
		return;
	case CA_CASE:
		L.caselab[n] = newlab();
		konst(R(d + 1), (uint64_t)A_.iv[n] & 0xffffffffffffffffull);
		word(O_EQ, 3, R(d + 1), R(d), R(d + 1));
		branch(O_BNZ, R(d + 1), L.caselab[n]);
		cases(A_.a[n], d, deflab);
		return;
	case CA_DEFAULT:
		L.caselab[n] = *deflab = newlab();
		cases(A_.a[n], d, deflab);
		return;
	case CA_IF:
		cases(A_.b[n], d, deflab);
		cases(A_.c[n], d, deflab);
		return;
	case CA_WHILE:
		cases(A_.b[n], d, deflab);
		return;
	case CA_DO: case CA_LABEL:
		cases(A_.a[n], d, deflab);
		return;
	case CA_FOR:
		cases(A_.d[n], d, deflab);
		return;
	}
}

/* the register with a condition's value */
static uint32_t
test(uint32_t n)
{
	need(A_.ty[n], NULL, "a test");
	return val(n, 0);
}

static void
stmt(uint32_t n)
{
	uint32_t a, b, l1, l2, l3, i;

	if (n == 0)
		return;
	a = A_.a[n];
	b = A_.b[n];
	if (A_.kind[n] < CA_BLOCK) {
		gen(n, 0);
		return;
	}
	switch (A_.kind[n]) {
	case CA_BLOCK:
		for (i = 0; i < b; i++)
			stmt(A_.lst[a + i]);
		return;
	case CA_EXPR:
		if (a)
			gen(a, 0);
		return;
	case CA_EMPTY: case CA_TYPEDEF:
		return;
	case CA_DECL: case CA_GDECL:
		decl(n);
		return;
	case CA_IF:
		l1 = newlab();
		l2 = newlab();
		branch(O_BZ, test(a), l1);
		stmt(b);
		if (A_.c[n])
			branch(O_BR, 0, l2);
		setlab(l1);
		stmt(A_.c[n]);
		setlab(l2);
		return;
	case CA_WHILE: case CA_DO: case CA_FOR: {
		uint32_t cond = A_.kind[n] == CA_DO ? b : A_.kind[n] == CA_FOR ? b : a;
		uint32_t body = A_.kind[n] == CA_DO ? a : A_.kind[n] == CA_FOR ? A_.d[n] : b;

		uint32_t l4;

		l1 = newlab();		/* the body */
		l2 = newlab();		/* continue: a for's step, else the test */
		l3 = newlab();		/* break */
		l4 = newlab();		/* the test */
		if (L.nbrk == 64 || L.ncnt == 64)
			refuse("loops nested deeper than 64");
		if (A_.kind[n] == CA_FOR)
			stmt(a);
		if (A_.kind[n] != CA_DO)
			branch(O_BR, 0, l4);
		setlab(l1);
		L.brk[L.nbrk++] = l3;
		L.cnt[L.ncnt++] = l2;
		stmt(body);
		L.nbrk--;
		L.ncnt--;
		setlab(l2);
		if (A_.kind[n] == CA_FOR && A_.c[n])
			gen(A_.c[n], 0);
		setlab(l4);
		if (cond) {
			branch(O_BNZ, test(cond), l1);
		} else {
			branch(O_BR, 0, l1);
		}
		setlab(l3);
		return;
	}
	case CA_RETURN:
		if (a) {
			uint32_t rt = CT.base[L.fty];

			if (CT.kind[ct_unqual(rt)] != CT_VOID)
				move(0, cv(val(a, 0), R(0), A_.ty[a], rt, R(1)));
			else
				gen(a, 0);
		}
		branch(O_BR, 0, L.retlab);
		return;
	case CA_BREAK:
		if (L.nbrk == 0)
			refuse("a break outside a loop or a switch");
		branch(O_BR, 0, L.brk[L.nbrk - 1]);
		return;
	case CA_CONTINUE:
		if (L.ncnt == 0)
			refuse("a continue outside a loop");
		branch(O_BR, 0, L.cnt[L.ncnt - 1]);
		return;
	case CA_SWITCH: {
		uint32_t deflab = 0, tp = ct_promote(A_.ty[a]);
		int sg;

		l3 = newlab();
		if (L.nbrk == 64)
			refuse("loops nested deeper than 64");
		need(tp, &sg, "a switch");
		gen(a, 0);
		conv(R(0), A_.ty[a], tp, R(1));
		/* each case's constant is compared as a 64-bit value: the
		 * controlling value gets its sign above its width */
		if (sg && tw(tp, NULL) < 3)
			word(O_SEXT, tw(tp, NULL), R(0), R(0), 0);
		cases(b, 0, &deflab);
		branch(O_BR, 0, deflab ? deflab : l3);
		L.brk[L.nbrk++] = l3;
		stmt(b);
		L.nbrk--;
		setlab(l3);
		return;
	}
	case CA_CASE: case CA_DEFAULT:
		if (L.caselab[n] == 0)
			refuse("a case outside a switch");
		setlab(L.caselab[n]);
		stmt(a);
		return;
	case CA_GOTO: case CA_LABEL:
		refuse("a goto or a label");
	}
	refuse("this kind of statement (%d)", A_.kind[n]);
}

static void
function(uint32_t fn)
{
	uint32_t s = (uint32_t)A_.iv[fn], np = A_.d[fn], i, frame;

	L.fname = sym_str(S_.name[s]);
	L.fty = ct_unqual(A_.ty[fn]);
	L.floc = 0;
	L.fsave = 0;
	L.nbrk = L.ncnt = 0;
	if (CT.variadic[L.fty])
		refuse("a function with variable arguments");
	if (np > MAXARG)
		refuse("more than %d parameters", MAXARG);
	if (CT.kind[ct_unqual(CT.base[L.fty])] != CT_VOID)
		need(CT.base[L.fty], NULL, "a function's result");
	setlab(L.fnlab[s]);
	L.retlab = newlab();
	frame = L.pass == 2 ? (8 + 8 * L.saves[L.fi] + L.locs[L.fi] + 15) / 16 * 16 : 16;
	if (frame > 32752)
		refuse("a frame above 32752 bytes");
	if (L.pass == 2 && L.lst)
		sb_printf(L.lst, "%s:\n", L.fname);
	mem(O_ADDI, 0, R_SP, R_SP, -(int64_t)frame);
	mem(O_ST, 3, R_LR, R_SP, 0);
	for (i = 0; i < np; i++) {
		uint32_t ps = A_.lst[A_.c[fn] + i], pt = S_.ty[ps];
		int w = need(pt, NULL, "a parameter");

		L.symoff[ps] = frame_alloc(1u << w, 1u << w);
		if (L.symreg[ps])
			move(L.symreg[ps], i);
		else
			mem(O_ST, w, i, R_SP, local_off(ps));
	}
	stmt(A_.a[fn]);
	setlab(L.retlab);
	mem(O_LD, 3, R_LR, R_SP, 0);
	mem(O_ADDI, 0, R_SP, R_SP, frame);
	word(O_JR, 0, 0, R_LR, 0);
	if (L.pass == 1) {
		L.locs[L.fi] = L.floc;
		L.saves[L.fi] = L.fsave;
	}
	L.fi++;
	L.fname = NULL;
}

static void
top(uint32_t n, int what)
{
	uint32_t i;

	switch (A_.kind[n]) {
	case CA_BLOCK:
		for (i = 0; i < A_.b[n]; i++)
			top(A_.lst[A_.a[n] + i], what);
		return;
	case CA_FUNC:
		if (what == 0)
			L.fnlab[A_.iv[n]] = newlab();
		else if (what == 1)
			function(n);
		else if (what == 3)
			analyse(n);
		return;
	case CA_DECL: case CA_GDECL:
		if (what == 2 && S_.kind[A_.iv[n]] == CS_GLOBAL &&
		    !(S_.stclass[A_.iv[n]] == 'e' && A_.a[n] == 0)) {
			(void)data_addr((uint32_t)A_.iv[n]);
			if (A_.a[n])
				init_data(S_.ty[A_.iv[n]], A_.a[n], L.symoff[A_.iv[n]]);
		}
		return;
	}
}

/* the unit as words at base: 1, or 0 with the reason in u->err. The words
 * are the code, then the data as little-endian 64-bit words. */
int
cc_lower(struct cf_unit *u, const struct cc_target *tg, uint64_t base,
    struct cc_image *img, struct sbuf *listing, int objects_in_registers)
{
	uint32_t i, k, nfn = 0;

	memset(&L, 0, sizeof L);
	L.u = u;
	L.tg = tg;
	L.base = base;
	L.lst = listing;
	L.err = &u->err;
	if (tg->big_endian) {
		sb_printf(L.err, "%s: not lowered: a big-endian target", u->path);
		return 0;
	}
	L.symoff = xmalloc((S_.n + 1) * sizeof *L.symoff);
	for (i = 0; i <= S_.n; i++)
		L.symoff[i] = NOOFF;
	L.fnlab = xcalloc(S_.n + 1, sizeof *L.fnlab);
	L.caselab = xcalloc(A_.n + 1, sizeof *L.caselab);
	L.stroff = xmalloc((A_.n + 1) * sizeof *L.stroff);
	for (i = 0; i <= A_.n; i++)
		L.stroff[i] = NOOFF;
	for (k = 0; k < A_.d[0]; k++)
		if (A_.kind[A_.lst[u->top + k]] == CA_FUNC)
			nfn++;
	L.locs = xcalloc(nfn + 1, sizeof *L.locs);
	L.saves = xcalloc(nfn + 1, sizeof *L.saves);
	L.symreg = xcalloc(S_.n + 1, sizeof *L.symreg);
	L.sdecl = xcalloc(S_.n + 1, sizeof *L.sdecl);
	L.shi = xcalloc(S_.n + 1, sizeof *L.shi);
	L.sweight = xcalloc(S_.n + 1, sizeof *L.sweight);
	L.npos = xcalloc(A_.n + 1, sizeof *L.npos);
	L.fregs = xcalloc(nfn + 2, sizeof *L.fregs);
	if (setjmp(L.jb))
		return 0;
	if (objects_in_registers)
		for (k = 0; k < A_.d[0]; k++) {
			uint32_t n = A_.lst[u->top + k];

			if (!(u->tk.fl[A_.t0[n]] & CTF_BUILTIN))
				top(n, 3);
		}
	for (L.pass = 1; L.pass <= 2; L.pass++) {
		L.nw = 0;
		L.nlab = 0;
		L.fi = 0;
		for (i = 0; i < 3; i++)
			for (k = 0; k < A_.d[0]; k++) {
				uint32_t n = A_.lst[u->top + k];

				if (!(u->tk.fl[A_.t0[n]] & CTF_BUILTIN))
					top(n, (int)i);
			}
		if (L.pass == 1)
			L.codewords = L.nw;
	}
	/* the public functions and objects, then the data after the code */
	img->nsym = 0;
	img->sym = xcalloc(S_.n + 1, sizeof *img->sym);
	for (i = 1; i < S_.n; i++) {
		if (S_.stclass[i] == 's')
			continue;
		if (S_.kind[i] == CS_FUNC && L.fnlab[i]) {
			img->sym[img->nsym].name = sym_str(S_.name[i]);
			img->sym[img->nsym].addr = base + 8ull * L.lab[L.fnlab[i]];
			img->sym[img->nsym++].func = 1;
		} else if (S_.kind[i] == CS_GLOBAL && L.symoff[i] != NOOFF) {
			img->sym[img->nsym].name = sym_str(S_.name[i]);
			img->sym[img->nsym].addr = base + 8ull * L.codewords + L.symoff[i];
			img->sym[img->nsym++].func = 0;
		}
	}
	img->ncode = L.nw;
	img->nword = L.nw + (L.ndata + 7) / 8;
	img->word = xcalloc(img->nword + 1, sizeof *img->word);
	memcpy(img->word, L.w, L.nw * sizeof *L.w);
	for (i = 0; i < L.ndata; i++)
		img->word[L.nw + i / 8] |= (uint64_t)L.data[i] << (8 * (i % 8));
	img->base = base;
	return 1;
}
