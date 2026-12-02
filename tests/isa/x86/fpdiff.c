/* fpdiff.c - x86's float forms on this machine's CPU: the cases of x86_fpdiff.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * Writes, as Lisp (fpcases.lisp, loaded before fpdiff.lisp), each SSE/AVX
 * float instruction of the table below run by the host CPU (through its C
 * intrinsic) on random operands (zeros, infinities, quiet and signaling
 * NaNs, denormals, values near overflow and underflow, ordinary ones) under
 * a random MXCSR (rounding control, DAZ, FTZ; every exception masked), with
 * the result and the MXCSR after it: the reference the generated semantics
 * (src/isa/x86/gen, core's IEEE primitives under src/isa/x86/fp.lisp's
 * rules) are checked against. Needs an x86-64 host with the table's ISA
 * extensions (the build's -march=native).
 *
 * A case: (fp-case "FORM" mxcsr a b c imm result mxcsr-after), a, b, c
 * and result 128-bit xmm values (a general-purpose register operand: the
 * low 64 bits of its value; COMISD's result: ZF, PF, CF as bits 2-0), imm
 * the immediate. The operands are registers 0, 1, 2 holding a, b, c: the
 * destination register 0, the sources from register 1 (from 0 for a VEX
 * form whose destination is not a source: VCMPSD's xmm1 xmm1 xmm2). The FMA
 * forms are 213, written as the instruction (see FMA below).
 *
 * usage: fpdiff CASES-PER-FORM SEED
 */
#include <immintrin.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static uint64_t state;
static uint64_t rnd(void)
{
	state ^= state << 13;
	state ^= state >> 7;
	state ^= state << 17;
	return state;
}

static uint64_t mask(int n) { return n >= 64 ? ~(uint64_t)0 : ((uint64_t)1 << n) - 1; }

/* a random value of an IEEE format of WE exponent and WM fraction bits */
static uint64_t gen(int we, int wm)
{
	uint64_t emax = mask(we), bias = mask(we - 1), sign = rnd() & 1, frac = rnd() & mask(wm), e;
	switch (rnd() % 10) {
	case 0: e = 0, frac = 0; break;
	case 1: e = emax, frac = 0; break;
	case 2: e = emax, frac |= (uint64_t)1 << (wm - 1); break;
	case 3: e = emax, frac = (frac & mask(wm - 1)) | 1; break;
	case 4: e = 0, frac |= frac == 0; break;
	case 5: e = 1 + rnd() % 3; break;
	case 6: e = emax - 1 - rnd() % 2; break;
	default: e = bias - 4 + rnd() % 9; break;
	}
	return sign << (we + wm) | e << wm | frac;
}

/* a 128-bit value of lanes of W bits (W 0: integers of random magnitudes) */
static void genv(int w, uint64_t v[2])
{
	int i;
	if (w == 0) {
		for (i = 0; i < 2; i++) {
			uint64_t x = rnd() >> (rnd() % 64), y = rnd() >> (rnd() % 32);
			v[i] = (rnd() & 1 ? -x : x) & mask(rnd() & 1 ? 64 : 32);
			if (rnd() & 1) /* two 32-bit integers */
				v[i] = (uint32_t)(rnd() & 1 ? -y : y) | (uint64_t)(uint32_t)(rnd() >> (rnd() % 64)) << 32;
		}
		return;
	}
	if (w == 64) {
		v[0] = gen(11, 52), v[1] = gen(11, 52);
		return;
	}
	for (i = 0; i < 2; i++)
		v[i] = gen(8, 23) | gen(8, 23) << 32;
}

