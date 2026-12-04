# src/isa/cbc: the C bitcode

Package `ISA.CBC`. This is the instruction set that `tools/xcc` lowers C to. It
is ours: this file and the comments of the Lisp files are its specification.
It is an ISA as the others are, so ctil makes from it an interpreter now and,
with a pair, a recompiler onto a CPU: a program in C becomes machine code
without a toolchain for that CPU.

## The machine

* 256 registers of 64 bits, `r0` to `r255`, a `pc`, and a pending exception.
* No C type is left. A value is an integer of 8, 16, 32 or 64 bits. A pointer
  is the target's integer. `tools/xcc` lowers a struct to offsets and a
  bit-field to shifts and masks.
* A register that holds a W-bit value holds it zero-extended. Each
  instruction of width W reads the low W bits of its sources and writes a
  result below 2^W.
* Memory is little-endian.
* `r254` takes the return address of a call. All other uses of registers are
  the convention of `tools/xcc`: `r255` the stack pointer, `r253` the frame
  pointer, arguments from `r0`, the result in `r0`.

## The encoding

One 64-bit little-endian word for each instruction, MSB first:

```
op:8 w:4 0:4 d:16 a:16 b:16
```

`w` is the width: 0 for 8 bits, 1 for 16, 2 for 32, 3 for 64. It is 0 where
the instruction has no width. `d`, `a` and `b` each hold a register number in
their low 8 bits, with the high 8 bits zero, or an immediate:

| Shape | d | a | b | Instructions |
| --- | --- | --- | --- | --- |
| `:dab` | rd | ra | rb | arithmetic, bitwise, shifts, comparisons |
| `:da` | rd | ra | 0 | `zext`, `sext` |
| `:dai` | rd | ra | signed 16 | `addi`, `ld` |
| `:iab` | signed 16 | ra | rb | `st` |
| `:di` | rd | signed 32 in a and b | | `li`, `lih` |
| `:ai` | ra | signed 32 in a and b | | `bnz`, `bz` |
| `:i` | 0 | signed 32 in a and b | | `br`, `call` |
| `:a` | 0 | ra | 0 | `callr`, `jr` |

A word that is no instruction raises `:illegal`. A register field with a bit
set in its high 8 bits is such a word.

## The instructions

| Opcode | Mnemonic | What it does |
| --- | --- | --- |
| `01` to `03` | `add` `sub` `mul` | modulo 2^W |
| `04` to `07` | `divu` `divs` `remu` `rems` | the quotient toward zero; the remainder with the sign of the dividend |
| `08` to `0A` | `and` `or` `xor` | |
| `0B` to `0D` | `shl` `shru` `shrs` | the count modulo W |
| `10` to `15` | `eq` `ne` `ltu` `lts` `leu` `les` | 1 or 0 |
| `18` `19` | `zext` `sext` | the low W bits to 64, with zeros or their sign above |
| `1A` `1B` | `li` `lih` | a signed 32-bit constant; the high 32 bits, the low 32 kept |
| `1C` | `addi` | 64 bits, a signed 16-bit constant |
| `20` `21` | `ld` `st` | W bits at `ra` + a signed 16-bit offset |
| `30` to `32` | `br` `bnz` `bz` | to the instruction's address + a signed 32-bit offset in bytes |
| `33` `34` | `call` `callr` | the address of the next instruction to `r254`, then the branch |
| `35` | `jr` | a jump through a register: a return, a `switch` |
| `3F` | `halt` | the program is done: raises `:breakpoint` |

An instruction with a width has four mnemonics: `add8`, `add16`, `add32`,
`add64`.

## Where C has no meaning

C leaves these undefined ([C23] 6.5.5, 6.5.7). The bitcode gives each a
meaning, so that the interpreter and each recompiler agree:

* A shift takes its count modulo W.
* The signed division of the least value by -1 gives the least value, and
  its remainder 0.
* A division by zero raises `:divide-error`, and writes no register.

## Not done

* Floating point.
* Inline assembly: an instruction that carries a host's instructions with
  their operands.
* A host role, a pair, and `tools/xcc`'s lowering to this encoding.
* Constants are two instructions (`li`, `lih`), not a second word (the
  maintainer chose this): a word
  that is data would make the instructions of two lengths.
