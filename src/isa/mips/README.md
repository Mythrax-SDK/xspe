# src/isa/mips: MIPS, the PS1's R3000A, the PS2's R5900, the N64's VR4300 and RSP

Package `ISA.MIPS`. One description of MIPS, instantiated per CPU **model**
on one abstract machine (the `mips` state struct). Each model is an ISA of
its own to the rest of the kit (`R3000A`, `R5900`): its own executor,
decoder, step, run loop, encoders and isel tiles, all made from the same
`defmips` forms. Both CPUs are guests (the PS1, the PS2's EE and IOP) and
both can be hosts: the PS2 can run the PS1's code, as its IOP does.
See [docs/isa.md](../../../docs/isa.md) for the general recipe.

* **Encodings:** generated from GNU binutils' opcode table [BINUTILS] by
  `tools/mipsgen` into `gen/opcodes.lisp` (committed): 526 encodings,
  152 of them the R3000A's (MIPS I), 439 the R5900's (MIPS III and the EE's
  MMI, VU0 macro mode, its FPU), 233 the VR4300's (MIPS III, target
  `vr4300:3`), each tagged with its models (`:in`). The
  same name can have different encodings in different models (`mult`, the
  `c.cond.s` compares). The PS1 GTE's 22 command encodings, which binutils
  lacks, are written by hand in `gte.lisp` from [PSXSPX].
* **Models** (`model.lisp`, `model/<name>.lisp`): every model file the
  build loads (`XSPE_MIPS_MODELS`, default `r3000a;r5900`) is a model of
  the build, because the PS2 needs both at once; each is a core
  `defmodel` of the family `mips` with its `defisa` (docs/norm.md, topic 9).
  A body runs with its model's ISA in scope, so core's model forms
  (`model-case`, `feature-case`, `model-value`, `model-has`) and the
  helpers that read the model through their `&environment` (`set-gpr32`,
  `xgpr` ...) expand for that model, and the generated C tests no model.
* **State** (`state.lisp`): the union of what the models architect: 64-bit
  GPRs (a 32-bit model keeps them zero-extended; a 64-bit one sign-extends
  32-bit results, so MIPS I code computes the same on both), the R5900's
  upper GPR halves, HI/LO and HI1/LO1, SA, pc/npc/nnpc for delay slots,
  the R3000A's load in flight, COP0, the R5900's FPU, COP2 data and control
  (GTE or VU0) and VU0's vector registers.