typedef __m128d (*fpd)(__m128d, __m128d, __m128d);
typedef __m128 (*fps)(__m128, __m128, __m128);
#define PD(name, expr) static __m128d name(__m128d a, __m128d b, __m128d c) { (void)c; return expr; }
#define PS(name, expr) static __m128 name(__m128 a, __m128 b, __m128 c) { (void)c; return expr; }
PD(addsd, _mm_add_sd(a, b)) PD(subsd, _mm_sub_sd(a, b)) PD(mulsd, _mm_mul_sd(a, b)) PD(divsd, _mm_div_sd(a, b))
PD(addpd, _mm_add_pd(a, b)) PD(subpd, _mm_sub_pd(a, b)) PD(mulpd, _mm_mul_pd(a, b)) PD(divpd, _mm_div_pd(a, b))
PD(addsubpd, _mm_addsub_pd(a, b)) PD(haddpd, _mm_hadd_pd(a, b)) PD(hsubpd, _mm_hsub_pd(a, b))
PD(sqrtsd, _mm_sqrt_sd(a, b)) PD(sqrtpd, ((void)a, _mm_sqrt_pd(b))) PD(minsd, _mm_min_sd(a, b)) PD(maxsd, _mm_max_sd(a, b))
PD(minpd, _mm_min_pd(a, b)) PD(maxpd, _mm_max_pd(a, b))
PS(sqrtss, _mm_move_ss(a, _mm_sqrt_ss(b))) PS(sqrtps, ((void)a, _mm_sqrt_ps(b))) PS(minss, _mm_min_ss(a, b))
PS(maxss, _mm_max_ss(a, b)) PS(minps, _mm_min_ps(a, b)) PS(maxps, _mm_max_ps(a, b))
/* The FMA forms by the instruction itself, not the intrinsic: which of 132,
 * 213 and 231 an intrinsic becomes is the compiler's choice (clang takes 213
 * for operands in xmm0-xmm2, gcc 132), and of two NaN operands the form's
 * operand order says which is returned */
#define FMA(type, name) static type name(type a, type b, type c) 	{ __asm__("v" #name " %2, %1, %0" : "+x"(a) : "x"(b), "x"(c)); return a; }
FMA(__m128d, fmadd213sd) FMA(__m128d, fmsub213sd) FMA(__m128d, fnmadd213sd) FMA(__m128d, fnmsub213sd)
FMA(__m128d, fmadd213pd) FMA(__m128d, fmsub213pd) FMA(__m128d, fnmadd213pd) FMA(__m128d, fnmsub213pd)
FMA(__m128d, fmaddsub213pd) FMA(__m128d, fmsubadd213pd)
FMA(__m128, fmadd213ss) FMA(__m128, fmsub213ss) FMA(__m128, fnmadd213ss) FMA(__m128, fnmsub213ss)
FMA(__m128, fmadd213ps) FMA(__m128, fmsub213ps) FMA(__m128, fnmadd213ps) FMA(__m128, fnmsub213ps)
FMA(__m128, fmaddsub213ps) FMA(__m128, fmsubadd213ps)
/* the immediate of a form that has one (a constant in its intrinsic: a switch over every value) */
static int g_imm;
#define C1(e, i) case i: return e(i);
#define C4(e, i) C1(e, i) C1(e, i + 1) C1(e, i + 2) C1(e, i + 3)
#define C16(e) C4(e, 0) C4(e, 4) C4(e, 8) C4(e, 12)
#define C32(e) C16(e) C4(e, 16) C4(e, 20) C4(e, 24) C4(e, 28)
#define IMM(name, type, cases, expr) \
	static type name(type a, type b, type c) { (void)c; switch (g_imm) { cases(expr) } return a; }
#define CMPSD(i) _mm_cmp_sd(a, b, i)
#define CMPPD(i) _mm_cmp_pd(a, b, i)
#define CMPSS(i) _mm_cmp_ss(a, b, i)
#define CMPPS(i) _mm_cmp_ps(a, b, i)
#define ROUNDSD(i) _mm_round_sd(a, b, i)
#define ROUNDSS(i) _mm_round_ss(a, b, i)
#define ROUNDPD(i) _mm_round_pd(b, i)
#define ROUNDPS(i) _mm_round_ps(b, i)
IMM(cmpsd, __m128d, C32, CMPSD) IMM(cmppd, __m128d, C32, CMPPD) IMM(cmpss, __m128, C32, CMPSS)
IMM(cmpps, __m128, C32, CMPPS) IMM(roundsd, __m128d, C16, ROUNDSD) IMM(roundss, __m128, C16, ROUNDSS)
IMM(roundpd, __m128d, C16, ROUNDPD) IMM(roundps, __m128, C16, ROUNDPS)

