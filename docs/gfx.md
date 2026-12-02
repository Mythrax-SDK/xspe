# The abstract graphics state

One model of rasterization, in the core (`src/core/gfx.lisp`, with the
formats and layouts of `texfmt.lisp` and the programmable stages of
`shade.lisp`, [shade.md](shade.md)), that every GPU writes: the guests'
(the RSX, the PS1's GPU, the PS2's GS) and the host's (Vulkan, whose
commands are described by their effect on it, `src/isa/vk`). A guest's
command says what it means there; whoever consumes the state draws it: a
guest's reference rasterizer (the PS1's reads it, `src/isa/psxgpu/raster.lisp`),
the one presenter on Vulkan (`src/present`). Nothing in it names a GPU:
a concept is named by what it does, and its documentation says which GPUs
have it.

## Form

```lisp
(setf (gs depth test) 1)              ; field TEST of group DEPTH of the state GFX
(setf (gs immediate 2 color) c)       ; element 2 of an indexed group
(gs scissor count)                    ; the element count of a counted group
(gfx-code combine-color destination)  ; a canonical enumerant
(gfx-draw gfx kind count 1 0 0 0)     ; an operation: a draw of the current state
```

A group is either *baked* (a pipeline holds it: `:part` says which part of
Vulkan's graphics pipeline library) or a *binding* (held per draw: buffers,
textures, immediate vertices, the render targets' memory) or an *event*
(the last draw, the last clear). A baked field that Vulkan has as fixed
function is set by a dynamic-state command or a pipeline; one it does not
have (the combine equation, the mask bit, dithering, fog, the alpha test)
is a key of the presenter's own shaders: `src/isa/vk/cost.lisp`'s planner
says so for every field (`:shader-key`).

## The machine

The graphics state is a machine, declared the way an ISA is:

- `(defgpu gfx :state gfx)` names it and its state type.
- Every field of the state is a register of `defregs`. `(find-regs 'gfx)` lists them: file `group-field`, with the group's element count when the group is indexed, and the width of its type (an enumeration's code is 8 bits; an f32 register holds a single-float).
- Its operations are `defgfxop`s, each a function `gfx-<op>` of the state whose body is its meaning:

| Operation | Meaning |
|---|---|
| `draw kind count instances first vertex-offset first-instance` | a draw of the current state (kind `direct` or `indexed`) |
| `draw-indirect kind buffer offset draw-count stride` | draws whose parameters are in a buffer |
| `clear aspects attachment r g b a depth stencil x y width height` | a clear of a rectangle of the targets |
| `clear-masked ... mask ...` | a clear of the colour channels in `mask` only |
| `flip buffer address width height pitch format` | an image in guest memory shown: a display buffer |
| `texel format address` | a texture's texel, read through its format: its canonical value |
| `vertex-element format address` | a vertex attribute's element, read through its format |
| `write-back format address` | a target's pixel, stored in guest memory, as the guest reads it back |

A guest front calls the operations: the RSX's draw, clear and flip methods, the PS1 GPU's and the GS's primitives. A host command whose `defvk` calls one makes that operation, with the parameters its call fixes. `vkCmdDraw` is a `draw` of kind `direct` and vertex offset 0. `vkCmdDrawIndexed` is one of kind `indexed`. `vkCmdClearAttachments` and `vkCmdBeginRendering` (a load op) make a `clear`. `(vk-op-plan 'draw :kind k ...)` in `src/isa/vk/cost.lisp` picks the cheapest such command. An operation that no command makes (`flip`, `clear-masked`) is the presenter's own, at run time.

The last three are the format primitives (`defgfxread`: they read, through a format, and change nothing). Their meaning is a texel's canonical value, four single floats r g b a: each channel's field through its kind, or the channel's constant (`texfmt-texel`, made once every format is registered). Each one is matched per guest format at build time, for its uses: texel for `:texture` and `:shadow`, vertex-element for `:vertex`, write-back for `:color` and `:depth`. The match picks the Vulkan format and the transform (a copy, a byte swap or a repack) by cost, through `vk-plan`, which `vk-op-plan 'texel :format code` returns. rsx_fmtdiff runs every RSX plan against the meaning: random guest texels through the transform, both sides read as canonical values, the host's through the view swizzle. A unorm or snorm that a plan widens or narrows may be one host step off.

## The model

