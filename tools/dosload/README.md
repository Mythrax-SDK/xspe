# tools/dosload: XSPE.COM, the MS-DOS loader

XSPE.COM runs a 32-bit xspe program on MS-DOS. The program is an i386 ELF
that ctil lowered with the dos resolute (tools/ctil/resolute/dos). The
loader comes from [OPTN64] `dos/o64.asm`, translated to AT&T syntax
(docs/refs.md).

| File | What it is |
|------|------------|
| dosload.S | The loader. AT&T syntax, `.code16` and `.code32` parts. The header comment gives the system calls. |
| dosload.ld | The ld.lld script: a flat .COM at 0x100. |
| dosprog.cmake | `dos_program()`: compile and link a program for the loader. |
| dos86.py | Run a program in 86Box under FreeDOS, headless. |
| CMakeLists.txt | Builds XSPE.COM (needs clang and ld.lld). |

## What the machine needs

- An i486 or later, with an FPU (the loader stops on a 386 or a 486SX).
- MS-DOS or FreeDOS with an XMS driver (HimemX). No EMM386 or other V86
  monitor: the loader switches the CPU to protected mode itself.
- XMS memory: the loader locks the largest block. Each 4 KiB page that the
  program touches takes one frame. Clean file pages are dropped when the
  frames run out. Written pages stay. 16 MiB is enough for the tests.

## Build a program and run it

The build makes XSPE.COM (`ninja dosload`, in `<build>/tools/dosload`).
A ctil program for DOS:

```
ctil --emit prog.c -R dos --prefix kit core.lisp ... prog.lisp
```

Then compile and link it as `dos_program()` in dosprog.cmake does: clang
`-m32 -march=i486 -ffreestanding -fno-pic -O2`, with `-DCTIL_PREFIX=kit
-DCTIL_ENV_PREFIX="KIT_" -DCTIL_MEM_WINDOW=0x40000000u` and
`-I tools/ctil/resolute/{dos,unix,common}`, the files `prog.c`, `dos/dos.c`,
`dos/dosrt.c`, `dos/vdpci.c`. Link with `ld.lld -m elf_i386 -static -e
_start --image-base=0x400000` and `/usr/lib32/libm.a`,
`/usr/lib32/libcompiler_rt.a` (FreeBSD's 32-bit libraries).

On DOS: put XSPE.COM and PROG.ELF in one folder, then

```
XSPE PROG.ELF ARG1 ARG2
```

The command line is at most 126 bytes. `SET XSPECON=1` copies the console
to port 0xE9. `SET XSPEEXIT=1` writes the exit code to port 0xEA. Settings
are `KIT_<NAME>` variables (`SET KIT_FS_ROOT=C:\SAVE`): DOS keeps the
names in upper case. At the end the loader writes LOG.TXT (the console)
and the `xspe-dos:` report lines.

In 86Box (headless, a 486DX2-66 with 16 MiB):

```
tools/dosload/dos86.py --out work/run --loader <build>/tools/dosload/XSPE.COM \
    --prog PROG.ELF [--data FILE]... [--voodoo] [--machine 486|p5] -- ARG1 @1
```

`@1` is the first `--data` file as the guest sees it (`D:\F<hash>.<ext>`).
dos86.py needs: the 86Box binary with [OPTN64]'s `dos/86box.patch`
(`XSPE_86BOX`, default `~/86Box/build/src/86Box`), its ROM folder
(`XSPE_86BOX_ROMS`, default `~/86Box-roms`), the FreeDOS 1.4 Lite USB zip
(`FREEDOS_ZIP`, default `~/mb/FD14-LiteUSB.zip`). It makes the disks in
`XSPE_DOS_CACHE` (default `~/.cache/xspe-dos`, not tmpfs): `boot.img`
(FreeDOS, once) and `data.img` (FAT32, the `--data` files, under a lock).
The console is `<out>/con.txt`. The machine settings: `machine = alfredo`,
`cpu_family = i486dx2`, `cpu_speed = 66666666`, `cpu_multi = 2`,
`fpu_softfloat = 1`, `mem_size = 16384`, `gfxcard = cl_gd5430_pci`;
`--voodoo` adds `voodoo = 1` and `[3Dfx Voodoo Graphics] type = voodoo_2`.

## The tests

`dos_hello` (tests/dos/hello.lisp) and `lower_x87_dos` (tests/lower/x87.lisp)
run in 86Box and compare the port 0xE9 output with golden files. Configure
with `-DXSPE_86BOX=... -DXSPE_86BOX_ROMS=... -DXSPE_FREEDOS_ZIP=...` to
register them (tests/dos/tests.cmake). Each takes about 35 s.

## What the DOS host gives

The dos resolute implements all of `unix.h`. These parts work:

- The console (fd 1 and 2: the screen, LOG.TXT, port 0xE9).
- The arguments, the settings and the DOS environment.
- Guest memory: one window of `CTIL_MEM_WINDOW` bytes at 0x40000000,
  zero pages on the first touch. The wide space at 0x80000000 (at most
  1 GiB).
- Host files (`host-file-*`): open, size, read. A read of 64 KiB or more
  on page boundaries maps the file (X_MAPFILE) and does not copy it.
- The guest file system below `KIT_FS_ROOT` (default `KITFS`): open,
  read, write, seek, size, stat, mkdir. `/` becomes `\`. Names must be
  8.3 names.
- The clock: the TSC (a Pentium) or the PIT (an i486: 1193182 Hz).
- The exit status, the fatal-error path (exit 70), a trap.
- The code cache of the recompiler: `host-code-commit` and `host-code-run`
  at 0x30000000 (128 MiB, paged on use).
- PCI configuration (ports 0xCF8 and 0xCFC) and uncached physical
  mappings (X_MAPPHYS): the voodoo primitives of src/isa/voodoo/host.lisp.

The gaps (each is refused, and said once on the console when used):

- Host threads: none. A DOS build has the deterministic scheduler only
  (`XSPE_THREADS_HOST` off).
- The guest file system: no unlink, rmdir, rename, directory entries,
  ftruncate, times. Host directory entries: none.
- Save states, audio output, the media layer (no FFmpeg), pads and the pad
  script: none.
- The PS3's disc key and licences, RSX dumps: none.
- The date (`host-time-usec 1`): 0.
- Memory above the XMS block: none. A program that touches more pages
  than the block has frames, and cannot drop clean file pages, stops with
  the report's reason.
- The N64 build for DOS (XSPE_PLATFORM=dos) is not done yet.