/* (U)COMISD: only the instruction (its MXCSR); the flags come from the category after */
static volatile int g_sink;
PD(comisd, (g_sink = _mm_comieq_sd(a, b), a)) PD(ucomisd, (g_sink = _mm_ucomieq_sd(a, b), a))
PS(comiss, (g_sink = _mm_comieq_ss(a, b), a)) PS(ucomiss, (g_sink = _mm_ucomieq_ss(a, b), a))

/* conversions; a general-purpose register operand is the low 64 bits of its vector */
#define CI(x) _mm_castsi128_pd(x)
#define CS(x) _mm_castps_pd(x)
#define AS(x) _mm_castpd_ps(x)
#define AI(x) _mm_castpd_si128(x)
#define LO(x) _mm_cvtsi128_si64(AI(x))
PD(cvtsd2ss, CS(_mm_cvtsd_ss(AS(a), b))) PD(cvtss2sd, _mm_cvtss_sd(a, AS(b))) PD(cvtpd2ps, ((void)a, CS(_mm_cvtpd_ps(b))))
PD(cvtps2pd, ((void)a, _mm_cvtps_pd(AS(b)))) PD(cvtdq2pd, ((void)a, _mm_cvtepi32_pd(AI(b))))
PD(cvtdq2ps, ((void)a, CS(_mm_cvtepi32_ps(AI(b))))) PD(cvtps2dq, ((void)a, CI(_mm_cvtps_epi32(AS(b)))))
PD(cvttps2dq, ((void)a, CI(_mm_cvttps_epi32(AS(b)))))
PD(cvttpd2dq, ((void)a, CI(_mm_cvttpd_epi32(b))))
PD(cvtsd2si32, ((void)a, CI(_mm_cvtsi64_si128((uint32_t)_mm_cvtsd_si32(b)))))
PD(cvtsd2si64, ((void)a, CI(_mm_cvtsi64_si128(_mm_cvtsd_si64(b)))))
PD(cvttsd2si32, ((void)a, CI(_mm_cvtsi64_si128((uint32_t)_mm_cvttsd_si32(b)))))
PD(cvttsd2si64, ((void)a, CI(_mm_cvtsi64_si128(_mm_cvttsd_si64(b)))))
PD(cvtss2si32, ((void)a, CI(_mm_cvtsi64_si128((uint32_t)_mm_cvtss_si32(AS(b))))))
PD(cvtss2si64, ((void)a, CI(_mm_cvtsi64_si128(_mm_cvtss_si64(AS(b))))))
PD(cvttss2si32, ((void)a, CI(_mm_cvtsi64_si128((uint32_t)_mm_cvttss_si32(AS(b))))))
PD(cvttss2si64, ((void)a, CI(_mm_cvtsi64_si128(_mm_cvttss_si64(AS(b))))))
PD(cvtsi2sd32, _mm_cvtsi32_sd(a, (int)LO(b))) PD(cvtsi2sd64, _mm_cvtsi64_sd(a, LO(b)))
PD(cvtsi2ss32, CS(_mm_cvtsi32_ss(AS(a), (int)LO(b)))) PD(cvtsi2ss64, CS(_mm_cvtsi64_ss(AS(a), LO(b))))
PS(addss, _mm_add_ss(a, b)) PS(subss, _mm_sub_ss(a, b)) PS(mulss, _mm_mul_ss(a, b)) PS(divss, _mm_div_ss(a, b))
PS(addps, _mm_add_ps(a, b)) PS(subps, _mm_sub_ps(a, b)) PS(mulps, _mm_mul_ps(a, b)) PS(divps, _mm_div_ps(a, b))
PS(addsubps, _mm_addsub_ps(a, b)) PS(haddps, _mm_hadd_ps(a, b)) PS(hsubps, _mm_hsub_ps(a, b))

