<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# src/sys/vita: the PlayStation Vita

`XSPE_MACHINE=vita`. Packages `SYS.VITA` (the machine, and its HLE in its
own area) and `SYS.VITA.MAIN` (the binary's entry). The Vita's CPU is a
Cortex-A9 running A32, T32 and T16: the guest `a32` (src/isa/a32),
interpreted (`XSPE_MACHINE_INTERP`, the default). A build with
`-DXSPE_MACHINE_INTERP=OFF` recompiles it to x86-64 instead (the pair
`a32x86`, docs/rec.md "AArch32"): not complete yet, "Open items" below.
The machine is a behaviour model of the
console: its memory map, its loader of SELF and SCE ELF modules, the start of
a process, the display; the system's software (the kernel, the libraries a
game imports by NID) is high-level emulated in `hle/`, a detachable area
(`XSPE_MACHINE_HLE_AREAS`, docs/design.md "HLE and LLE"). Its facts and
behaviour come from ScarletNX's Vita driver, read, not translated
(docs/refs.md, [SCARLETNX]).

The build needs a ScarletNX tree (`-DXSPE_SCARLETNX_DIR=...`): the NID table
of the system's functions, their names and arguments, is generated from its
`src/vita/hle/*.hook` (`cmake/vita.cmake`, `tools/vnidgen`; not committed).

| File | What |
|---|---|
| `machine.cmake`, `files.cmake`, `package.lisp` | the machine: its guest, its modes (hle, lle), its areas |
| `params.lisp` | the memory map in the flat 4 GiB (the eboot at #x81000000, the shipped modules from #x71000000, the thunks at #x80000000, the kernel's data, user memory, CDRAM) and the clock (444 MHz) |
| `nidtab.lisp`, `<build>/gen/vitanid.lisp`, `nidname.lisp` | the NID table: `defvnid` forms (NID, name, family, each argument's AAPCS32 place), read at transpile time; a NID's name at run time |
| `loader/self.lisp` | the SELF container (segment infos: offset, length, zlib, encryption) and the ELF32 headers |
| `loader/reloc.lisp` | the PT_SCE_RELA streams: the ten entry formats, ARM ELF's relocation codes |
| `loader/module.lisp` | a module placed (ET_SCE_EXEC at its addresses, ET_SCE_RELEXEC at an origin), relocated, its module info, its exports |
| `loader/link.lisp` | the imports bound: a loaded module's export first (LLE), else the HLE (`hle-resolve`), else an unknown thunk; import stubs filled with MOVW, MOVT, BX R12; variable imports relocated |
| `loader/boot.lisp` | a game: the update over the game (app0:), the title ID (param.sfo), the eboot and `sce_module/`'s libc, libfios2, libult and libsmart, linked, the summary |
| `cpu.lisp` | the run loop: the CPU's steps (`cpu-steps`: the interpreter, or a recompiled block, src/rec/a32x86.lisp), the thunks (the kit's own, the HLE's, unknown imports), guest calls, the start chain (each module_start on the main thread, then the program's), the HLE's hooks |
| `gpu.lisp` | the GPU in the machine (its state is src/isa/gxm's): its time (a scene done 50 us plus 2 us a draw after the previous), the values it writes when that time comes (a scene's notifications), its events derived and drawn (src/isel/gxmvk.lisp) |
| `display.lisp` | the frame buffer, vblanks on the guest's clock, a frame shown through the presenter: the GPU's image of it when the GPU drew it; `--frame-hashes` |
| `main.lisp` | the binary: a game's folder and its update, the run interface's hooks |
| `hle/hle.lisp` | `defvhle`: a system function by name, its arguments read where AAPCS32 puts them (from the NID table), its result written back; `defvhle-nid`, `defvhle-todo`; the VFP registers' hooks |
| `hle/mem.lisp` | the kernel's objects (UIDs, names), memory blocks in user memory and CDRAM |
| `nidmore.lisp` | the names of 717 system functions that ScarletNX's specs lack, from vita-headers' db/360 |
| `hle/thread.lisp` | the threads on a deterministic scheduler by priority (blocking calls made again when woken), TLS areas and TPIDRURO, semaphores, mutexes, lightweight mutexes and conditions, event flags, conditions, reader-writer locks, thread signals |
| `hle/guest.lisp`, `hle/resume.lisp` | guest code the HLE calls (callbacks, module starts) as a tail call, and the continuation when it returns |
| `hle/fiber.lisp` | SceFiber: fibers' contexts kept as a thread switch keeps them |
| `hle/kernel.lisp` | the process parameters, the standard streams, time (process and RTC), the modules (list, info), SceSysmodule, the system's exported variables |
| `hle/io.lisp` | files: app0: over the update and the game, ux0: and savedata0: below the platform's root, the TTY |
| `hle/clib.lisp` | SceLibKernel's sceClib*: memory and strings, mspaces (a heap kept in the caller's memory), formatted output with variadic arguments |
| `hle/sys.lisp` | the display (frame buffer, vblank waits), the pad, AppUtil and AppMgr, power, Fios2Kernel |
| `hle/gxm.lisp` | SceGxm, the GPU's driver: initialize and the display queue (its thread runs the callback at the vblank after the GPU has done the entry's scenes), memory, one context and its uniform rings, render targets, surfaces, scenes, the draw state, draws and precomputed draws, the shader patcher, the programs' queries, textures' control words, notifications |
| `hle/input.lisp` | SceTouch (the host's pointer), SceMotion (a console at rest), SceCtrl's other calls |
| `hle/audio.lisp` | SceAudio's ports paced by the guest's clock, mixed into the host's sink; SceAudioIn (silence) |
| `hle/ngs.lisp` | SceNgs: racks, voices, patches, PCM and HE-ADPCM players, the busses, the master's output |
| `hle/audiodec.lisp` | SceAudiodec (ATRAC9, AAC, MP3 through the media layer), SceCodecEngine's memory |
| `hle/movie.lisp` | SceMp4 and SceVideodec: each movie at its end when it starts (no MP4 demuxer yet) |
| `hle/apputil.lisp`, `hle/trophy.lisp` | save data, safe memory, add-on content, SceRegMgr; SceNpTrophy from the game's own trophy pack |
| `hle/dialog.lisp` | the common dialogs, answered as a player would; SceIme |
| `hle/net.lisp` | the network offline: flight mode, signed out of PSN; the console's own datagrams |
| `hle/misc.lisp` | libc's time and abort, I/O's other calls, no camera, LiveArea, Fios2's overlays |
| `hle/module.lisp` | the module manager: a game's own modules loaded, started, stopped and unloaded as guest code |
| `hle/last.lisp` | the dispatch (`define-vita-dispatch`) |

## Memory and time

The guest's space is the core's flat 4 GiB (`params.lisp`). The guest's time
is the instructions run at 444 MHz (`+insns-per-usec+`); an HLE call counts
as one. Vblanks are 60 a virtual second.

## The loader

`(vita-load-game app len patch len)` reads the game in place: the update's
`eboot.bin` and `sce_module/` when it has them, the game's otherwise. The
eboot is module 0; the shipped modules follow at their slots; every module's
imports are bound; then it says what it found:

```
vita: module 0 LBP2_Final at 81000000-81BDE0C7 start 81006E8D type FE00 exports 3 tls 80
vita: module 1 SceLibc at 71000000-7103E380 start 710005B1 type FE04 exports 1588 tls 0
vita: 4 modules, 1815 exports, 16231 relocations; imports: 103 from modules, ... HLE, ... unknown ...
```

**LLE or HLE.** The modules a game ships (`sce_module/*.suprx`: its C
library, Fios2, ULT) are the game's code and run as guest code, as the
console runs them; an import that one of them exports is bound to it before
the HLE is asked, so a shipped module always wins. The system's modules
(SceLibKernel, SceThreadmgr, SceDisplay, SceGxm...) are firmware, which no
game carries: they are the HLE's, by NID. In lle mode (`XSPE_MODE=lle`) the
HLE area is not built: every import of the system is unknown, and the game
runs raw until it needs one.

**The start.** The main thread runs each shipped module's module_start, then
the eboot's (its C runtime's start, which calls main), as guest code with the
start thunk as their return address (`cpu.lisp`).

