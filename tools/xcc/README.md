# xcc

C source to the C bitcode of `src/isa/cbc`. It lets a test build its program
with no toolchain for the guest. It is not in a default build: configure with
`-DXSPE_BUILD_XCC=ON`. The binary is `xcc`.

```
xcc [-t TARGET] --tree FILE.c    the tree, a node a line, no handles
xcc --targets                    the targets it knows
```

## What is here

| File | What it does |
| --- | --- |
| `pp.c` | The preprocessor and the lexer: macros, conditions, `#include` of the user's files, and built-in texts for the standard headers |
| `parse.c` | The parser and the type checker: the tree, each expression with its C type, constants folded where C wants a constant |
| `lower.c` | The tree to the bitcode of `src/isa/cbc`: words, then the data |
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

`tests/xcc` holds what each target gives for `layout.c`. The sizes, the
alignment and the sign of `char` of `x86_64-sysv` and `mipsel-o32` agree with
GCC 15.2 for those targets on the same file. Those of `aarch64-aapcs` and
`arm-aapcs` are from memory of their ABI documents *(unverified)*.

## The lowering

`xcc --bitcode FILE.c` prints the words, one a line, with its address and
its mnemonic, then the data and the names that are not `static`.
`xcc --lisp -o OUT FILE.c` writes the same words as a Lisp file for the
tests of `src/isa/cbc`. `--base` gives the address of the first word
(`0x10000`). The image is the code, then the data.

The convention is `lower.c`'s. The ISA knows only `r254`.

| Register | Use |
| --- | --- |
| `r0` to `r7` | The arguments. `r0` also holds the result. Each is zero-extended from the width of its C type. |
| `r16` to `r79` | The values of the expression that is worked out: the value at depth d is in r(16 + d). A call keeps the values below its depth in the frame. |
| `r254` | The return address |
| `r255` | The stack pointer. A frame is a multiple of 16 bytes: the return address, the kept values, then each parameter and local object. |

A scalar parameter or local object whose address is not taken can live in
a register, `r80` to `r252`, for as long as it is live. The analysis is in
`lower.c`, "objects in registers":

- Each node of a function has a position, in the order in which the code
  works the expressions out. An object is live from its declaration to its
  last use. A use in a loop keeps an object that is declared before the loop
  live to the loop's end.
- A use counts 8 times more for each loop around it. A call in the live
  range costs a store and a load with the same weight: the callee has the
  same registers, and the caller keeps what is live in the frame.
- The objects with the largest gain get registers first. Two objects share
  a register when their live ranges do not meet. An object with no gain
  stays in the frame, as does each array, struct and object whose address is
  taken.

An operator reads an object's register directly where that is safe. Other
expressions still copy the value to an expression register first.
`--frame` keeps each object in the frame.

A conversion is `zext` (to a narrower type) or `sext` (from a signed type to
a wider one). A value of type `bool` is 0 or 1 in 8 bits.

`lower.c` refuses, with a message that names the function and the reason:
floating types, a struct or union as a value (assigned, passed or returned),
bit-fields, a string literal with a prefix (`L""`), `goto` and labels, variable arguments, more than
8 arguments, a designator in an initialiser, braces left out of a nested
initialiser, an initialiser of a static object that is not an integer constant
(so no address), a function or object that another unit defines, a frame
above 32752 bytes, and a big-endian target.

## Not done

- Each item that the lowering refuses. Liveness is by position in the text,
  not by the flow of control, and most expressions do not yet use an object's
  register as an operand.
- Inline assembly, which the bitcode will carry with its operands, and
  `tools/as`.
- The layout of bit-fields is the System V x86-64 one for all targets.
- The built-in headers other than the three above still have LP64 types
  (`time_t`, `off_t`).
