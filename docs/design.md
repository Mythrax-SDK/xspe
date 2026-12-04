# Design

xspe is a kit for emulators. Its first machine was the PlayStation 3 (the
kit was called lisp-ps3 then); the PS1 and the PS2 have followed. An
emulator is not written in C. It is written as a **machine behaviour
description** in Common Lisp: for the PS3, the Cell PPU and SPUs, the MFC,
the RSX, LV2, the HLE firmware libraries and their hooks, the instruction
match logic, and all observable behaviour. **ctil**, a transpiler written in
C99 that runs only at build time, lowers that description statically to
efficient C99. The emulator binary contains no Lisp runtime.

```
src/**/*.lisp --ctil (C99, build time)--> build/gen/*.c --cc--> emulator
                      |                       ^
                      +-- resolutes ----------+   tools/ctil/resolute/{unix,vulkan,sdl3}
```

For a CPU guest, that static analysis goes further than lowering: from the
guest's and the host's descriptions, ctil and `src/isel` **generate a
recompiler** from the guest ISA to the host ISA, with translation rules
synthesised and proved at build time and an RVSDG per guest region at run
time. The build never looks at a game; the generated recompiler analyses
executables when they load. See [meta.md](meta.md).

## Decisions

| Topic | Decision |
|---|---|
| Dialect | A strict subset of ANSI Common Lisp. Every file also loads in a real CL (ECL), the reference implementation, which the tests consult only on request (`XSPE_ECL_ORACLE`, [tests.md](tests.md)). |
| Compile time | ctil has its own evaluator. Macros, `eval-when` and helper functions run at transpile time with full Lisp. |
| Run time | Static Lisp only: fixed-width integers, floats, structs, typed arrays. No conses, no GC, no tagged values. |
| Emission | C99. |
| AOT | One generic emulator. At first launch its recompiler translates guest code into an on-disk cache of host code. |
| Host helpers | x86-64 and SPIR-V are modelled extensively in Lisp, with encodings and semantics in the same vocabulary as the guest ISAs. ctil uses them to find the most efficient guest-to-host translation by itself, without hand-written selectors, and proves each translation by SAT. See [isel.md](isel.md) and [meta.md](meta.md). On the PS3, PPU (PowerPC) code goes to x86-64; SPU code goes to SPIR-V. |
| x86-64 source | Scraped from the Intel SDM (Vol. 2) and transliterated to Lisp at build time. The generated Lisp is committed. |
| Costs | One cost model per host ISA, chosen at build time (`XSPE_COST_CPU`, `XSPE_COST_GPU`; `auto`: the building CPU's and GPU's, else the generic models, the median of what ucas measured), generated from ucas and committed. See [cost.md](cost.md). |
| GPU | RSX through Vulkan. SPU programs also become SPIR-V compute work. |
| Firmware | Entirely HLE. No PUP is needed. |
| Platform | The Lisp calls only abstract host interfaces (`defhost`). A resolute (a C99 directory in `tools/ctil/resolute/`) implements them. Supported: `unix` (FreeBSD and Linux, amd64), `vulkan`, `sdl3`. Every C name the generated code shares with them starts with a configurable prefix (`ctil --prefix`, `XSPE_PREFIX`, default `kit`). |
| Build-specific | A build is made for the system that builds it: Vulkan limits from that GPU (`XSPE_VK_LIMITS=device`, or the spec's minimums with `spec`), `-march=native -mtune=native` for every C target (`XSPE_NATIVE_CFLAGS`), cost models chosen at build time. Each is a constant of the generated code, so builds made elsewhere (CI) are of limited use. See below. |
| Dependencies | Pinned in `cpmfile.json`, fetched through `cmake/cpmutil` only when generators run (`-DXSPE_REGEN=ON`). The one run-time dependency is the kit's media layer: FFmpeg's decoders for the large codecs (MP3, ATRAC3, ATRAC3plus, JPEG, and the PS Vita's ATRAC9, AAC and H.264; LGPL-2.1+), built from the pinned source at configure time behind the `defhost`s of `src/lib/media.lisp` (`-DXSPE_WITH_FFMPEG=OFF` leaves them out). A format a few hundred lines of Lisp decode, such as PNG over `src/lib/inflate.lisp`, stays in Lisp. |
| Tables of another project | The Switch's tables (the SVCs from ScarletNX's `hos.svc`, later its IPC interfaces and hooks) are generated at build time from the ScarletNX tree that `XSPE_SCARLETNX_DIR` names (`cmake/horizon.cmake`), and so is the Vita's NID table (the names and signatures of the system's functions, from its Vita driver's `.hook` specs: `cmake/vita.cmake`, `tools/vnidgen`): not pinned to a ScarletNX commit, as the two repositories change at different times, and the output (`<build>/gen/`) not committed. |
| Licence | GPL-3.0-or-later. RPCS3 (GPL-2.0-only) is a behaviour and facts reference only. No code is translated from it. |
| HLE and LLE | A machine's high-level emulation is a layer that can be detached. A build is in **hle** mode (firmware and system software high-level emulated; the transpiler may skip guarantees that skew timing or cost speed while what the guest sees stays correct, e.g. float flags no game reads, cycle-accurate compounds on a constrained host) or in **lle** mode (the machine modelled in full, running its own software "raw", as system emulation does). The PS1, PS2 and PS3 are hle only for now; the PS4, the Switch and the Vita have both modes (in lle the Vita loads its game and runs it with every system import unresolved); no machine may make its loader, CPU, memory map or GPU depend on its HLE layer. See "Build switches". |
| Guest addresses on a 32-bit host | The user's decision (2026-12, through the lead agent, for the i386 host): a 64-bit guest with no translation of its own maps to the flat 4 GiB as **{4:28}**, `host = (guest >> 60) << 28 \| (guest & #x0FFFFFFF)`: 16 regions of 256 MiB; bits 59:28 are dropped and alias, checked only in a build with the switch `mem-alias-check` (a Debug build), at no cost in a release build. A machine may give its own map instead (core's `defmem-host-map`). The map is a build-time choice (`XSPE_HOST_MAP`: `flat`, `r4o28`, `xor:<hex>`), and it is semantics (core's `host-ea`, in every `mem`, `set-mem` and `cas-mem`), so tiles emit it and proofs cover it. The user's further hint: prefer an XOR transform (`guest XOR k`, one instruction, its own inverse, no table) where a machine's regions allow it, and let the cost model choose when more than one map is correct. A `flat` build (every host but i386, the default) expands exactly as before. See "Guest addresses on a 32-bit host" below. |
| Game content | Never in the tree. No code, data or assets of a game or a console's firmware are committed: executables, shader or microcode programs, textures, audio, disc sectors, BIOS images, nor listings or dumps of them, in sources, tests or golden files. A test that needs a game reads it from a user-supplied path at test time and is skipped when it is absent; what may be committed is what we computed about it: frame or state hashes, counts, pad scripts. See [tests.md](tests.md), "Game content". |

## Guests, hosts and machines

The PS3 is one guest system among many to come: general virt-ppc64, the
Nintendo Wii and GameCube, later VAX, sh4 and others. The kit is organised
by what things are, not by the PS3:

* **ISAs, not guests or hosts.** Every instruction set has one description,
  derived from its specification, in `src/isa/<isa>`: the PowerPC (`ppc`),
  the SPU, the RSX (a GPU's command set is an ISA too), x86-64, SPIR-V and
  Vulkan. Guest and host are **roles a build gives an ISA**, not properties
  of it: the same description is decoded, interpreted or recompiled as a
  guest, and gives isel tiles, an emitter and costs as a host. x86 may well
  become a guest (on an ARM host). That is why x86, SPIR-V and Vulkan are
  modelled rigorously from their specifications even where a build uses
  only part of them. How to add one, in either role, is
  [isa.md](isa.md); `src/isa/rv64` is its worked example.
* **CPU models.** What an ISA's specification leaves to the implementation
  is a CPU model chosen at build time, as a cost model is: the PowerPC's
  `XSPE_PPC_MODEL` (`cell` for the PS3; `src/isa/ppc/model/cell.lisp`),
  AArch32's `XSPE_A32_MODEL` (`a57` for the Switch, `a9` for the PS Vita;
  `src/isa/a32/model/`), the host's `XSPE_COST_CPU`. A family with several
  models in one build (MIPS's `XSPE_MIPS_MODELS`, the 680x0's
  `XSPE_M68K_MODELS`: the 68000 to the 68060, the CPU32, the SCC68070)
  makes each model its own ISA on one state.
* **Machines.** `src/sys/<machine>` is a machine: the guest ISAs it needs,
  its firmware (HLE) and its loader. `src/lib` has the formats any machine
  may use (ELF, ISO 9660, AES, inflate, SHA-1); `src/dev` the devices
  machines share, each described once and instantiated by each machine
  (`src/dev/rcnt`, the root counters of the PS1 and of the PS2's IOP). The PS3 is the first; the
  PS1 (`-DXSPE_MACHINE=ps1`, src/sys/ps1/README.md) the second: its
  `machine.cmake` routes the R3000A's memory accesses through its memory
  map (the `mips-bus` switch) and runs its guests interpreted (`interp`),
  see "Build switches" below.
* **Pairs.** A guest/host pair that the translators cover has its own
  front-end, named for the pair (`src/isel/ppcx86.lisp`,
  `src/isel/spuspv.lisp`, `src/rec/ppcx86.lisp`); the matcher and the
  recompiler's core name no ISA.
* **A build** selects the machine (`XSPE_MACHINE`, default `ps3`), the CPU
  host (`XSPE_HOST`, default `x86`) and the GPU host (`XSPE_GPU`, default
  `vk`); `src/files.cmake` assembles the file list from them.
* **Zero cost.** No abstraction may cost speed. ctil joins the guest and
  host descriptions into one program, and every abstraction is resolved at
  build time, by specialisation, constant folding and macro expansion:
  there is no run-time dispatch on the guest, the machine or the CPU model,
  and no generic indirection left in the emitted C.
* **The building system.** What the building machine fixes is fixed by the
  build: the Vulkan limits, features and extensions of its GPU (or the
  spec's minimums, `-DXSPE_VK_LIMITS=spec`; `vk-limit`, `vk-feature`,
  `vk-extension` in `src/isa/vk/limits.lisp`, and `<build>/gen/vklimits.h`
  for C), its CPU's instruction set (`-march=native -mtune=native`,
  `XSPE_NATIVE_CFLAGS`, for ctil, the resolutes and every C compiled from
  generated code; `XSPE_CC` is the compiler as scripts get it), and the cost
  models (`XSPE_COST_CPU`, `XSPE_COST_GPU`). None of them is queried at run
  time. A build therefore runs best, or only, on the system that made it;
  CI builds are of limited use.
* **Neutral names.** Packages are `CORE`, `LIB`, `ISA.PPC`, `ISA.SPU`, ...,
  `SYS.PS3.LV2`, `SYS.PS3.LOADER`, `PRESENT`, `ISEL`, `REC`; ctil and its
  resolutes are machine-neutral, with a configurable C prefix.

## Build switches

What a build turns on or off is decided at build time, by one mechanism
(`cmake/switch.cmake`), and is a constant of the generated code: there is no
run-time dispatch on it.

* **A switch** is declared once, in `cmake/switch.cmake`, with
  `xspe_switch(<name> VAR <variable> DOC <text> [DEFAULT ..] [HLE ..] [LLE ..])`.
  Its value is, first match wins: the user's `-D<variable>=ON|OFF`; the
  machine's `set(<variable> ON|OFF)` in its `machine.cmake`; the mode's preset;
  its default (off).
* **The mode** is `XSPE_MODE`, `hle` or `lle` (the Decisions table): a preset
  of switch defaults. A machine lists the modes it supports in
  `XSPE_MACHINE_MODES`, its default first (`hle` when it lists none); asking
  for another fails at configure time. The areas in `XSPE_MACHINE_HLE_AREAS`
  (the PS1's `sys/ps1/bios`, the PS3's `sys/ps3/lv2`) are in the build only
  with the `hle` switch on.
* **For CMake**, each switch's variable is `ON` or `OFF` after the machine's
  `machine.cmake`; areas test it (`src/isa/mips/files.cmake` loads `bus.lisp`
  under `XSPE_MIPS_BUS`).
* **For the Lisp**, the build is a model (docs/norm.md, topic 9): configure
  writes `<build>/gen/build.lisp`, loaded right after core,

  ```lisp
  (defmodel build :family build :role :build :machine :ps1 :mode :hle
    :features (:hle :interp :mips-bus))
  ```

  whose features are the switches that are on, read at transpile time with
  `(build-case (:hle ...) (t ...))`, `(build-has :interp)` and
  `(build-value :mode default)` (`src/core/model.lisp`), with no ISA in scope.
  A test that loads core and one area has no build model: every switch is
  off.

| Switch | Variable | Set by | What it does |
|---|---|---|---|
| `hle` | `XSPE_HLE` | the mode (hle on, lle off) | the machine's HLE areas (`XSPE_MACHINE_HLE_AREAS`) are in the build |
| `interp` | `XSPE_MACHINE_INTERP` | the machine (PS1, PS2, PS4, Switch, Vita); the user's `-DXSPE_MACHINE_INTERP=OFF` builds the Vita's recompiler, not complete yet (`src/sys/vita/README.md`) | the guests run in their interpreters only: no isel pair or recompiler onto the CPU host is needed, and none is loaded |
| `mips-bus` | `XSPE_MIPS_BUS` | the machine (PS1, PS2) | the MIPS models' loads, stores and fetches go through the machine's memory map (`src/isa/mips/bus.lisp`) |
| `threads-host` | `XSPE_THREADS_HOST` | the machine (PS3, Switch) | the kit carries both schedulers of the thread machinery (`src/sched`): a run puts the guest threads on host threads in parallel, one machine lock for the HLE, or with `--deterministic` runs them in turn on one host thread, the deterministic scheduler; off, the kit has the deterministic scheduler alone. The old `XSPE_THREADS=host` or `sched` (a tree's cache, or given) is read as `ON` or `OFF`, with a note once (`cmake/threads.cmake`) |
| `a64-cas` | `XSPE_A64_CAS` | `threads-host` | A64's store-exclusives (STXR, STXP and their ordered forms) are host compare-and-swaps on the wide space (`src/isa/a64/ldst.lisp`, core's `cas-mem`), in the stripe of their line (`line-locked`), so that guest threads on host threads keep their atomics |
| `ppc-cas` | `XSPE_PPC_CAS` | `threads-host` | the PowerPC's `stwcx.` and `stdcx.` are host compare-and-swaps (`src/isa/ppc/ldst.lisp`) |
| `mem-alias-check` | `XSPE_MEM_ALIAS_CHECK` | a Debug build (`CMAKE_BUILD_TYPE=Debug`) | a guest address whose bits 59:28 the {4:28} host map drops calls `host-mem-alias`, which stops the program (`src/core/mem.lisp`, `host-ea`); off, no check is emitted |
| `spu-cas` | `XSPE_SPU_CAS` | `threads-host` | the SPU's getllar, putllc and putlluc take the stripe of their 128-byte line (core's `line-locked`), as the A64's and the PowerPC's store-exclusives do under their switches; a plain store of another thread can still fall between a putllc's compare and its copy |