static const struct {
	const char *form;
	int w;
	fpd d;
	fps s;
	int imm; /* the immediate's bits (0: none); -1: COMISD's flags */
} forms[] = {
	{"CMPSD.XMM.XMM/M64.IMM8", 64, cmpsd, 0, 3}, {"CMPPD.XMM.XMM/M128.IMM8", 64, cmppd, 0, 3},
	{"CMPSS.XMM.XMM/M32.IMM8", 32, 0, cmpss, 3}, {"CMPPS.XMM.XMM/M128.IMM8", 32, 0, cmpps, 3},
	{"VCMPSD.XMM.XMM.XMM/M64.IMM8", 64, cmpsd, 0, 5}, {"VCMPPD.XMM.XMM.XMM/M128.IMM8", 64, cmppd, 0, 5},
	{"VCMPSS.XMM.XMM.XMM/M32.IMM8", 32, 0, cmpss, 5}, {"VCMPPS.XMM.XMM.XMM/M128.IMM8", 32, 0, cmpps, 5},
	{"ROUNDSD.XMM.XMM/M64.IMM8", 64, roundsd, 0, 4}, {"ROUNDPD.XMM.XMM/M128.IMM8", 64, roundpd, 0, 4},
	{"ROUNDSS.XMM.XMM/M32.IMM8", 32, 0, roundss, 4}, {"ROUNDPS.XMM.XMM/M128.IMM8", 32, 0, roundps, 4},
	{"COMISD.XMM.XMM/M64", 64, comisd, 0, -1},   {"UCOMISD.XMM.XMM/M64", 64, ucomisd, 0, -1},
	{"COMISS.XMM.XMM/M32", 32, 0, comiss, -1},   {"UCOMISS.XMM.XMM/M32", 32, 0, ucomiss, -1},
	{"ADDSD.XMM.XMM/M64", 64, addsd, 0, 0},	   {"SUBSD.XMM.XMM/M64", 64, subsd, 0, 0},
	{"MULSD.XMM.XMM/M64", 64, mulsd, 0, 0},	   {"DIVSD.XMM.XMM/M64", 64, divsd, 0, 0},
	{"ADDPD.XMM.XMM/M128", 64, addpd, 0, 0},	   {"SUBPD.XMM.XMM/M128", 64, subpd, 0, 0},
	{"MULPD.XMM.XMM/M128", 64, mulpd, 0, 0},	   {"DIVPD.XMM.XMM/M128", 64, divpd, 0, 0},
	{"ADDSUBPD.XMM.XMM/M128", 64, addsubpd, 0, 0}, {"HADDPD.XMM.XMM/M128", 64, haddpd, 0, 0},
	{"HSUBPD.XMM.XMM/M128", 64, hsubpd, 0, 0},	   {"SQRTSD.XMM.XMM/M64", 64, sqrtsd, 0, 0},
	{"SQRTPD.XMM.XMM/M128", 64, sqrtpd, 0, 0},	   {"MINSD.XMM.XMM/M64", 64, minsd, 0, 0},
	{"MAXSD.XMM.XMM/M64", 64, maxsd, 0, 0},	   {"MINPD.XMM.XMM/M128", 64, minpd, 0, 0},
	{"MAXPD.XMM.XMM/M128", 64, maxpd, 0, 0},
	{"VFMADD213SD.XMM.XMM.XMM/M64", 64, fmadd213sd, 0, 0}, {"VFMSUB213SD.XMM.XMM.XMM/M64", 64, fmsub213sd, 0, 0},
	{"VFNMADD213SD.XMM.XMM.XMM/M64", 64, fnmadd213sd, 0, 0}, {"VFNMSUB213SD.XMM.XMM.XMM/M64", 64, fnmsub213sd, 0, 0},
	{"VFMADD213PD.XMM.XMM.XMM/M128", 64, fmadd213pd, 0, 0}, {"VFMSUB213PD.XMM.XMM.XMM/M128", 64, fmsub213pd, 0, 0},
	{"VFNMADD213PD.XMM.XMM.XMM/M128", 64, fnmadd213pd, 0, 0}, {"VFNMSUB213PD.XMM.XMM.XMM/M128", 64, fnmsub213pd, 0, 0},
	{"VFMADDSUB213PD.XMM.XMM.XMM/M128", 64, fmaddsub213pd, 0, 0}, {"VFMSUBADD213PD.XMM.XMM.XMM/M128", 64, fmsubadd213pd, 0, 0},
	{"SQRTSS.XMM.XMM/M32", 32, 0, sqrtss, 0},	   {"SQRTPS.XMM.XMM/M128", 32, 0, sqrtps, 0},
	{"MINSS.XMM.XMM/M32", 32, 0, minss, 0},	   {"MAXSS.XMM.XMM/M32", 32, 0, maxss, 0},
	{"MINPS.XMM.XMM/M128", 32, 0, minps, 0},	   {"MAXPS.XMM.XMM/M128", 32, 0, maxps, 0},
	{"VFMADD213SS.XMM.XMM.XMM/M32", 32, 0, fmadd213ss, 0}, {"VFMSUB213SS.XMM.XMM.XMM/M32", 32, 0, fmsub213ss, 0},
	{"VFNMADD213SS.XMM.XMM.XMM/M32", 32, 0, fnmadd213ss, 0}, {"VFNMSUB213SS.XMM.XMM.XMM/M32", 32, 0, fnmsub213ss, 0},
	{"VFMADD213PS.XMM.XMM.XMM/M128", 32, 0, fmadd213ps, 0}, {"VFMSUB213PS.XMM.XMM.XMM/M128", 32, 0, fmsub213ps, 0},
	{"VFNMADD213PS.XMM.XMM.XMM/M128", 32, 0, fnmadd213ps, 0}, {"VFNMSUB213PS.XMM.XMM.XMM/M128", 32, 0, fnmsub213ps, 0},
	{"VFMADDSUB213PS.XMM.XMM.XMM/M128", 32, 0, fmaddsub213ps, 0}, {"VFMSUBADD213PS.XMM.XMM.XMM/M128", 32, 0, fmsubadd213ps, 0},
	{"ADDSS.XMM.XMM/M32", 32, 0, addss, 0},	   {"SUBSS.XMM.XMM/M32", 32, 0, subss, 0},
	{"MULSS.XMM.XMM/M32", 32, 0, mulss, 0},	   {"DIVSS.XMM.XMM/M32", 32, 0, divss, 0},
	{"ADDPS.XMM.XMM/M128", 32, 0, addps, 0},	   {"SUBPS.XMM.XMM/M128", 32, 0, subps, 0},
	{"MULPS.XMM.XMM/M128", 32, 0, mulps, 0},	   {"DIVPS.XMM.XMM/M128", 32, 0, divps, 0},
	{"ADDSUBPS.XMM.XMM/M128", 32, 0, addsubps, 0}, {"HADDPS.XMM.XMM/M128", 32, 0, haddps, 0},
	{"HSUBPS.XMM.XMM/M128", 32, 0, hsubps, 0},
	{"CVTSD2SS.XMM.XMM/M64", 64, cvtsd2ss, 0, 0},  {"CVTSS2SD.XMM.XMM/M32", 32, cvtss2sd, 0, 0},
	{"CVTPD2PS.XMM.XMM/M128", 64, cvtpd2ps, 0, 0}, {"CVTPS2PD.XMM.XMM/M64", 32, cvtps2pd, 0, 0},
	{"CVTDQ2PD.XMM.XMM/M64", 0, cvtdq2pd, 0, 0},   {"CVTDQ2PS.XMM.XMM/M128", 0, cvtdq2ps, 0, 0},
	{"CVTPS2DQ.XMM.XMM/M128", 32, cvtps2dq, 0, 0}, {"CVTTPS2DQ.XMM.XMM/M128", 32, cvttps2dq, 0, 0},
	{"CVTTPD2DQ.XMM.XMM/M128", 64, cvttpd2dq, 0, 0},
	{"CVTSD2SI.R32.XMM/M64", 64, cvtsd2si32, 0, 0}, {"CVTSD2SI.R64.XMM/M64", 64, cvtsd2si64, 0, 0},
	{"CVTTSD2SI.R32.XMM/M64", 64, cvttsd2si32, 0, 0}, {"CVTTSD2SI.R64.XMM/M64", 64, cvttsd2si64, 0, 0},
	{"CVTSS2SI.R32.XMM/M32", 32, cvtss2si32, 0, 0}, {"CVTSS2SI.R64.XMM/M32", 32, cvtss2si64, 0, 0},
	{"CVTTSS2SI.R32.XMM/M32", 32, cvttss2si32, 0, 0}, {"CVTTSS2SI.R64.XMM/M32", 32, cvttss2si64, 0, 0},
	{"CVTSI2SD.XMM.R32/M32", 0, cvtsi2sd32, 0, 0},   {"CVTSI2SD.XMM.R/M64", 0, cvtsi2sd64, 0, 0},
	{"CVTSI2SS.XMM.R/M32", 0, cvtsi2ss32, 0, 0},   {"CVTSI2SS.XMM.R/M64", 0, cvtsi2ss64, 0, 0},
};

