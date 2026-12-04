# cc

C source to the C bitcode of `src/isa/cbc`. It lets a test build its program
with no toolchain for the guest. It is not in a default build: configure with
`-DXSPE_BUILD_CC=ON`. The binary is `xspe-cc`.

```
xspe-cc [-t TARGET] --tree FILE.c    the tree, a node a line, no handles
xspe-cc --targets                    the targets it knows
```

## What is here

| File | What it does |
| --- | --- |
| `pp.c` | The preprocessor and the lexer: macros, conditions, `#include` of the user's files, and built-in texts for the standard headers |
| `parse.c` | The parser and the type checker: the tree, each expression with its C type, constants folded where C wants a constant |
| `util.c` | Memory, string buffers, interned names, and the targets |
| `main.c` | The command line |

The preprocessor and the parser come from ucas's cfront ([UCAS-CFRONT] in
`docs/refs.md`), without the parts that rewrite C into C.

## Data

Each table is a structure of arrays (`cc.h`): the tokens, the types and their
fields, the tree and its child lists, the symbols. A handle is a `uint32_t`
index into its table. Handle 0 is no handle in every table: entry 0 of each
table is reserved, so a zeroed field holds nothing.

## Targets

The C standard leaves the sizes of the types, their alignment, the sign of
`char` and the byte order to the implementation. `struct cc_target` holds them,
and `-t` chooses one at run time. The built-in `<stdint.h>`, `<stddef.h>` and
`<limits.h>` are written with macros that the target defines (`__INT64_TYPE__`,
`__SIZE_TYPE__`, `__LONG_MAX__`, as GCC names them), so one text serves all
targets.

| Target | Data model | `char` | `long double` |
| --- | --- | --- | --- |
| `x86_64-sysv` | LP64 | signed | 16 bytes |
| `aarch64-aapcs` | LP64 | unsigned | 16 bytes |
| `mipsel-o32` | ILP32, `long long` and `double` aligned to 8 | signed | 8 bytes |
| `arm-aapcs` | ILP32, `long long` and `double` aligned to 8 | unsigned | 8 bytes |

`tests/cc` holds what each target gives for `layout.c`. The sizes, the
alignment and the sign of `char` of `x86_64-sysv` and `mipsel-o32` agree with
GCC 15.2 for those targets on the same file. Those of `aarch64-aapcs` and
`arm-aapcs` are from memory of their ABI documents *(unverified)*.

## Not done

- The lowering to the bitcode, and `src/isa/cbc` itself.
- Inline assembly, which the bitcode will carry with its operands, and
  `tools/as`.
- The layout of bit-fields is the System V x86-64 one for all targets.
- The built-in headers other than the three above still have LP64 types
  (`time_t`, `off_t`).