Configure prints the outcome (`-- Build switches: machine ps1, mode hle, on:
:hle :interp :mips-bus`), and `build.lisp`'s header says where each value
came from. A new switch is one `xspe_switch` line and a row here.

## Guest addresses on a 32-bit host

A 64-bit host reserves the guest's flat 4 GiB (or a wide space) in its own
address space. A 32-bit host (`XSPE_HOST=i386`) cannot: its whole address
space is 4 GiB, and its program, libraries and stack are in it. So the
flat memory's offset of a guest address is a build-time choice, the build
model's `:host-map` (`XSPE_HOST_MAP`, `cmake/switch.cmake`), and core's
`host-ea` (`src/core/mem.lisp`) computes it inside `mem`, `set-mem` and
`cas-mem`:

| Map | Offset | Cost (i386) | Aliasing |
|---|---|---|---|
| `flat` (default but on i386) | `guest mod 2^32` | none | a 64-bit guest's bits 63:32 (as before) |
| `r4o28` (default on i386) | `(guest >> 60) << 28 \| (guest & #x0FFFFFFF)` | shift, mask, or: about 4 | bits 59:28; `mem-alias-check` stops on it |
| `xor:<k>` | `(guest XOR k) mod 2^32` | one XOR, folded into the address when k is a displacement | none in 32 bits: a bijection |
| a machine's (`defmem-host-map`) | the machine's macro | the machine's | the machine's |