static volatile uint64_t va[2], vb[2], vc[2];

static double f64v(uint64_t u)
{
	double d;
	memcpy(&d, &u, 8);
	return d;
}
static float f32v(uint64_t u)
{
	uint32_t v = (uint32_t)u;
	float f;
	memcpy(&f, &v, 4);
	return f;
}

int main(int argc, char **argv)
{
	int n = argc > 1 ? atoi(argv[1]) : 20, i, k, total = 0;
	unsigned csr0 = _mm_getcsr();
	state = argc > 2 ? strtoull(argv[2], NULL, 0) * 0x9E3779B97F4A7C15ull | 1 : 1;
	printf(";; generated by tests/isa/x86/fpdiff.c (seed %s) on this machine's CPU: see there\n",
	       argc > 2 ? argv[2] : "1");
	printf("(in-package :isa.x86)\n(defparameter *fp-cases* nil)\n");
	printf("(defmacro fp-case (&rest c) `(push ',c *fp-cases*))\n");
	for (k = 0; k < (int)(sizeof forms / sizeof forms[0]); k++)
		for (i = 0; i < n; i++) {
			uint64_t a[2], b[2], c[2], r[2];
			/* rounding control, DAZ, FTZ at random; every exception masked, no flag set */
			unsigned csr = 0x1F80u | (unsigned)(rnd() % 4) << 13 | (unsigned)(rnd() & 1) << 6 |
				       (unsigned)(rnd() & 1) << 15, after;
			genv(forms[k].w, a);
			genv(forms[k].w, b);
			genv(forms[k].w, c);
			if (forms[k].imm > 0) /* ROUNDSD: imm8[7:4] are reserved */
				g_imm = (int)(rnd() % (1u << forms[k].imm));
			else
				g_imm = 0;
			if ((forms[k].imm == 3 || forms[k].imm == 5 || forms[k].imm < 0) && rnd() % 3 == 0)
				b[0] = a[0], b[1] = a[1]; /* equal operands: the comparisons' equal case */
			va[0] = a[0], va[1] = a[1], vb[0] = b[0], vb[1] = b[1], vc[0] = c[0], vc[1] = c[1];
			_mm_setcsr(csr);
			if (forms[k].d) {
				__m128d x, y, w, z;
				memcpy(&x, (const void *)va, 16);
				memcpy(&y, (const void *)vb, 16);
				memcpy(&w, (const void *)vc, 16);
				z = forms[k].d(x, y, w);
				after = _mm_getcsr();
				memcpy(r, &z, 16);
			} else {
				__m128 x, y, w, z;
				memcpy(&x, (const void *)va, 16);
				memcpy(&y, (const void *)vb, 16);
				memcpy(&w, (const void *)vc, 16);
				z = forms[k].s(x, y, w);
				after = _mm_getcsr();
				memcpy(r, &z, 16);
			}
			if (forms[k].imm < 0) {
				/* COMISD's ZF, PF, CF: unordered 111, greater 000, less 001, equal 100, by C's
				   comparisons under the same MXCSR (DAZ) */
				int unord, lt, eq;
				_mm_setcsr(csr);
				if (forms[k].w == 64) {
					double x = f64v(a[0]), y = f64v(b[0]);
					unord = isunordered(x, y), lt = isless(x, y), eq = x == y;
				} else {
					float x = f32v(a[0]), y = f32v(b[0]);
					unord = isunordered(x, y), lt = isless(x, y), eq = x == y;
				}
				r[0] = unord ? 7 : lt ? 1 : eq ? 4 : 0, r[1] = 0;
			}
			_mm_setcsr(csr0);
			printf("(fp-case \"%s\" #x%X #x%016llX%016llX #x%016llX%016llX #x%016llX%016llX %d #x%016llX%016llX "
			       "#x%X)\n",
			       forms[k].form, csr, (unsigned long long)a[1], (unsigned long long)a[0],
			       (unsigned long long)b[1], (unsigned long long)b[0], (unsigned long long)c[1],
			       (unsigned long long)c[0], g_imm, (unsigned long long)r[1],
			       (unsigned long long)r[0], after);
			total++;
		}
	printf(";; %d cases\n", total);
	return 0;
}
