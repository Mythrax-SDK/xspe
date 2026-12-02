# src/sys/ps3/loader - from a disc image to a PPU ready to run

Package `SYS.PS3.LOADER` (uses `CORE`, `LIB`, `ISA.PPC`, `SYS.PS3.LV2`).
The formats any machine may use are `src/lib`'s (AES, inflate, ELF64
headers and segments, ISO 9660, host files, the log and staging); this
area has what is the PS3's. Everything here
is runtime code (the static subset of `docs/lisp.md`): it runs inside the
emulator, over guest memory. Only the key tables, S-boxes and test builders
are compile time. RPCS3 is a reference for formats, offsets, magic numbers
and key values only; no code is translated from it.

| File | Contents |
|---|---|
| `hosts.lisp` | the `defhost`s of the user's keys: the disc key, NPDRM licenses; in-memory references (host files, the command line and text output are `src/lib/hosts.lisp`'s) |
| `util.lisp` | the `LDR-E-` status codes (`src/lib`'s `FMT-E-` codes) |
| `keys.lisp` | the APP and NPDRM SELF key tables, the klicensee and `.rap` constants (data from RPCS3's key_vault) |
| `self.lisp` | SCE/SELF: headers, NPDRM layer, metadata (AES-256-CBC, AES-128-CTR), sections, zlib, the plain ELF |
| `elf.lisp` | ELF64 PPU executables (headers and PT_LOAD by `src/lib/elf.lisp`): PT_TLS, `sys_process_param`, the libstub import table bound to HLE thunks |
| `psf.lisp` | PARAM.SFO |
| `disc.lisp` | the PS3 disc over `src/lib/iso.lisp`: the region table, disc sector decryption (`iso-read` defined again), `iso-open`, `/dev_bdvd` |
| `boot.lisp` | `ldr-boot`: the main thread's stack, argv, TLS and registers; `ldr-run` |

## Boot

```lisp
(ldr-boot cpu path-ea path-len)   ; a host path in guest memory -> 0 or LDR-E-...
(ldr-boot-arg cpu 0)              ; the path from the command line (host-arg)
(ldr-run cpu max)                 ; -> instructions run; *run-stop* says why it stopped
```

`ldr-boot` resets the HLE (`hle-reset`, `hle-install-thunks`), reads the
executable (an `.iso`: PARAM.SFO is shown and `PS3_GAME/USRDIR/EBOOT.BIN`
booted; else a SELF or a plain ELF), decrypts a SELF to its ELF, loads it,
binds its imports, and sets the main thread up as LV2 does without
liblv2.sprx: a primary stack of the size `sys_process_param` asks for (HLE
stack arena), argv/envp at its top and r1 0x70 below them,
`sys_initialize_tls` run on the PT_TLS segment (r13), r3..r12 = argc, argv,
envp, envc, thread id, TLS address / file size / memory size, entry OPD,
malloc page size, pc and r2 from the entry OPD, LR the thunk of
`sys_process_exit`. `ppu-run` can start from there. `ldr-run` steps like
`ppu-run` but dispatches HLE traps and `sc` itself to stop at the first HLE
function without a body (`run-hle-todo`), unknown import
(`run-hle-unknown`), unimplemented syscall, exception or the process exit.

Guest memory used: the executable's own segments; the HLE's stack arena
(0xD0000000) for the primary stack; the staging area 0x60000000..0x7FFFFFFF
(512 MiB) for files being read, decrypted and unpacked, which the PS3
process never sees mapped.

## Host interfaces

| defhost | |
|---|---|
| `host-file-open (path len) -> s32` | open a host file (path: LEN guest bytes) read-only -> handle |
| `host-file-size (h) -> s64`, `host-file-close (h)` | |
| `host-file-read (h off ea n) -> s64` | read N bytes at offset OFF into guest memory at EA |
| `host-write-bytes (ea len)` | guest bytes as text on the console |
| `host-arg (i ea max) -> s32` | command-line argument I (0: the first after the program) |
| `host-disc-key (ea) -> s32` | the 16-byte disc key of an encrypted image (a Redump `.dkey`), or -1 |
| `host-npdrm-license (cid ea) -> s32` | the license of content id CID: 1 the 16 bytes of its `.rap`, 2 a klicensee, -1 none |

The references keep files in memory (`ref-host-file-put`); the unix
resolute (`tools/ctil/resolute/unix/unix.c`) reads real files with `pread`,
the disc key from `KIT_DISC_KEY` (32 hex digits), licenses from
`$KIT_RAP_DIR/<content id>.rap` or `KIT_KLICENSEE`.

## Encryption

* SELF: the metadata info is AES-256-CBC with the ERK/RIV of the program
  type (APP 4, NPDRM 8) and key revision; NPDRM adds an AES-128-CBC layer
  keyed by the klicensee (free content: `NP_KLIC_FREE`; network/local
  licenses: the user's `.rap` turned into the klicensee, or a klicensee the
  host derived, e.g. from `act.dat` and the console's IDPS), itself
  decrypted with `NP_KLIC_KEY`. Metadata headers, keys and every section
  are AES-128-CTR. Debug SELFs (revision bit 0x8000) are plain.
* Discs: the region table in sectors 0-1 alternates plain and encrypted
  regions; encrypted sectors are AES-128-CBC with the disc key and the
  sector number as IV. A decrypted image keeps the table: as RPCS3 does,
  the loader looks at the leading bytes of `LIC.DAT` and `EBOOT.BIN` to
  tell. An encrypted image needs `host-disc-key`; the loader checks the
  key on both files before using it. The disc is read by its Joliet tree
  when it has one (`*iso-joliet-wanted*`): games open names the primary
  tree cannot hold (a hyphen there is an underscore).

## Tests

`tests/sys/ps3/loader/`: `crypto` (FIPS-197 / SP 800-38A vectors, zlib streams of
each block type), `elf` (a test executable: loading, binding, registers, a
run through HLE thunks to its exit), `self` (SELF containers built with the
real key tables: APP, zlib, debug, NPDRM free and `.rap`, wrong keys,
corrupt metadata), `iso` (PARAM.SFO; decrypted and encrypted disc images,
with no, a wrong and the right key; an image with a Joliet tree), `disc` (ECL, compiled: the real disc
of `XSPE_TEST_DISC`, skipped when absent). `tests/lower/loader.lisp`
lowers AES and inflate to C.

## Coverage

Working: everything above, on the disc it was built against (a decrypted
Redump image: the EBOOT, an APP SELF of key revision 0x1C, decrypts and
runs 1.2 M instructions to the first HLE TODO).

TODO: PRX loading (relocations, exports, module start/stop: the HLE's
sys_prx_load_module), imported variables and TLS variables (logged), the
0x2000 FNID reference tables, SPU ELFs, ELF32, 3K3Y images, files over 4
GiB on disc (multi-extent records), section hash (HMAC-SHA1) checks,
`act.dat` + IDPS licenses in the loader itself (the host may supply the
klicensee), `sys_process_get_paramsfo` (the PSF is read and shown only).