## Tests

`tests/sys/vita` (in a vita build): `vita_load` runs the binary on a game
made from the directory's assembly (`mkfix.cmake`: llvm-mc, ld.lld and
`vitapack.c`, no game content): an update's SELF with a compressed segment
over the game's, a relocatable module as a plain ELF, imports bound to the
module, the HLE and an unknown NID, a variable import, SCE relocations in
both segments; its exit status is the sum of what it read through them.
The game run `gamerun_vita_game` (a build target, registered when
`XSPE_TEST_VITA_GAME` is given) runs that game and checks the loader's
counts and image hash.

## Where LittleBigPlanet gets to

With its update (1.22), headless on the GT 1030 (the presenter, the USSE
translation): the epilepsy warning, "Sony Computer Entertainment
presents", the autosave notice, then its intro movie at about 19700M
instructions (frame 330). The movie is at its end when it starts
(`hle/movie.lisp`): its player's demuxer thread ends, the video decoder is
stopped, and the game draws one textured quad a frame (a 4 x 4 texture),
a white screen, to 60000M at least. Its player's controller, video and
audio threads go on polling (sceKernelDelayThread): what they wait for is
not known yet.

## Open items

- The recompiler (`-DXSPE_MACHINE_INTERP=OFF`, the pair `a32x86`) is not
  complete, so the default build interprets. What is known:
  - The plans of the 56 instructions of `tests/isel/a32names.lisp` agree
    with the guest on all samples (`isel_a32`), and the prover proves
    their 82 coverings (`isel_prove_a32`). The plans of the other
    instructions are not checked yet. Three variants have guards that no
    sample satisfies (0/0): blx-r-t1 in an IT block but not its last
    instruction, and it-t1 in an IT block, where the Arm ARM makes them
    UNPREDICTABLE.
  - A recompiled run of a game (`gamerun_vita_game_gxm`, a build with
    `-DXSPE_MACHINE_INTERP=OFF`) now passes: 634 draws, 6 modules, 139
    frames shown in 9054 M instructions (LittleBigPlanet, PCSA00017 1.22,
    GT 1030). Before the fix of mov-r-a1's plans (ASR and ROR were
    covered as RRX) it made 0 draws and showed 1 frame. Not yet checked:
    that the recompiled run's state is the interpreter's at the same
    instruction (`--state-hash` of the two builds).
- An MP4 demuxer (ScarletNX's is FFmpeg's, `src/vita/hle/mp4.c`): with it,
  the movies play through the media layer's H.264 and AAC decoders, and
  `hle/movie.lisp` gives their streams and units instead of an empty movie.