| Concept | Groups | RSX | PS1 GPU | GS |
|---|---|---|---|---|
| primitives | `primitive topology`, `immediate` vertices or `vertex-binding`/`vertex-attribute`/`vertex-buffer`/`index` | arrays and indices in memory, quads, polygons | immediate: triangles (a quad a strip), lines, `rectangle-list` | immediate: one point, line, triangle or `rectangle-list` (a sprite) per kick |
| coordinates | `coordinates` (offset, fractional bits, perspective), `viewport` | clip space through the viewport | pixels, the drawing offset added | 12.4, XYOFFSET subtracted; ST/Q or UV |
| shading | `raster shade-model`, `fog` | flat or smooth | Gouraud | IIP; FOG with FOGCOL |
| programs | `program`, `shade.lisp` | vertex and fragment programs | (fixed function) | (fixed function) |
| textures | `texture`, `sampler` | 20 units, formats of `isa/rsx/format.lisp`, swizzled (morton) or linear | unit 0: the page, 4/8-bit CLUT or 15-bit, the window as `region-repeat`, texel 0 not drawn | unit 0: TEX0's PSM in local memory (`gs-swizzle`), CLUT (CSA), TEXA, CLAMP's four modes, TFX/TCC |
| tests | `alpha-test` (with `fail`), `depth`, `stencil`, `stencil-face`, `scissor` | all | the drawing area | ATE/ATST/AFAIL, ZTE/ZTST, SCISSOR |
| blending | `blend` (Vulkan's factors and ops), `combine` ((A - B) * C >> 7) + D | `blend` | `combine`: its four modes | `combine`: ALPHA, PABE (`select`), COLCLAMP (`clamp`) |
| the mask bit | `mask-bit force`, `test`, `pass` | - | E6h's set and check | FBA; DATE/DATM |
| dithering | `raster dither`, `dither-matrix` | dither enable | E1h bit 9 on shaded/modulated primitives, the fixed matrix | DTHE on 16-bit buffers, DIMX |
| writes | `blend write-mask` (channels), `write-bits` (bits), `depth write` | colour mask | - | FBMSK, ZMSK |
| targets | `color-target`, `depth-target` (formats), `attachment`, `depth-attachment` (address, pitch, `layout`), `pass` | surfaces in memory (linear or swizzled) | VRAM: `a1b5g5r5` at 0, pitch 2048 | FRAME, ZBUF: PSM in local memory |
| lines | `raster line-skip` | - | - | SCANMSK |

### Combining

Vulkan's blending (`blend`: source and destination factors, an operation)
is what the RSX has. The PS1 and the GS blend by one equation on the
target's channels as stored, integers:

    C = ((A - B) * C' >> 7) + D,  A, B, D in {source, destination, 0},  C' in {source alpha, destination alpha, FIXED}

with 128 as 1.0, then clamped to the channel (or wrapped: the GS's
COLCLAMP off). The PS1's semi-transparency modes are four of its cases
(the shift is a floor, so B/2+F/2 = B + ((F - B) * 64 >> 7) exactly):

| PS1 mode | A | B | C' | D |
|---|---|---|---|---|
| 0: B/2 + F/2 | source | destination | 64 | destination |
| 1: B + F | source | 0 | 128 | destination |
| 2: B - F | 0 | source | 128 | destination |
| 3: B + F/4 | source | 0 | 32 | destination |

`select`: every pixel, or only those whose source alpha's top bit is set
(the GS's PABE; on the PS1 a textured pixel's texel bit 15, its 1-bit
alpha in `a1b5g5r5`).

### Texels

A texture is a format (`texfmt.lisp` code), an address, a layout, a pitch
and a size. Indexed formats (`index4`, `index8`, `index8h`, `index4hl`,
`index4hh`) look up a CLUT (`clut-format`, `clut-address`, `clut-offset`:
the GS's CLUT buffer holds what was loaded from local memory; a presenter
uploads the buffer). What a texel does: `function` (modulate: Ct * Cf >> 7,
saturated; decal; highlight; highlight2), `use-alpha`; `zero-discard` (the
PS1's texel 0000h), `alpha0`/`alpha1`/`black-clear` (the GS's TEXA for
formats without a full alpha). Coordinates wrap by `sampler`'s address
modes: Vulkan's, the RSX's, and `region-clamp` (to [U0, U1]) and
`region-repeat` ((u AND U0) OR U1: the GS's REGION_REPEAT, the PS1's
texture window with U0 = NOT mask and U1 = offset AND mask).

### Formats and layouts (`texfmt.lisp`)

The rasterizers' formats are little-endian words, codes #x13000 and up:
`a8b8g8r8` (PSMCT32), `x8b8g8r8` (PSMCT24), `a1b5g5r5` (the PS1's VRAM
pixel, PSMCT16 and PSMCT16S), the index formats, `d32`, `x8d24`, `d16`.
Layouts: `linear` (rows `pitch` bytes apart: VRAM), `morton` (the RSX's
swizzled textures), and the GS's local memory `gs-swizzle` (`-s` PSMCT16S's
block order, `-z` the Z formats', `-zs` PSMZ16S's), whose addresses are
`texfmt-gs-addr32/16/8/4` [GSUM], checked against [PCSX2]'s tables.

## Rasterization rules

`raster rules` says how primitives cover pixels and attributes
interpolate: `vulkan` (pixel centres, the top-left rule, perspective-
correct: the RSX), `psx-spans` (the PS1's: spans stepped by a 16.16 DDA
from the top vertex, pixels whose top-left corner is inside, colours and
texel coordinates in 20.12 from the first vertex), `gs-corners` (the GS's:
pixel corners in 12.4 less XYOFFSET, the top-left rule).

## Exactness

The reference rasterizers are the GPUs' exact behaviour as far as it is
known (the PS1's against [XPS1EMU], tests/isa/psxgpu; the GS's after
[PCSX2]). The presenter draws the RSX's state with Vulkan's fixed
function; the PS1's with compute shaders that compute each pixel as the
reference does, so its VRAM on the device equals the reference's
(tests/present `present_raster`, and the PS1 binary's `--raster-check`),
except for a primitive that samples texels it draws itself
([src/present/README.md](../src/present/README.md)). The GS's primitives
are not drawn on Vulkan yet: its pictures are the reference's.
