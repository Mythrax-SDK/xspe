# src/isa/vu: the PS2's vector units in micro mode, and the VIF

Package `ISA.VU` (uses `CL` and `CORE`; its arithmetic is `ISA.MIPS`'s,
see below). VU0 and VU1 run micro programs from their micro memories:
64-bit instructions, an upper (FMAC) and a lower (integer, load/store,
FDIV, EFU, branch) half issued together. The VIF decodes the codes a DMA
channel sends into a VU's memories and registers. Both are ISAs:

| File | Role |
|---|---|
| `package.lisp` | the package and its exports |
| `state.lisp` | the `vu` struct (vf, vi, ACC, Q P I R, MAC/status/clip flags, TPC NPC NNPC, memories' bases) and its declarations (`defregs`, `defcontrol`, `defmem`: docs/norm.md), the `vif` struct (its registers, the code being received) |
| `micro.lisp` | ISA `VU-UPPER` and ISA `VU-LOWER` (32-bit words, `definsn` with encodings and semantics), their executors and decoders, `vu-step` (the pair), `vu-run` (to the E bit's delay slot) |
| `vif.lisp` | the VIF codes: NOP STCYCL OFFSET BASE ITOP STMOD MSKPATH3 MARK FLUSH* MSCAL* MSCNT STMASK STROW STCOL MPG DIRECT DIRECTHL UNPACK; `vif-word` |

## Micro instructions

The encodings follow [VUUM]'s tables, and their positions were checked
against PCSX2's micro decode tables ([PCSX2] `pcsx2/VUops.cpp`:
`_UPPER_OPCODE`, `_UPPER_FD_00..11`, `_LOWER_OPCODE`, `LowerOP`,
`LowerOP_T3_00..11`) for every instruction (`vu_vu`). Upper word: I E M
D T flags (31-27), dest (24-21), ft, fs, fd, op (bc in bits 1-0).

* **Arithmetic** is the EE's single precision of
  `src/isa/mips/eefloat.lisp` (no infinities, NaNs or denormals,
  truncation, +-MAX on overflow), shared with the R5900's FPU and VU0's
  macro mode rather than copied: this ISA calls `ISA.MIPS`'s `ee-sum`,
  `ee-diff`, `ee-fmul`, `ee-fdiv`, `ee-fsqrt-pos`, `ee-frsqrt`,
  `ee-fmax`, `ee-fmin`, `ee-itof`, `ee-ftoi`, `ee-flt` (rules around the
  IEEE primitives), so a build or test loading it
  loads `ISA.MIPS` first (the PS2 machine does). A sum or a difference
  (ADD, SUB, their ACC forms, the sum of MADD, MSUB and OPMSUB) is the
  adder's: the smaller operand aligned with one guard bit, from PCSX2's
  Tri-Ace results for ADDi and its unused single-guard-bit routine
  *(unverified on a console; for the instructions other than ADDi an
  inference)*. The square root of -0 is +0 (PCSX2). DIV, SQRT and RSQRT
  truncate, and MADD adds ACC to a clamped product: the FPU's rules for
  them are not a VU's by any source at hand. Flags: MAC per lane (Z S
  U O), status Z S U O I D and their sticky bits, clipping (CLIP shifts 6
  bits in), as VU0's macro mode sets them. The EFU (ESADD ... EEXP)
  computes in IEEE single with the primitives (its own approximations are
  not modelled yet).
* **The pair**: both halves read their operands before either writes;
  when both write the same register the upper's result stays [VUUM]. The
  I bit makes the lower word the I register's value after the upper ran
  (PCSX2's order). A branch's target is taken after the next pair (its
  delay slot: core's `branch-to` on DEFCONTROL's pc/npc/nnpc chain, as
  MIPS's); the E bit ends the program after the next pair.
* **Not modelled yet**: latencies (FMAC results and flags are seen 4
  cycles later on the hardware, Q 7, P up to 54: here at once), the
  EFU's exact approximations (host floats here), VU0's M bit and the
  interlocks with the EE (VCALLMS runs the program at once, src/sys/ps2).

## The VIF

[VUUM] ch. 6 and PCSX2's `Vif_Codes.cpp`, `Vif_Unpack.cpp`. UNPACK
writes vectors of 1-4 elements of 32/16/8 bits (or 5-5-5-1), signed
unless USN; V2 writes v0 v1 v0 v1, V3 reads as V4 (both hardware facts
PCSX2 records); CYCLE's CL/WL skip or fill; MODE 1 offsets by ROW, 2
accumulates ROW, 3 sets ROW; the MASK register writes data, ROW, COL or
nothing per element and cycle row. MSCAL on VIF1 swaps the double buffer
(TOP <- TOPS, DBF flips, TOPS <- BASE (+ OFST)). A machine provides what
the VIF reaches outside its VU by defining again `vif-direct-qword`
(DIRECT's quadwords: the GIF's PATH2), `vif-start-micro`, `vif-raise`
(the interrupt bit), `vif-mskpath3`, and for the VU `vu-xgkick` and
`vu-xtop` (src/sys/ps2/vu.lisp). Not yet: the VIF's stall on the
interrupt bit, FLUSH waits, STAT's busy bits (transfers end at once).

## Tests

`vu_vu`: decoding at every table position (and illegal ones), a program
(broadcast add, an accumulation loop with a branch and its delay slot,
the pair's read-before-write, the I bit, a store, DIV in the E bit's
delay slot), MAC and status flags; VIF UNPACK in seven formats and
modes, masks, MPG and MSCAL, the double buffer.
