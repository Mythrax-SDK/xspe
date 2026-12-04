# The recompiler

`src/rec` (package `REC`) turns guest code into x86-64 machine code at run
time; its first guest is the PowerPC (the PS3's PPU). Nobody wrote a translation rule for it: the emitters are made at build
time from the isel plans ([isel.md](isel.md)), and an instruction without a
plan calls the interpreter. So coverage only changes speed, never results.

| File | What |
|---|---|
| `regmap.lisp` | the register map mechanism: `define-regmap` installs a guest's table, checks it at build time, makes the run-time tables |
| `ppcx86m.lisp` | the PowerPC guest's table (the first half of the pair's glue: before `emit.lisp`) |
| `hosts.lisp` | the code cache as host interfaces (`host-code-reset`, `host-code-commit`) |
| `emit.lisp` | placing guest registers in host registers; trampolines; interpreter calls |
| `gen.lisp` | `gen-emitter`: a run-time emitter from an isel plan |
| `block.lisp` | translating blocks, the block table |
| `a32x86m.lisp`, `a32x86.lisp` | the AArch32 guest's map and glue (below, "AArch32") |
| `ppcx86.lisp` | the PowerPC guest's glue (it makes `REC` use `ISA.PPC`): `define-ppu-emitters` and the decode dispatch, its state offsets, the `rec_step` entry, `host-code-run`, `rec-run`, `rec-run-one`, the scheduler's step |

Everything but `ppcx86m.lisp` and `ppcx86.lisp` (the pair PowerPC/x86-64,
loaded by `src/rec/files.cmake` for a build with that guest and host) is
guest-neutral. A guest
provides `rec-native`, `rec-ends-block-p`, `rec-hook-p`, `rec-fetch` (its
instruction word), `rec-gpr-off`, `rec-pc-off`, `rec-npc-off` (offsets in its
state struct) and `rec-step-address` (its one-instruction interpreter entry for an instruction word,
which returns true when the block must be left), and declares
`host-code-run` with its state type (the C takes a `void *`).

Another CPU host needs its own versions of the x86-specific parts
(`regmap.lisp`, `emit.lisp`, `gen.lisp`); [isa.md](isa.md), "As a host",
lists the interface they implement.

Translating guest code block by block into a code cache, with a fallback
to the interpreter, is the classic dynamic binary translator design
[QEMU05]; what differs here is that the emitters are derived from the isel
plans ([isel.md](isel.md), [refs.md](refs.md)).

## From plan to emitter

`(ppu-x86-tilings)` gives, for each PPU instruction it can cover, the
cheapest plan of x86-64 forms (priced by the build's cost model, verified
against the PPU semantics on random inputs) and its *guards*: the tests on
the instruction's fields under which the plan holds. The plans assume
`rc = oe = 0` and nonzero, distinct register fields; `guest-guards` changes each
assumption in turn and keeps the ones that change what the instruction
writes, giving `(= rc 0)`, `(/= ra 0)` and so on.

`define-ppu-emitters` (`gen.lisp`) turns each plan into a static-subset
function, lowered by ctil to C:

```lisp
(rec-native/add insn emit)   ; -> t, or nil when a guard fails
```

With `emit` it writes the plan's forms for the decoded instruction through
`x86-emit` / `x86-emit-mem` (the encoder generated from the SDM); without, it
counts the guest registers the instruction would use. A plan is a tree; the
generated code walks it in post order:

