# src/lib - file formats and codecs any machine may use

Package `LIB` (uses `CL` and `CORE`). Runtime code over guest memory (the
static subset of [docs/lisp.md](../../docs/lisp.md)), except SHA-1, which
runs at compile time. A machine's loader (the PS3's: `src/sys/ps3/loader`)
uses it and adds what is its own.

| File | Contents |
|---|---|
| `util.lisp` | `FMT-E-` status codes, `say` (the log, `*fmt-verbose*`), the staging area (a bump allocator in guest memory), guest byte helpers (`guest-move`, `le32`, `bytes=`, `cstr-len`, ...) |
| `gstruct.lisp` | `define-guest-struct`, `guest-ref`, `guest-set`, `guest-offset`, `guest-sizeof`: layouts in guest memory, by name, expanded to plain accesses |
| `hosts.lisp` | the `defhost`s of host files read into guest memory, the command line, text output; in-memory references (`ref-host-file-put`) |
| `sha1.lisp` | SHA-1 (FIPS 180-4), compile time |
| `aes.lisp` | AES-128/256, CBC / CTR / ECB in place over guest memory |
| `inflate.lisp` | zlib (RFC 1950) and DEFLATE (RFC 1951), guest to guest, Adler-32 checked |
| `elf.lisp` | ELF64 headers, program headers, `elf-check` (for a machine), PT_LOAD segments |
| `iso.lisp` | ISO 9660: the volume, directories, multi-extent files, lookup by path, the Joliet tree for a machine that asks for it; `iso-read`, which a machine with encrypted discs defines again |

Tests: `tests/sys/ps3/loader/*.lisp` (through the PS3 loader), `hle_nid`
(SHA-1).