| File | What |
|---|---|
| `package.lisp` | `ISA.MIPS` and its exports |
| `model.lisp` | `mips-models`, `mips-model-isa`, `mips-model-prop`, `with-mips-model`, `env-xlen` over core's models |
| `state.lisp` | the `mips` struct and its `defregs mips` (GPRs XLEN bits wide in 64-bit slots, r0 hard-wired; HI/LO; the R5900's upper halves, HI1/LO1, SA, FPU and VU0 registers; COP0; COP2 data and control), read and written with core's `reg`/`set-reg` (docs/norm.md, topic 1); the model helpers over them `set-gpr32` (`set-reg-ext ... :sign`), `set-gprx`, `xgpr`, `sgpr`, `xwrap`, `reg32`; `defmem mips` (the models' byte order, `(mips-order)`, 32-bit addresses; a machine's `bus.lisp` declares it again with its bus; an LLE VR4300 reaches it through its data cache), `with-vaddr` (the VR4300 translates, the others check alignment) and `byte-lane` (lwl/lwr ... in the model's byte order) for core's `mem`/`set-mem`, `set-mem-lanes` and `lane-shift` (SB's and SH's data lines: "A machine's bus"), `vaddr` over `ea`, `mips-load`/`mips-store` for code outside an instruction; `defcontrol mips` (one delay slot, the load delay of a model with `:load-delay`) for core's `branch-to`, `nullify`, `link-address`, `set-reg-load`, with `branch-target` over `pc-rel`; the exception codes and `defexceptions mips` for core's `raise` (BadVAddr and Cause.CE recorded) |
| `model/r3000a.lisp` | the PS1's CPU: MIPS I, 32-bit, `:load-delay`, `:gte` |
| `model/r5900.lisp` | the PS2's EE core: MIPS III, 64-bit, `:mmi`, `:pipe1`, `:fpu-single`, `:vu0` |
| `model/vr4300.lisp` | the N64's CPU: MIPS III, 64-bit, big-endian, `:translate`, `:fpu64`, `:caches` (not a default model: its own tests) |
| `vrdefs.lisp` | the VR4300's Status/Cause bits, `vr4300-mode`, `with-cop`, the physical accesses (loaded before `mips1.lisp` when `vr4300` is a model) |
| `cache4k.lisp` | the VR4300's caches (LLE only): lines, fills, write-backs, `vr4300-cache-op`, CACHE [AETHER64] |
| `mips4k.lisp` | the VR4300's own integer instructions: MULT/DIV's 35-bit operands, DMULT/DDIV, LL/SC/LLD/SCD, the COP2 latch [AETHER64] |
| `mmu4k.lisp` | the VR4300's translation: segments, the 32-entry TLB, address and TLB exceptions, `vr4300-translate`, `vr4300-vtop`, the fetch [AETHER64] |
| `cop0r4k.lisp` | the VR4300's COP0: registers and moves, Random, TLB instructions, ERET, `vr4300-take-exception`, interrupts, `vr4300-count`, `vr4300-reset` [AETHER64] |
| `fpu4k.lisp` | the VR4300's FPU: MIPS III's S/D/W/L, FR=0/1, FCR31, the unimplemented-operation rules [AETHER64] |
| `defmips.lisp` | `defmipsenc` (the table), `defmips` (semantics, per model) |
| `gen/opcodes.lisp` | the encodings (generated, do not edit) |
| `mips1.lisp` | MIPS I semantics, for every model, quoting [MIPSIV] and [PSXSPX] |
| `cop0r3k.lisp` | the R3000A's coprocessor 0 (mfc0, mtc0, rfe, the absent coprocessors 1 and 3), `r3000a-take-exception`, `r3000a-interrupt`, `r3000a-sys-step`/`-run`, `r3000a-reset` (loaded when `r3000a` is a model) |
| `gte.lisp` | the R3000A's coprocessor 2, the PS1's GTE: registers, moves, the 22 commands and their encodings (loaded when `r3000a` is a model) |
| `mips3.lisp` | MIPS II/III/IV of the R5900 and the VR4300: 64-bit arithmetic and shifts (`op64`: reserved in the VR4300's 32-bit user mode), ld/sd/lwu/ldl/ldr/sdl/sdr, branch likely, traps, movn/movz/pref (R5900), sync, cache (R5900) [MIPSIV] |
| `ee.lisp` | the R5900's own: 3-operand mult/multu, div/divu, madd/maddu, pipeline 1 (mult1 ... mtlo1 on hi1/lo1), SA (mfsa, mtsa, mtsab, mtsah), lq/sq; `gprq`/`set-gprq` (128-bit GPRs) [EECORE] [EEUM] |
| `cop0.lisp` | the R5900's COP0: mfc0/mtc0, the debug and counter moves, eret, ei/di, bc0*, the TLB instructions; `r5900-take-exception`, `r5900-take-level2`, `r5900-interrupt-p`, `r5900-take-interrupt`, `r5900-reset-cop0` [EEUM] |
| `mmi.lisp` | the multimedia instructions (all of the table's) on 128-bit GPRs, HI and LO; lane order stated [EECORE] |
| `eefloat.lisp` | the EE's single precision (no Inf/NaN/denormals, truncation, +-MAX) as rules around the IEEE primitives (an EE value is exactly a double; the double operation toward zero, then truncated to the EE's format), for the FPU and the VUs |
| `fpu.lisp` | the R5900's FPU (COP1): moves, arithmetic, ACC, compares, conversions, bc1*, FCR31's flags |
| `vu0.lisp` | VU0 in macro mode (COP2): every macro instruction of the table, the flags, VU0 data memory, the EE's moves [VUUM] |
| `model/rsp.lisp` | the N64's RSP: 32-bit, big-endian, `:rsp-vu` (loaded when `rsp` is a model) |
| `rspenc.lisp` | the RSP's encodings, by hand from [AETHER64]'s decoder: the MIPS ones it shares with `mips1.lisp`, its own (`:own t`: no shared body applies), COP2's moves, 64 vector functions, LWC2/SWC2 |
| `rsp.lisp` | the RSP's scalar unit: ADD/ADDI/SUB without traps, 12-bit links, DMEM loads and stores, COP0 (`rsp-cop0-read`/`-write`), the fetch, reserved and step hooks, `rsp-set-pc`, `rsp-load-program` [AETHER64] |
| `rspvu.lisp` | the RSP's vector unit: element selectors, accumulators, VCO/VCC/VCE, every function, the reciprocal ROMs from their formula, the moves, every LWC2/SWC2 form [AETHER64] |
| `exec.lisp` | per model `M-execute`, `M-decode`, `M-step`, `M-run` (and `M-execute-w` for the load delay); `mips-fetch`, `mips-reset` |
| `enc.lisp` | per model `(M-enc/<name> field...)` (fields MSB first), `mips-emit32` |
| `asm.lisp` | `(mips-assemble model program origin)`, `mips-load-program` |
| `bus.lisp` | a machine's bus (`XSPE_MIPS_BUS`): `mips-bus-read8` ... `-write128` and `mips-bus-fetch32` (an instruction fetch, the 32-bit read by default), notinline, the flat memory until the machine defines them again (below) |

## A machine's bus

A machine with devices in the address space (the PS1, the PS2, the N64)
sets `XSPE_MIPS_BUS`; every load, store and fetch of the models then
calls its functions (bus.lisp): `(mips-bus-readN a)` gives the value in
the model's byte order, `(mips-bus-write32 a v)`, `-write64` and
`-write128` take the value. **A narrow store gives the data lines.** SB
and SH do not hand over the byte or halfword alone:
`(mips-bus-write8 a lines)` and `(mips-bus-write16 a lines)` receive the
32-bit word that the CPU drives on its data lines, the register shifted
to A's byte lanes in the model's byte order, as [MIPSIV]'s SB and SH form
their dataword ("dataword <- GPR[rt]63-8*bytesel..0 || 0^(8*bytesel)"):
`(wrap 32 (ash rt (lane-shift bytes a)))` (state.lisp `set-mem-lanes`).
The lanes of the access are A's low bits and the width; the other lanes
hold what the register's lower bits put there. Memory takes the access's
lanes, `(ldb (byte 8 (lane-shift 1 a)) lines)`; a device that latches
every data line takes the whole word (the N64's RCP: an SB to SP memory,
PIF RAM, the cartridge or a register writes the whole word,
src/sys/n64/bus.lisp). The PS1 and the PS2 take the access's lanes, as
they did when the value alone came. `mips-store` (code outside an
instruction) gives the lines too. Not described: SWL and SWR to a device
read the word and write it back (a read-modify-write of the aligned
word, mips1.lisp), where the VR4300 drives the lanes with a byte mask.

## The R3000A (the PS1's CPU)

What is described, from [MIPSIV], [R3000] and [PSXSPX] (docs/refs.md):

* **MIPS I, complete** (`mips1.lisp`): every MIPS I instruction the PS1
  has. One body per instruction for both models; written for the R3000A
  only: `mult`/`multu` (the R5900's encodings have an `rd`) and `lwr` (a
  64-bit CPU keeps the register's high half on a partial `lwr`), which the
  R5900's description adds itself. Undefined results are the R3000A's
  ([PSXSPX]: division by zero, -2^31/-1). Address errors set BadVaddr.
* **The load delay slot, exactly** (`exec.lisp`): the load in flight lands
  after the next instruction unless that one writes the same register
  (known statically: `r3000a-execute-w`'s leaves return the register each
  instruction's semantics write), a second load replaces the first,
  `lwl`/`lwr` merge with the value in flight (`gpr-inflight`), and an
  exception lets it land. mfc0/mfc2/cfc2 are delayed the same way. `bd` is
  set for the slot of any branch, `bt` when it was taken (Cause.BD/BT).
* **Coprocessor 0** (`cop0r3k.lisp`): SR, Cause, EPC, BadVaddr, PRId, TAR
  and the debug registers (stored), mtc0's writable bits, rfe, the
  coprocessor unusable cases, the exception entry and interrupts (with the
  GTE-command quirk). A machine steps with `r3000a-sys-step` and drives
  Cause.IP (bit 10: the interrupt controller); HLE uses `r3000a-step` and
  `mips-exc` itself.
* **The GTE** (`gte.lisp`): the 64 registers with their read/write
  quirks, mfc2/cfc2/mtc2/ctc2/lwc2/swc2, bc2f/bc2t, SR.CU2, and RTPS RTPT
  NCLIP OP DPCS INTPL MVMVA NCDS CDP NCDT NCCS CC NCS NCT SQR DCPL DPCT
  AVSZ3 AVSZ4 GPF GPL NCCT with sf/lm/mx/v/cv, the 44-bit MAC checks,
  saturation, FLAG, and the UNR division. The command encodings are
  hand-written `defmipsenc` lines (`:in (:r3000a)`) beside them; the generic
  `c2` decodes only command numbers the GTE lacks. The commands are
  functions, not covered by isel.

Tests (`tests/isa/mips`): `mips_enc1` (the new words against llvm-mc,
decoded back), `mips_sem1` (sample values, both models), `mips_delay` and
`lower_mips_delay` (the load delay), `mips_cop0`, `mips_gte` (values from
[PSXSPX]'s formulas and tables), `mips_gtediff` and `mips_cpudiff` (with
their `lower_` twins: random GTE commands and random programs against
xps1emu's gte.c and cpu.c built on the host from `XSPE_XPS1EMU_DIR`; the
differences found are psxe's, listed in `cpudiff.c`), `mips_disc` (a PS1
disc's boot executable decoded and run, `XSPE_TEST_PS1_DISC`).

Not described yet: the debug breakpoints (BPC/BDA/DCIC are stored, never
raised), bus errors (the machine's memory map raises them), cache
isolation (SR.Isc, the machine's stores), timing (the GTE's and the
multiplier's cycles, the GTE's store delay, SR.CU2's 2-cycle delay), and
unused instruction fields: the decoder takes binutils' encodings, which
require them zero, while the R3000A ignores them ([PSXSPX] "Illegal
Opcodes"; compiled code has them zero, the Vib-Ribbon executable has none
set).

## The R5900 (the PS2's EE core)

* **Coverage**: every encoding of its table (binutils' `INSN_5900` set plus
  MIPS III) has semantics (MIPS I from `mips1.lisp`, shared with the
  R3000A; its own `lwr`, which keeps the high half on a partial load)
  except what the EE does not implement
  although binutils lists it for the R5900: the double and long FPU
  formats (`ceil/floor/round/trunc.l.*`, `cvt.d.l`, `cvt.l.*`,
  `cvt.s.l`), `floor/round.w.s`, `wait`, `cfc0`/`ctc0`, `jalx`, and the
  generic `c0`/`c1`/`c2` (PCSX2's tables [PCSX2] decode none of them: a
  reserved instruction).
* **Encodings checked** against LLVM's assembler (MIPS III) and against
  PCSX2's decode tables (every R5900 instruction with semantics,
  `tests/isa/mips/pcsx2.lisp`), so not only against binutils.
* **One correction to binutils**: the R5900's `sqrt.s` reads ft (bits
  20..16), "SQRT.S fd, ft"; binutils 2.44 gives the R5900 MIPS II's form.
  `fpu.lisp` replaces the R5900's entry with a `defmipsenc` citing the
  manual and PCSX2's interpreter and disassembler. binutils' name for the
  R5900's `cvt.w.s` is `trunc.w.s` (kept, assembled as `cvt.w.s`).
* **Field names** are mipsgen's: in `vdiv`/`vrsqrt`/`vsqrt` the field
  called `fsf` (bits 24..23) is the manual's ftf (ft's lane) and `bc` (bits
  22..21) the manual's fsf (fs's lane).
* **The adder** of the FPU and of the VUs aligns the smaller operand
  and keeps one guard bit (`ee-align`, `ee-sum`, `ee-diff` in
  eefloat.lisp): the FPU's from a console's lines [PS2AUTOTESTS] and
  PCSX2, the VUs' from PCSX2 alone (its Tri-Ace results for ADDi and its
  unused single-guard-bit routine) *(unverified on a console)*; that a
  VU's SUB and the sum of its MADD, MSUB and OPMSUB use the same adder
  is an inference. The VUs' square root of -0 is +0 (PCSX2). Their DIV,
  SQRT and RSQRT truncate and their multiply-add adds ACC to a clamped
  product: the FPU's rules there (nearest; the kept product) are a
  console's FPU lines, and no source says them of a VU.
* **Approximate or left out** (each documented in its file): `rsqrt.s`'s
  last place (fs / sqrt(ft) truncated once: 2 of the 39 lines of a
  console's ee_fpu/sqrt [PS2AUTOTESTS] are one unit away) and the FPU
  multiplier's (3 of the 36 `mul.s` lines of its ee_fpu/muldiv: 1 *
  #x3FFFFFFF is #x3FFFFFFE on a console, #x3FFFFFFF * 1 is #x3FFFFFFF);
  PMADDW's HI correction that PCSX2 applies; VU0 micro programs
  (`vcallms`/`vcallmsr` record TPC and VPU-STAT, a machine runs them);
  Count/Compare, Random, the interrupt lines, CPCOND0, address
  translation through the TLB, Coprocessor Unusable (not checked, as in
  PCSX2's interpreter): the machine's.
* **Open points**: the VU micro mode's RSQRT with ft a zero takes
  `ee-frsqrt`'s result (+-MAX by ft's sign, D), where VU0's macro mode
  takes PCSX2's _vuRSQRT (the signs' xor; 0 / 0 a zero with D and I):
  one of them is to follow the other. Whether a console's `rsqrt.s`
  updates O and U: it updates D and I; PCSX2's RSQRT_S [PCSX2] sets no
  O or U, and the suite's ee_fpu/sqrt [PS2AUTOTESTS] prints no flags.
  The description updates them, but in an hle build (`build-case` in `fpu.lisp`), which
  leaves them as they were: the PS2's builds, hle only for now, set
  none. A console's FCR31 after an `rsqrt.s` that overflows and one
  that underflows would settle it.
* **As a host**: `src/isel/mips.lisp` makes tiles from any model's
  semantics; `src/isel/mipsmips.lisp` pairs R5900 -> R5900 and R3000A ->
  R5900 (docs/isel.md), test `isel_mips`.

## The VR4300 (the N64's CPU)

Model `vr4300` (`model/vr4300.lisp`: MIPS III, `:xlen 64`, `:endian
:big`), translated from [AETHER64] (src/cpu/r4300.c, interp.c, cop0.c,
cop1.c, mmu.c, cache.c, cpu_internal.h, include/aether64/r4300.h; not its
JIT or disassembler) with [VR4300UM] and [MIPSIV]. It is not a default
model: a build of it (the N64's) names it alone or with `rsp`
(`XSPE_MIPS_MODELS=vr4300;rsp`), and its tests build a description of
`vr4300` alone (`xspe_mips_files`, files.cmake).

* **Byte order.** Each model file gives `:endian` (the R3000A and R5900
  `:little`, the VR4300 `:big`); `(mips-order)` is the order of the model
  in scope, else the build's models' (a mixed build must name the model).
  `defmem mips` and the flat bus's defaults follow it; `byte-lane` gives
  lwl/lwr/swl/swr/ldl/ldr/sdl/sdr the byte's lane in either order. The
  R3000A's and R5900's results are unchanged.
* **Shared bodies.** mips1.lisp and mips3.lisp serve the VR4300 too:
  `vaddr` is 64 bits wide with `:translate`; `with-vaddr` translates
  every load and store (`vr4300-translate`), so the machine's bus sees
  **physical** addresses; sra/srav shift all 64 bits of rt
  (`sra-source`); `op64` reserves the 64-bit operations in 32-bit user
  and supervisor mode. multu/divu are shared with the R3000A; mult/div
  (35-bit operands), dmult/ddiv, ll/sc/lld/scd and the COP2 latch are
  mips4k.lisp's.
* **COP0** (`cop0r4k.lisp`): 32-bit registers in `mips-cop0`, 64-bit ones
  in `mips-cop0w`; Count is `mips-cycles` / 2, Random follows
  `mips-retired` (the step counts); masks as [AETHER64]'s cop0_write.
  COP0 and COP2 are decoded by the rs field and (with CO) the function
  field alone: the VR4300's own `defmipsenc` lines replace binutils'
  for its moves, BC0, the TLB instructions, ERET and WAIT, with the bits
  it does not decode written `.`; COP2's other rs values (DCFC2, DCTC2
  ...) are `c2rsv`, reserved with Cause.CE 2 ([N64SYSTEMTEST]).
* **The TLB** (`mmu4k.lisp`): 32 entries of 4 doublewords in `mips-tlbw`
  (EntryHi less the mask, EntryLo0, EntryLo1, PageMask with G in bit 0);
  refill (vector 0), invalid and modified exceptions, BadVAddr, Context,
  XContext and EntryHi latched.
* **The FPU** (`fpu4k.lisp`): `mips-fpd`, FR=0/1, FCR31 in `mips-fcr31`,
  core's IEEE primitives with the VR4300's rules (legacy NaNs, denormal
  and quiet-NaN operands unimplemented, tiny results unimplemented or
  flushed with FS, integer conversion limits, CTC1's immediate trap).
* **The step.** `vr4300-step`/`vr4300-run` fetch through the TLB (the
  hook `VR4300-FETCH`); an exception stays in `mips-exc` until the
  machine calls `vr4300-take-exception`.
* **Branches** (the features `:rel-npc`, `:slot-bd`, `:pc64`). A branch's
  target and a link are formed from the next instruction's address
  (core's `:rel-base :npc`): for a branch in another branch's delay slot,
  that is the first branch's target ([AETHER64] interp.c branch_target).
  Every branch and jump makes the next instruction a delay slot
  (Cause.BD), taken or not; a likely branch not taken makes none. The pc
  is 64 bits: the 32-bit slots pc, npc and nnpc with the words pcx,
  npcx and nnpcx, the upper word XORed with the slot's sign extension (0
  for a sign-extended 32-bit address; state.lisp `vr-pc64`). Branches,
  jumps, links, ERET, EPC and the fetch use all 64 bits, so code runs
  from xkphys, xkseg and xkuseg, and a fall-through crosses 7FFF_FFFCh
  and FFFF_FFFCh as the hardware's does (an LLE build; an HLE build's pc
  is 32 bits, a refused gap below).

What a machine calls (src/sys/n64/README.md): `(vr4300-reset cpu)`,
`(vr4300-step cpu)`, `(vr4300-run cpu stop max)`,
`(vr4300-take-exception cpu)`, `(vr4300-interrupt-p cpu)` then
`(vr4300-take-interrupt cpu)`, `(vr4300-set-ip cpu line on)` (ON 1 or
0: Cause.IP<line>, the MI's line 2), `(vr4300-count cpu cycles)`
(PClocks; IP7 when Count passes Compare), `(vr4300-vtop cpu va)`. The
pc is the 32-bit virtual address (`mips-reset` takes #xA4000040); it is
sign-extended to 64 bits where the CPU needs it (EPC, translation).

**HLE and LLE.** Each place where they differ is a `(build-case (:hle
...) (t ...))` with a `;; LLE:` comment; each file lists its own in its
header. LLE only: the caches and CACHE (cache4k.lisp), 64-bit addressing
and the modes' segment checks (mmu4k.lisp), SR.RE (reverse endian), the
XTLB refill vector, COP0 unusable and the 64-bit operations reserved in
user mode (vrdefs.lisp, mips3.lisp), unimplemented COP0 registers
reading the last value written, CTC1's FPE taking the next instruction's
Cause.CE.

**Gaps: refused or counted** (vrdefs.lisp). Each gap has a name
(`+vr-gap-...+`), a count in `mips-gaps`, and a message the first time.
A refused gap leaves `+exc-unsupported+` in `mips-exc` with the gap in
`mips-why`; `vr4300-take-exception` leaves it there, and the machine
stops.

| Gap | | What |
| --- | --- | --- |
| `+vr-gap-pc64+` | refused | in an HLE build, a jump, a branch, an ERET or the fall-through from 7FFF_FFFCh to an address that is not a sign-extended 32-bit one (an HLE build's pc is 32 bits; an LLE build's is 64) |
| `+vr-gap-hle-mode+` | refused | in an HLE build, an access (a fetch, a load, a store) outside 32-bit kernel mode, or with KX at a 64-bit address outside xkphys (without KX an address that is not sign-extended is an address error, in both builds) |
| `+vr-gap-div-sign+` | counted | DIV when bits 63 and 31 of the divisor differ (unexplained on hardware): [AETHER64]'s values |
| `+vr-gap-watch+` | counted | a WatchLo write with R or W set: no watch exception is raised |
| `+vr-gap-ksu3+` | counted | Status.KSU 3 (undefined): user mode, as [AETHER64] |

**Not described.** Cycle counts (per instruction, cache misses, the
FPU's operand-dependent latencies); NMI and soft reset.

## The RSP (the N64's signal processor)

Model `rsp` (`XSPE_MIPS_MODELS` must name it: `r3000a;r5900;rsp`),
translated from [AETHER64]'s src/rsp (rsp_core.c, rsp_vu.c) with
[N64BREW] "Reality Signal Processor".

* **Encodings** (`rspenc.lisp`): `defmipsenc ... :in (:rsp)`, bits the RSP
  does not decode written `.` (SPECIAL by its function field alone, LUI's
  rs, MFC0's low 11 bits ...). `defmipsenc`'s new `:own t` marks an
  encoding whose shared `defmips` (without `:only`) must not instantiate
  for that model; the RSP's own body comes from `rsp.lisp`/`rspvu.lisp`.
* **Scalar unit** (`rsp.lisp`): MIPS I without multiply/divide, unaligned
  loads, COP1/COP3 or traps. `mips1.lisp`'s bodies serve where identical.
  The pc is 12 bits (`mips-pc` 0..FFCh); every target and link is cut to
  `& FFCh`. IMEM is guest memory at `+rsp-imem+` (0400_1000h), DMEM at
  `+rsp-dmem+` (0400_0000h) + (address & FFFh), any alignment, wrapping,
  big-endian, reached directly with `mem-read`/`mem-write` of bytes. A word
  that no instruction encodes does nothing. COP0 calls the notinline
  `(rsp-cop0-read n)` / `(rsp-cop0-write n v)` (n = rd & 15); the
  definitions here are a 16-register store, which a machine replaces.
* **Stop requests, not exceptions**: BREAK leaves `+exc-break+` in
  `mips-exc`, a machine that halts the RSP from an MTC0 to SP_STATUS leaves
  `+rsp-halt+` (255); either way the instruction completes (the pc is past
  it) and `rsp-run` returns. The machine clears `mips-exc` before it runs
  the RSP again.
* **Vector unit** (`rspvu.lisp`): the 32 registers (`mips-rspvr`, u128,
  lane 0 most significant), the 48-bit accumulators (`mips-rspacc`), VCO,
  VCC, VCE, DivIn/DivOut/DPH; all 64 function codes (the reserved ones
  write vs + vt to the accumulator's low slice and zero to vd); the
  reciprocal and inverse square root ROMs built at load time from their
  formula (checked against the hardware's in [RSPRUIN]); MFC2/MTC2/CFC2/
  CTC2; every LWC2/SWC2 form with [AETHER64]'s wrap and misalignment rules.
* **Exec hooks** added for it (`exec.lisp`): `M-FETCH` (the instruction
  word, replacing `mips-fetch` and its alignment check) and `M-RESERVED`
  (the body of an undecoded word, replacing `(raise :illegal)`).
* **Interface for a machine** (src/sys/n64): `rsp-step`, `rsp-run`,
  `rsp-set-pc`, `rsp-cop0-read`, `rsp-cop0-write`, `+rsp-halt+`,
  `+rsp-dmem+`, `+rsp-imem+`, `rsp-load-program` (a test's program into
  IMEM), the `mips-rsp*` accessors.
* **HLE/LLE**: nothing here is LLE only; HLE of microcode is a machine's
  choice (it does not run the RSP).

Tests: `mips_rsp` (encodings against llvm-mc and [AETHER64]'s test
macros, decoding with undecoded bits set, the scalar unit's differences,
DMEM wrap, COP0, BREAK, the ROMs against [RSPRUIN], hand-computed values
for each vector family, vector loads and stores), `mips_rspprog` and
`lower_mips_rspprog` (programs run to BREAK: [AETHER64]'s loop, branch and
wrap tests with its expected values, and a vector program), and
`mips_rspdiff`/`lower_mips_rspdiff` (2000 random vector instructions on
random states against [AETHER64]'s rsp_vu.c built on the host from
`XSPE_AETHER64_DIR`; absent without it). The generic `mips_enc`, which
lists every model, includes the RSP when it is built; `sem`, `sem1`,
`enc1` and `prog` skip it (MIPS semantics it does not have).

Not described: timing (the vector unit's pipeline, the dual issue, the
stalls on DMA and on the DP), SP_STATUS's single-step bit, and the
machine's COP0 registers (src/sys/n64).

## What a PS2 machine needs from here

`src/sys/ps2` (not written) would: map memory (kseg0/kseg1, the scratchpad,
VU0's data memory at #x11004000 and the registers) and the TLB's
translations; call `r5900-take-exception` when `r5900-run` stops on
`mips-exc` (with BadVAddr/EntryHi for address and TLB errors) and
`r5900-take-interrupt` when `r5900-interrupt-p` (Cause.IP2/IP3/IP7 from
the INTC, the DMAC and Count/Compare, which it advances per cycle); set
`mips-cpcond0` from the DMAC; run VU0 micro programs (VPU-STAT, TPC) and
VU1; and run the IOP as an R3000A beside the EE.

## Adding instructions

1. Check that the encoding is in `gen/opcodes.lisp` for the model (`:in`).
   An instruction no machine-readable source has (the GTE's commands) gets
   a hand-written `defmipsenc` beside its semantics, citing its source.
   A later `defmipsenc` of a name takes its models out of the earlier
   entries of that name (fpu.lisp's R5900 sqrt.s, cop0r4k.lisp's rfe).
2. Write `(defmips name (:asm "mnemonic" operand...) (:doc "...") body)`,
   quoting the manual. Use the model helpers of `state.lisp` for anything
   whose meaning depends on the register width or the load delay, and
   `(:only :r5900)` or `model-case` where a model differs. Load the file
   in `files.cmake` before `exec.lisp`.
3. Add sample values to `tests/isa/mips/sem.lisp` (in every model that has
   the instruction) and an independent assembler's word to `enc.lisp`.

## Regenerating

```sh
CPM_SOURCE_CACHE=$HOME/.cache/cpm cmake -S . -B build -DXSPE_REGEN=ON
cmake --build build --target mips-regen && git diff src/isa/mips/gen
```

A new model's target is added to `XSPE_MIPSGEN_ARGS`
(`tools/mipsgen/CMakeLists.txt`) as `name:ISA-level[:binutils CPU flag]`.
The test `mips_regen` (REGEN mode only) requires the committed file to
match a fresh run.