| Plan node | Code |
|---|---|
| guest register leaf | `(rec-gpr-in ra)`: its alias, or a scratch register loaded from the state |
| 64-bit constant leaf | `(rec-const-in v)`: `MOV r64, imm64` into a scratch register |
| immediate leaf | the value, as the form's immediate |
| form | `(rec-dest want rwin o1 o2)` picks the result register, then the form is emitted with each operand in its encoding role (reg, r/m, vvvv, imm) |
| memory form | the r/m is `[r9 + addr]`, the address register a child |
| flags pair `(:cc producer consumer)` | the producer (CMP, TEST, BT) on the first two children, then SETcc and MOVZX r32, r/m8, or CMOVcc into a copy of `dest` (`rec-dest-cmov`: the copy is a move, which keeps the flags) |
| carry pair `(:cf producer consumer)`, `(:cfout ...)`, `(:ofout ...)` | the producer (BT, CMP) on the first two children sets CF, then the consumer's destination is copied in (a move keeps the flags) and the consumer (ADC, SBB) runs; `:cfout` and `:ofout` are its carry out or overflow, SETB or SETO then MOVZX r32, r/m8 |
| implicit result `(:out form result)` | a one-operand MUL or IMUL r/m64: `rec-mul-high` puts one operand in RAX (either way round), pushes and pops the temporaries the instruction holds in RAX and RDX, and moves RDX (the high half) or RAX out; the plan counts the two registers it passes over |