{4:28} is the generic map, for a 64-bit guest whose machine gives none.
XOR relocates but never compresses: it is a bijection, so which addresses
alias after bits are dropped does not depend on k. It moves a guest's
regions away from the host's own (its program, libraries, stack) at the
price of one instruction. A machine with 32-bit effective addresses (the
PS3's PPU) aliases all of its addresses under {4:28} (all are region 0) and
needs its own map: the options are in `docs/handoffs/i386.md` (local) and
the i386 round's report. Tests: `x86_hostmap_{flat,r4o28,xor,alias,hook}`.

## Layout

```
src/core          the shared vocabulary: types, bits, floats, vectors, memory, ISAs, gfx, costs, host
src/lib           file formats any machine may use: ELF, ISO 9660, AES, inflate, SHA-1, guest structs
src/isa/ppc       PowerPC (64-bit + VMX) and its CPU models (model/cell.lisp)
src/isa/spu       the SPU and MFC
src/isa/rsx       the RSX (GPU): methods on the abstract graphics state, the FIFO
src/isa/x86       x86-64: encodings and semantics (gen/ from the SDM), cost models
src/isa/spirv     SPIR-V: encodings and semantics (gen/ from the grammar), cost models
src/isa/rv64      RISC-V RV64: the skeleton of a new ISA in both roles (gen/ from riscv-opcodes; isa.md)
src/isa/cbc       the C bitcode: what tools/xcc lowers C to (a guest so far)
src/isa/mips      MIPS: the PS1's R3000A and the PS2's R5900 as models of one description (gen/ from binutils)
src/isa/m68k      the Motorola 680x0: the 68000 to the 68060, the CPU32 and the SCC68070 as models of one
                  description (gen/ from binutils, tools/m68kgen); a guest ISA, no machine yet
src/isa/m6502     the MOS 6502 family (6502, 6510, 2A03, 65C02s ...) as models of one description, every bus
                  cycle explicit, in both roles (isel pair name m65)
src/isa/sh        Hitachi SuperH: the SH-1, SH-2 (the Saturn's), SH-3 and SH-4 (the Dreamcast's) as models of
                  one description (gen/ from binutils, tools/shgen); the CPU only, no machine yet
src/isa/psxgpu    the PS1's GPU: GP0/GP1 commands on the abstract graphics state and VRAM, its reference rasterizer
src/isa/gs        the PS2's GS: its registers as an ISA, local memory layouts, GIF packets, a reference rasterizer
src/isa/rdp       the N64's RDP: its commands as an ISA, TMEM, the rasteriser and pixel pipeline drawing into RDRAM
src/isa/gcn       AMD GCN (gfx7, the PS4's GPU): formats and opcodes (gen/ from AMD's guide, tools/gcngen)
src/isa/usse      the PS Vita's GPU shaders (the SGX543's USSE): the operand model, the encodings and
                  semantics, the interpreter, GXP programs (gxp.lisp)
src/isa/vu        the PS2's vector units in micro mode (upper and lower ISAs) and the VIF
src/isa/rdna      AMD RDNA (gfx10), the PS5 GPU's shaders: a wave's state and the encoding families (a stub)
src/isa/vk        Vulkan as an ISA: commands, structs, the abstract graphics
                  state the RSX is matched against (gen/ from vk.xml)
src/sys/ps3       the PlayStation 3: machine.cmake (its ISAs and areas), its glue,
                  main.lisp (the binary's entry, docs/run.md)
src/sched         the thread machinery the OS HLE areas (LV2, Horizon's kernel) share: the thread table, the clock, waits,
                  the run loop, deterministic or on host threads (each run picks: --deterministic)
src/sys/ps3/lv2   its HLE firmware: LV2 syscalls, the scheduler's policy, the sce libraries, by NID
src/sys/ps3/loader  its loader: SELF/NPDRM, keys, PARAM.SFO, the disc, boot
src/sys/ps1       the PlayStation: memory map, clock and interrupts, timers, DMA, CD-ROM, SIO
                  (pads, memory cards), SPU, MDEC, its picture through Vulkan; main.lisp
src/sys/ps1/bios  its BIOS, high-level emulated: the A/B/C tables, kernel, events, threads, boot
src/sys/ps2       the PlayStation 2: the EE's bus and devices (DMAC, INTC, timers, GIF, VIF), the EE
                  kernel and the IOP's modules as HLE, the loader, main.lisp (docs/run.md, "The PS2")
src/sys/horizon   Horizon, the Switch's OS: its loader; kernel/, its kernel's threads and sync (HLE)
src/sys/orbis     the Orbis OS family (PS4, PS5): SELF/ELF and PRX loading, NIDs, the kernel HLE they share
src/sys/ps4       the PlayStation 4: params.lisp (its constants for sys/orbis), its libraries, main.lisp
src/sys/vita      the PlayStation Vita: the memory map, the SELF and SCE ELF loader (relocations, imports
                  bound to the shipped modules, the HLE or unknown thunks), the run loop and its
                  thunks, the module_start chain, the display; main.lisp
src/sys/vita/hle  its HLE by NID: threads and their objects, memory blocks, time, files, the display,
                  the pad, the application's utilities
src/sys/ps5       the PlayStation 5, a stub: x86-64 as a guest, what differs from the PS4 on the
                  shared Orbis loader and kernel; main.lisp
src/dev/rcnt      root counters described once, a bank the PS1 and the PS2's IOP each make (their
                  XSPE_MACHINE_BASE); the clocks, events and lines stay the machine's
src/present       the presenter: the abstract graphics state as Vulkan commands, shown
src/isel          instruction selection: the generic matcher, pair front-ends
src/rec           the recompiler (x86-64 host): the core, pair glue
src/run           around a machine in the emulator binary: the command line, settings,
                  pacing to real time; the machine's entry is src/sys/<machine>/main.lisp
tools/ctil        the transpiler (C99): src/, lisp/prelude.lisp, resolute/
tools/xcc          the C compiler to the C bitcode (C99), built with -DXSPE_BUILD_XCC=ON
tools/*gen        the generators of committed Lisp (sdmgen, spvgen, vkgen, rvgen, costgen)
tests             ctest, mirroring src/ (tests/isa/ppc, tests/sys/ps3/lv2, tests/sys/ps1, ...)
cmake             cpmutil, the dependency glue, the build's Vulkan limits (vklimits, vkdevice),
                  the build's switches (switch.cmake), kit.cmake (the emulator binary)
docs              this documentation
```

File names are kept to 8 characters where possible.
