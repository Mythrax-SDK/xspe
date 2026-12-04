# src/sys/ps1: the PlayStation (PS1)

The PS1 as a machine of the kit (`-DXSPE_MACHINE=ps1`): its CPU is the
R3000A of `src/isa/mips` (model `r3000a`, with the GTE), its GPU the ISA of
`src/isa/psxgpu`; this area is the hardware around them, and
`src/sys/ps1/bios` its BIOS, high-level emulated. Facts from [PSXSPX] (the
pinned psx-spx, docs/refs.md), chapter by chapter in each file; behaviour
compared with [XPS1EMU] (xps1emu, built on the host).

```sh
cmake -S . -B build-ps1 -DXSPE_MACHINE=ps1 && cmake --build build-ps1 --target kit
build-ps1/kit "/tank/ps1/Vib Ribbon (Europe) (En,Fr,De,Es,It)/Vib-Ribbon (Europe) (En,Fr,De,Es,It).cue"
```

([docs/run.md](../../../docs/run.md), "The PS1", has the options.)

Package `SYS.PS1` (uses `CL`, `CORE`, `LIB`, `ISA.MIPS`, `ISA.PSXGPU`);
the BIOS is `SYS.PS1.BIOS`, the binary's entry `SYS.PS1.MAIN`.

| File | Role |
|---|---|
| `machine.cmake` | the build: guests `mips` and `psxgpu`, mode `hle` only, the switches `interp` and `mips-bus` (docs/design.md, "Build switches"), the BIOS area (an HLE area), `main.lisp` |
| `package.lisp` | the package and its exports |
| `hosts.lisp` | the host interfaces it calls: pads, audio, the Vulkan device layer (declared again: the PS3's areas and the RSX presenter are not loaded) |
| `sched.lisp` | the clock (CPU cycles), device events, video timing (lines, hblank, vblank), the interrupt controller, the run loop and the HLE trap range |
| `disc.lisp` | disc images: CUE sheets and their BIN tracks, raw sectors, the ISO 9660 file system through `src/lib/iso.lisp` |
| `rcnt.lisp` | the three root counters (timers): a bank of src/dev/rcnt, with the PS1's clocks, gates and IRQs |
| `dma.lisp` | the DMA controller: seven channels, block and linked-list modes, OTC, DICR and IRQ3 |
| `cdrom.lisp` | the CD-ROM controller: commands, responses, queued interrupts, reads, CD-DA play, XA-ADPCM routing |
| `card.lisp` | memory cards: the SIO sequences (read, write, get ID), blank cards, their files (`--cards`) |
| `sio.lisp` | SIO0: the controller and memory card ports, a digital pad on port 1 |
| `spu.lisp` | the SPU: 24 ADPCM voices, ADSR, noise, pitch modulation, SPU RAM and transfers, IRQ9, the capture buffers, reverb, CD audio (CD-DA, XA-ADPCM) mixing, audio out at 48 kHz |
| `mdec.lisp` | the MDEC: run-length decoding, IDCT, YUV to RGB, monochrome; DMA0/DMA1 |
| `bus.lisp` | the memory map: RAM mirrors, scratchpad, I/O ports, the BIOS ROM, bus errors, cache isolation; the CPU's loads, stores and fetches (`mips-bus-*`) |
| `present.lisp` | showing the display area of VRAM through Vulkan at each vblank; frame hashes |
| `main.lisp` | the emulator binary's entry: options, boot, the run, the summary |
| `bios/` | the HLE BIOS (below) |

## The machine

* **Memory.** The core's flat guest memory holds the PS1's physical
  space: RAM at 0 (2 MiB, mirrored to 8 MiB), the scratchpad at 1F800000h,
  the ROM's range at 1FC00000h; staging buffers of the loaders live past
  them (60000000h, `src/lib/util.lisp`). KUSEG, KSEG0 and KSEG1 map to it
  by masking (KSEG2: the cache control register only). Every load, store
  and fetch of the CPU goes through `bus.lisp` (src/isa/mips/bus.lisp
  routes them there in this build); I/O accesses of 8, 16 and 32 bits go
  to the devices' ports. Bus errors (DBE) for unmapped addresses; stores
  are dropped while SR.Isc isolates the cache.
* **Time.** CPU cycles in `*now*`, each instruction `*cpi*` of them
  (default 2, `--cpi`): caches, wait states, the multiplier's and the GTE's
  latencies are not modelled. Devices keep event slots; the run loop runs
  them when due. Video: 3413/3406 GPU clocks a line (NTSC/PAL), 263/314
  lines, vblank (IRQ0) at line 240, as [XPS1EMU]; GPU clocks to CPU cycles
  by the exact ratio of 53.693175/53.203425 MHz to 33.8688 MHz. A run is a
  function of the image and the input only.
* **Interrupts.** I_STAT/I_MASK drive Cause.IP2; the CPU takes them in
  `r3000a-sys-step` (src/isa/mips/cop0r3k.lisp).
* **Timers.** Counted lazily (brought up to now when read, written or at
  their event); sources system clock, /8, hblank, dotclock; target and
  overflow IRQs, one-shot/repeat, pulse/toggle. Synchronisation modes:
  timer 2's stop modes, timer 1's reset at vblank; the others run free.
* **DMA.** A transfer moves its words at once and completes after one
  cycle a word (at least 64): CHCR.24 clears, DICR's flag and IRQ3.
  Channels: MDEC in and out (DMA1 waits for the decoder's output), GPU
  (block, linked list, VRAM reads), CD-ROM, SPU, OTC.
* **CD-ROM.** Command acknowledgement after 50401 cycles (Init 81102),
  second responses after the documented delays, reads at 75 or 150
  sectors a second, queued interrupts (INT1 replaced by a newer sector),
  BFRD into the data FIFO (800h or 924h bytes), GetlocL/GetlocP,
  GetTN/GetTD from the CUE, GetID with the region of the disc's license
  sector, Play (CD-DA) with report and auto-pause, XA filter and
  routing.
* **SIO0.** Port 1 is a digital pad (the platform's pad 0); port 2 has
  none. Memory cards with `--cards` (files in the platform's file system,
  written back a frame at a time), else none.
* **SPU.** Voices, envelopes, noise, pitch modulation, the CD input, the
  capture buffers (CD left/right, voices 1 and 3, with their IRQ: what
  Vib-Ribbon builds its levels from), reverb (at 22050 Hz, without the
  FIR resampling; silent without ATTR.7), the main volume. Output: 44.1
  kHz to 48 kHz, 256-frame blocks to the platform (`KIT_AUDIO_OUT` writes
  them raw).
* **MDEC.** Colour and monochrome macroblocks by psx-spx's algorithms
  (real IDCT with the scale table), compared with xps1emu's decoder.
* **GPU.** `src/isa/psxgpu`; GPUSTAT's odd-line and field bits come from the
  video timing. The picture: the display area converted to RGBA8 and
  shown by the vulkan resolute's device layer (a window, or offscreen: PPMs
  with `--dump-frames`; with `--width`/`--height` the display's size, they
  are its exact pixels).

## The HLE BIOS (`bios/`)

No BIOS image is needed. The kernel's RAM (0000h-FFFFh) is laid out as the
real one's ([PSXSPX] "BIOS Memory Map"): vectors at 80h/A0h/B0h/C0h jump
into a trap range of the ROM's addresses (BFC10000h-BFC1FFFFh) that the run
loop hands to the HLE; the A, B and C tables in RAM point there (games
patch them). Functions are Lisp (`calls.lisp`): the C library (strings,
memory, numbers, heap, printf to the console), files on the disc's ISO
9660 (cdrom: paths), PS-X EXE loading and Exec, events (EvCBs in RAM:
open, enable, test, wait, deliver), threads (TCBs), root counters, the
pads (InitPAD/StartPAD buffers at vblank), the GPU helpers, interrupt
chains (SysEnqIntRP), SetCustomExitFromException, memory cards
(_card_info and the sector functions on the cards of `--cards`; not the
"bu00:" file system), and the exception handler (interrupts, syscalls
1-3, breaks). `--bios FILE` runs a real BIOS image instead (untried: no
image at hand).

Guest functions the BIOS calls (event callbacks, interrupt handlers,
qsort's comparison) run on the machine as the real BIOS's do: the HLE sets
the CPU up to call one with its return address at BFC1FFF0h, and resumes
from a continuation frame when it returns (`kernel.lisp`); the host never
recurses into the machine.

The boot: the hardware as the BIOS leaves it, SYSTEM.CNF's BOOT, TCB, EVENT
and STACK, the executable loaded and started in kernel mode with
interrupts off. `--exe` side-loads a PS-X EXE instead.

## State

Vib-Ribbon (Europe) boots and plays: its loader reads its files through
the CD-ROM controller and Execs the title program, which shows the "Sony
Computer Entertainment Europe" screens, the NanaOn-Sha logo and the
title's animations with its XA-ADPCM music; its frames 100 to 700 equal
[XPS1EMU]'s byte for byte (frame 300 differs by a step of its fade), later
ones show the same scenes at other animation phases (the two time the CPU
differently). With a pad (tests/sys/ps1/game.pad) the title menu's GAME
loads the game program, whose menus lead to the first stage: Vibri runs
along the ribbon with its obstacles while the CD-DA track plays (the game
reads the music through the SPU's capture buffers to build the level;
[XPS1EMU] stops at that point, "LOADING").

Speed (interpreted, the host's one core): 40-110 M instructions a
second, 85-200 frames a second (PAL needs 50).

Missing or approximate: the CPU's timing (a fixed CPI), the GPU's drawing
time and texture cache, timers' synchronisation modes but two, the
CD-ROM's exact timings and the sound map, the XA decoder's interpolation
(samples repeated, not the 7-tap filter), the SPU's reverb resampling and
sweep phase, the "bu00:" memory card files of the HLE, lightguns, analog
pads, multitaps, SIO1, the expansion port.

## Tests (`tests/sys/ps1`, in a ps1 build)

| Test | What |
|---|---|
| `ps1_dev` | the devices on hand-made cases: the interrupt controller, a timer's target IRQ and prescaler, DMA6 (OTC) and DICR, the CD-ROM without a disc, the pad's SIO sequence, a memory card read and written, an SPU voice, the reverb |
| `ps1_mdecdiff`, `lower_ps1_mdecdiff` | random colour macroblocks decoded by [XPS1EMU]'s mdec.c (built on the host, `mdecdiff.c`) and here: every output word |
| `ps1_disc` (label `disc`) | `XSPE_TEST_PS1_CUE` (Vib-Ribbon) booted in the binary, headless, deterministic, 1000 frames: the hashes of every 100th frame and the run's counts against `tests/golden/ps1_disc.out`; skipped without the image |
| `ps1_game` (label `disc`) | the same for 3000 frames with `game.pad`: the menus, then the first stage playing |