A form's operands are computed in order and each holds its scratch register
until the form has read it; then it is free again (`rec-temp-free`), and
`rec-temp` takes the first free one. So an instruction takes at most the
most registers its plans hold at once (`plan-temps`, `writes-temps`: every
write's result is held until the commits), not one per node: a compare
into a CR field (four CMP + SETcc, the field put in CR) takes 5 of the 8,
where counting one per node made it 27, and it was never emitted.

The form's operand list (from the SDM) says which role each plan child has.
Two-address forms (`ADD dest, src` reads `dest`) get their first input copied
into the result register first; `rec-dest` never makes that copy clobber
another input. The root's register becomes the guest destination
(`rec-gpr-out`); a store has none.

`rec-native` dispatches on `ppu-decode`'s index, so it decodes exactly as the
interpreter does.

## Host registers

The PPU's map is the table in `ppcx86m.lisp` (`define-regmap`), so changing a
role is a one-line change; build-time checks keep the roles apart and keep `rsp` out.

| Register | Role |
|---|---|
| `r9` | guest memory: the unix resolute maps the 4 GiB effective address space flat, so its base is a one-level page table; a guest access at `a` is `[r9 + (wrap 32 a)]` |
| `r10` | the runtime context: the PPU state struct (`src/isa/ppc/state.lisp`) |
| `r11`–`r15` | the block's hot guest GPRs |
| `xmm0` | pinned scratch for forms that need a fixed vector operand |
| `xmm1`–`xmm15` | hot guest vector registers (VMX/FPR; no emitter uses them yet) |
| `rax rcx rdx rsi rdi r8 rbx rbp` | scratch, taken in this order, dead at the end of each guest instruction; `rax` and `rdi` are also the call sequence's |

**Assumption, to confirm:** the request named `%r10` both as the runtime
pointer and as the first of the hot aliases (`%r10, %r11, ..., %r15`). Here
`r10` is only the runtime pointer, and the aliases are `r11`–`r15`.

**Hot registers** are chosen per block: the translator's first pass counts
how often the block's native instructions use each guest GPR, and the most
used ones (two uses at least) get the aliases. A register used once gains
nothing from an alias (its load at block entry costs what the direct load
does), and a block is short, so counting is cheap and fits the block better
than a static choice (`r1`, `r2`, `r3` ...) would. Other guest registers live
in the state struct, addressed off `r10`.

## Blocks and trampolines

A block is the straight run of guest instructions from its address to the
first that may change the flow of control (one that writes `npc`), at most
64. An HLE thunk or `sc` only ever starts a block, so a run loop that
dispatches those itself (the scheduler's) sees each one first. A block is a
function `uint32_t block(ppu *cpu, uint8_t *mem)` returning the number of
guest instructions it ran:

```
exit:   [add rsp, 8]; pop ...; ret         <- early exits jump back here
entry:  push the SysV callee-saved registers the block uses; [sub rsp, 8]
        mov r10, rdi; mov r9, rsi
        mov alias, [r10 + gpr]             each hot guest GPR
        ... the guest instructions ...
        mov [r10 + gpr], alias             each alias written
        pc = npc = the next guest address; eax = instructions run
        [add rsp, 8]; pop ...; ret
```

The stack stays 16-byte aligned for calls. An instruction without native code
becomes an **interpreter call**: the aliases written so far are stored, `pc`
is set, `r9` and `r10` are pushed (SysV: they, `r11` and all of `xmm` are
caller-saved), and the instruction's own interpreter entry is called with
the state and the instruction word (`rec_step_<index>`, one per PPU
instruction, made by `define-ppu-steps`; `rec-step-address` picks it at
translation time). It does what `ppu-step` does with the decoding done
already, and returns true when the block must be left (an exception, or the
instruction went elsewhere than the next one): the block then returns with
that instruction counted. Otherwise the aliases are reloaded, since the
interpreter may have written any guest register. A direct call per
instruction is one the host predicts: going through `ppu-step`'s decoding
switch (an indirect jump) made GTA SA 1.5 times slower (118 against 178 M
instructions/s).

Struct offsets and the addresses of the step entries are host facts only the lowered C
knows: `(slot-offset ppu gpr)` and `(entry-address rec-step/add)`
(`src/core/native.lisp`) lower to `offsetof()` and to the entry's address; a
Lisp running the description, which runs no machine code, gets 0.

## The code cache

`hosts.lisp` declares it; the unix resolute implements it: a 256 MiB region
of address space mapped read-execute, whose pages are made read-write for a
copy and read-execute again after it (W^X, FreeBSD and Linux amd64); a page
takes memory once code is written to it. Blocks are keyed by guest address
in a hash table of 2^20 slots (open addressing: linear probing from a
multiplicative hash of the word address), which keeps every block of the
region, so a block is translated once until the region is full or the table
half full; then every block is dropped (`rec-reset`), counted in the run's
summary (`code cache full`). Guest code is assumed not to change once run
(there is no invalidation yet).

Why a hash table: a table indexed by address bits gives one slot to every
address at a stride (65536 slots of bits 2..17: 256 KiB), and a game's code
spans tens of MiB, so two blocks that run in turn evict each other and are
translated again each time; the copies then fill the region, which drops
every block. A game translates a few hundred thousand block addresses.

ECL and `ctil --eval` cannot run machine code, so the reference
implementation of `host-code-run` interprets the guest instructions the block
was made from, with the block's exit rules. That is what the code must do,
and it is the reference the C, whose blocks are real x86-64, is checked
against (golden output, and ECL under `XSPE_ECL_ORACLE`).

## Running

* `(rec-run cpu stop max)` is a drop-in for `(ppu-run cpu stop max)` with the
  same contract. It enters a block only when `stop` is not inside it and the
  block fits in what is left of `max`, and steps the interpreter otherwise.
* `(rec-run-one cpu stop max)` runs one block, or, when the block would pass
  `stop` or `max`, steps the interpreter through the block's instructions up
  to them (the block at each next address reaches at least as far as this
  one, so none of them would fit, and none is translated).
* The HLE scheduler's `sched-slice` runs ordinary instructions through
  `sched-step` (`src/sys/ps3/lv2/sched.lisp`: one `ppu-step`). When `src/sys/ps3/lv2` is in the
  build, `src/rec` redefines it to run a block within the slice's budget;
  `*rec-enabled*` 0 keeps the interpreter.

## Coverage

93 of the 376 PPU instructions have native variants (docs/isel.md has the
list). `(rec-native insn emit)` tries the instruction's variants in order;
the first whose guards hold emits. A variant's writes are computed first
(stores last), then committed in program order: GPRs to their aliases or the
state, slots with `rec-state-out`. A write whose plan is, under a static
test, the target's own value is not emitted (mtspr). A native write of
`npc` (a branch, which ends its block) makes the block's end set pc = npc.

Each block keeps a mask of its native instructions, so the run counts the
instructions blocks ran and how many ran natively (the kit's summary:
`run: instructions in blocks N, native M`).

## Tests

| Test | What |
|---|---|
| `rec_enc` | each emitter's bytes decoded with `x86-decode` and compared with its plan (the plan's forms in order, only moves between), with and without hot registers, aliased operands, the guards, the trampolines (golden output) |
| `rec_diff` | 50 programs (two written, 48 random: covered instructions with random fields, `rc`/`oe` set at times, other integer instructions, loads and stores around `r31`, forward branches, `sc`) run by `ppu-run` and by `rec-run` from the same state, compared in full (GPRs, FPRs, VRs, CR, XER, LR, CTR, pc, npc, the exception, the data), also with budgets and stops inside blocks; the C (real x86-64) against golden output (and ECL under the oracle) |
| `gamerun_rec_disc` (a game run, a build target) | GTA San Andreas booted in the compiled program and run with the scheduler, interpreted and recompiled: both stop at the first HLE function without a body after 1214665 instructions, and reach the same state after 200 M instructions past the stubs (11 threads) |
| `rec_bench` | times the interpreter and the recompiler (prints) |

## Speed

Compiled C (`-O2`, `-march=native`), FreeBSD amd64, an i5-9400 (the `skl`
cost model), the interpreter being the lowered `ppu-step`:

| Run | Before (45 instructions) | Now (93) |
|---|---|---|
| GTA SA, 300 flips, `--no-gpu --deterministic` | 7.0 s, 42.8 fps real | 5.5 s, 55 fps real |
| instructions run in blocks natively (GTA SA) | 40.9% | 62.7% |
| `rec_bench` alu (47 M covered instructions) | x4.28 | x4.15 |
| `rec_bench` sum (1.3 M, loads, a compare and a branch) | x1.68 | x1.51 |

## AArch32 (the PS Vita)

Status: not complete. The Vita's default build interprets; a build with
`-DXSPE_MACHINE_INTERP=OFF` has this recompiler. Its known gap (a
recompiled game run that is not the interpreter's) is in
`src/sys/vita/README.md`, "Open items".

The second guest: A32, T32 and T16 on one state (`src/isa/a32`), the pair
`src/isel/a32x86.lisp` (the front, as the PowerPC's) and
`src/rec/a32x86m.lisp`, `a32x86.lisp` (the map and the glue). The generic
parts gained what a second guest needs, each a constant of the build:

| Need | Where |
|---|---|
| a 32-bit GPR and pc in the state (loaded zero-extended) | `define-regmap`'s `(:gpr-bits 32)`, `(:pc-bits 32)`; `rec-load-gpr`, `rec-store-pc` |
| instructions of 2 or 4 bytes; blocks of one instruction set and IT state | `block.lisp`'s hooks: `rec-insn-bytes`, `rec-block-begin` (the block's key: the address, the T bit at 32, ITSTATE at 33), `rec-insn-done`, `rec-block-end-sync`, `rec-count-one`, `rec-emit-one` |
| Thumb blocks at halfwords | the block table's hash of the key from bit `(:slot-shift 1)` |
| a static value besides the fields (ITSTATE) | `*rec-statics*`, bound in each emitter |
| a field of a state word (the CPSR's N Z C V, T, IT) | the target `(:field slot pos width)`, committed by `rec-state-field-out` |
| a branch only under a static choice (`MOV PC, Rm` but not `MOV R1, Rm`) | the npc's unchanged branch is the place itself, so `plan-same` leaves the write out and the block goes on |

**Flags as registers.** Each of N, Z, C and V is a place of its own in the
plans (docs/norm.md, topic 2): an instruction's flags are four writes, each
covered on its own (N: SUB then BT and SETB; Z: SETE; C: CMP and SETBE; V
from the operands' signs [HD13]) and put in the CPSR word.

**Conditions and the IT block.** A plan is made for the condition AL (A32's
cond field 14; a Thumb instruction's ITSTATE with its condition AL). Before a
conditional instruction's plan the block tests its condition, itself a plan
(`a32-cond-plans`: `condition-holds` covered with BT, SETcc, CMP, AND), and
jumps over the plan when it fails. The translator follows ITSTATE through
the block (`it-advance`, IT's own write); the CPSR's IT bits are written
only before an interpreted instruction and at the block's end.

**The run loop.** `src/sys/vita/cpu.lisp` runs the instructions at the pc
through `cpu-steps`, which `a32x86.lisp` redefines: a block when it fits in
what is left of the run's budget, else one interpreted step. The HLE's
thunks are addresses the loop dispatches before it runs a block, so their
calls and the scheduler's thread switches (which copy the state struct)
see an exact state, and a run gives the same instruction count as the
interpreter.

## The VR4300 on IA-32 (the N64)

Status: not complete. The N64's default build interprets. An HLE build
for an IA-32 host has this recompiler:

```
cmake -B build-n64r -DXSPE_MACHINE=n64 -DXSPE_HOST=i386 -DXSPE_I386_MODEL=i486 \
      -DXSPE_MACHINE_INTERP=OFF -DCMAKE_BUILD_TYPE=Release
```

The third guest, and the first 32-bit host. There is no second back end:
`src/rec` emits for the x86 family. The register map's `(:host :i386)`
selects the 32-bit forms (`rec-form`: r/m64 gives r/m32, imm64 gives
imm32), cdecl calls and 7 registers.

| Part | Where |
|---|---|
| the pair: a register as two 32-bit halves, `(:reg g)` the low half and `(:reg (+ 32 g))` the high half | `src/isel/mipsi386.lisp`, "The VR4300: 64-bit registers in two halves" (`vr4300-split`) |
| the fact "high = sign of low", proved per plan; then the high half is `SAR 31` of the new low half, a `(:gpr-then n)` write after the other commits | `vr4300-sext-p`, `gen.lisp` |
| EBP the state; EBX ESI EDI three hot registers; EAX ECX EDX temporaries; no membase | `src/rec/mipsi386m.lisp` |
| blocks of straight code at KSEG0/KSEG1 RDRAM addresses; an instruction that writes the pc, Status or the TLB, or that can raise, is outside a block | `src/rec/mipsi386.lisp`, `vr4300-outside-p` |
| the run loop: a block when it fits in the budget (next event, Count = Compare, the limits), else one step | `cpu-steps`, `src/sys/n64/loop.lisp` |
| code written in RDRAM (CPU, PI, SP DMA) drops the blocks that can hold it, per 256-byte line | `src/sys/n64/rdram.lisp`, `rec-code-check` |

**The self-loop.** `J .` or `B .` with a NOP in its delay slot does
nothing until an interrupt. The run loop runs an even number of its
instructions at once: the budget, so Count, the events and the
instruction count are those of stepping. This is a named recognition of
an instruction pair (as [OPTN64] docs/cpu.md, "Function units": an idle
exit). It is not a peephole: the result is the same state as stepping.

**Deviations from the interpreter.** The RSP runs after a block, not
between its instructions. An MMIO load in a block sees the devices as
they were at the start of the block. Both are also true of [OPTN64].

**Coverage.** The isel covers and proves 18 of 27 integer instructions
(`isel_vr4300i386`): ADDU ADDIU SUBU AND OR XOR NOR ANDI ORI XORI LUI
SLL SRL SLT SLTU SLTIU DSLL32 DSRA32. Of these, the emitters take 11:
the plans of the others need more than 3 temporaries (the count is
conservative). Not covered: SRA SLTI DADDU DADDIU DSUBU DSLL DSRL DSRA
DSRL32. Trapping instructions (ADD, ADDI, SUB, DADD) do not split.

**Tests.** `rec_vr4300_i486`: 40 random programs of 48 instructions,
each run whole and then with small budgets, as i486 code
(`-m32 -march=i486`): 80 of 80 end in the interpreter's state. Paper
Mario, 300 frames, `--deterministic`: the same frame hashes and the same
instruction count as the interpreter build.

**Speed.** FreeBSD/32 build on the server's CPU, `--no-gpu
--deterministic --no-audio`, 600 frames. [OPTN64] is its FreeBSD/32
build (`~/.cache/optn64-b`), the same frames.

| Game | xspe rec, ms/frame | [OPTN64], ms/frame | guest instructions in blocks / native / stepped (M) | self-loop (M) |
|---|---|---|---|---|
| Paper Mario | 13.7 | 2.6 | 27.3 / 7.9 / 56.8 | 1042 |
| Mario Party | 3.7 | 2.3 | 30.4 / 10.3 / 25.5 | 1071 |
| Ocarina of Time | 45.6 | 4.35 | 58.4 / 30.0 / 88.3 | 980 |
| Smash Bros. | 60.7 | 6.3 | 59.4 / 27.9 / 76.9 | 804 |

xspe does not beat [OPTN64]. The reasons, from `pmcstat -P instructions`
(300 frames):

1. The RDP. xspe's HLE build runs the RSP's microcode (LLE, 212 M RSP
   instructions in Smash) and rasterizes each pixel (`rdp::shade-pixel`,
   `walk-edges`): 45 % (PM) to 61 % (Smash) of the host instructions.
   [OPTN64] runs the display lists in HLE (`core/hle/gfx.s`). This is
   not the CPU's recompiler.
2. The stepped instructions. A block ends before each branch, and the
   loop steps the branch and its delay slot in the interpreter: 2 to 3
   stepped for each block instruction. `vr4300-step` and the loop
   (`n64-run`) are 48 % (PM) of the host instructions.
3. Loads and stores call the interpreter (no host map yet).

**Comparison with [OPTN64].** The techniques of [OPTN64] docs/cpu.md,
and how xspe describes them:

| Technique | [OPTN64] | xspe |
|---|---|---|
| guest r29/r30 in ESP/EBP | fixed by hand | the regmap's aliases; the choice is free (EBX ESI EDI now) |
| lazy high words: a tag word, `cmove` at each 64-bit use | hand-written invariant; inexact for a 32-bit use of a 64-bit value | the fact "high = sign of low" proved per plan by SAT; exact always |
| per-instruction templates (copy-and-patch) | `tools/mips.spec`, 27 variants per template | plans searched from the semantics and the i486 cost model; one emitter per instruction |
| `alt` templates (`rs = rt`, `rt = 0`) | by hand | static fields in the plan search (`static-p`, `const-range`) |
| fused `lui` + `addiu` / `ori` | `try_fuse` | not yet; a block-level plan of two instructions is describable (the pair's semantics composed) |
| fused prologue / epilogue as PUSH / POP | `try_fuse` | not describable now: PUSH moves ESP, which is a guest register only in [OPTN64]'s map |
| absolute loads at constant KSEG0 addresses | identity map at host 80000000h | not describable: xspe does not own the host's address space (a fixed host address is a host fact, not a machine fact); the host map (G4) gives `[table[va >> 12] + va]` |
| function units, block chaining, `jr $ra` lookup inline | yes | not yet: blocks end at branches |
| idle `beq $0,$0,.` | ends the slice | the self-loop recognition, named |
| code tracking per 256-byte line | yes (`line_code`) | yes (`*code-lines*`) |
| overflow traps, address errors | not modelled | modelled: those instructions stay in the interpreter |
| x87 FPU | 53-bit control word | ctil's x87 lowering (one rounding); no FPU plans yet |

## Next

* branches ending blocks natively (b, bl, blr, bctr; bc needs flags as tile
  operands: CMP/TEST then CMOVcc/Jcc), and then block chaining without the
  run loop;
* instructions with several results (update forms, CR0 with `rc = 1`,
  XER.CA), compares into CR fields;
* rotates and masks, shifts, high multiplies, divisions (isel.md);
* writing back only the aliases an interpreted instruction reads;
* invalidation on guest code writes (`icbi`, stores into translated pages);
* the vector aliases (`xmm1`–`xmm15`) for FPR/VMX plans.
