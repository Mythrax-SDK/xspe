# The 3dfx Voodoo (src/isa/voodoo)

The Voodoo Graphics (SST-1) and the Voodoo2, described as an ISA, as
src/isa/vk describes Vulkan: the instructions are the register writes of
[SST1] and [V2SPEC] section 5, and their meaning is stated on the abstract
graphics state (src/core/gfx.lisp, docs/gfx.md) and on a reference Voodoo
that rasterizes into memory.

| File | Role |
|---|---|
| `model/sst1.lisp`, `model/voodoo2.lisp` | the boards (`XSPE_VOODOO_MODEL`, default voodoo2): TMUs, clock, memory, features (`:setup`, `:clamp`, `:tmu-rgb-factor`, `:fog-dither`) |
| `regs.lisp` | `defisa voodoo`; `vd-register-table`, `vd-bit-table`; `vd-reg-address` (a constant of the build's model) |
| `gen/sst1.lisp`, `gen/voodoo2.lisp` | generated from the specifications by tools/vdgen (`-DXSPE_REGEN=ON`, target `vd-regen`) |
| `fields.lisp` | the fields' names, each a row of the generated bit tables (checked by voodoo_regs) |
| `state.lisp` | the machine: registers, iterated parameters, frame and texture memory, counters, `vd-refuse` |
| `format.lisp` | textureMode's formats as core formats, codes #x14000 + n |
| `combine.lisp` | the combine units: one declared expression, `*vd-combine-expr*` |
| `raster.lisp` | the reference Voodoo: coverage, parameters, TMUs, the pixel pipeline, fastfill, LFB and texture writes |
| `sem.lisp` | `defvd`: each register write's meaning; `vd-write`, the decoder |
| `cost.lisp` | the cost model (`:role :gpu`, graphics clocks) |
| `plan.lisp` | `vd-op-plan`: the presenter's operations onto instructions, or refused with a reason |
| `host.lisp` | the card through PCI: the steps described (`vd-card-open`), a resolute's primitives as `defhost` (tools/ctil/resolute/voodoo: FreeBSD) |
| `display.lisp` | the card as a display: the video set-up (reset, 640x480 timing, the DAC's PLL, tiles, buffers, gamma, VGA pass-through), a picture through the LFB, the swap; to the reference when there is no card |

src/isel/vd.lisp matches a guest's colour combination onto the colour
combine unit by search and proof (`vd-combine-match`).

## The hybrid with the CPU host

The Voodoo plans with the build's CPU host as an assist (docs/gfx.md, "A
GPU with a CPU assist"): the SST-1's triangle setup, CLUT expansion and
texture conversion, blends no sequence of passes makes, LFB transfers.
Each side is priced by its own cost model (this directory's cost.lisp for
the card and the bus; the host's `:role :cpu` model for the CPU). Done:
the state planner (splan.lisp), the blend match over one pass and over
sequences (src/isel/psxgpuvd.lisp), CPU triangle setup and LFB transfers
in the PS1 pair. Not done: the cost comparison itself (the pair takes the
CPU setup always, the SST-1's only form), CLUT expansion, the CPU blend.

## MS-DOS

The Voodoo is the GPU of the planned MS-DOS port (an i386 host). Ready:
the description has no platform in it; host.lisp describes the steps of
[OPTN64] core/dos/voodoo.s (find 121A on PCI, read BAR0, initEnable = 3,
map 16 MiB uncached) over seven primitives. A DOS resolute must provide:
`host-pci-find` (configuration mechanism #1 on ports #xCF8/#xCFC, bus 0
first as optn64 does, or the PCI BIOS INT 1Ah B102h), `host-pci-read32`
and `-write32` (the same ports), `host-phys-map` (DPMI 0800h, or the
loader's O64_MAPPHYS: uncached pages), `host-phys-unmap`, and the window's
`host-vd-write32` and `-read32`. The card's video set-up (reset, timing, PLL
through dacData, VGA pass-through: optn64's order) is display.lisp's
`vd-display-open`, written through `vd-out`, which goes to the card or,
with no card, to the reference (`*vd-ref*`): the same steps run, and are
tested, on any host. Not described: the DAC is a part of the board, and
its PLL words are those of the ICS5342-type DAC that 86Box models; another
board's DAC needs other words. The CPU side of the hybrid plans (docs/gfx.md)
takes its costs from the host's cost model, so an i386 without SSE needs
no special case.

## Open gaps

* The cost of a register write (cost.lisp `:state`, 1 clock) is not
  measured and has no source (refs.md [VDGAPS]).

## What the reference does not do

Counted by `vd-refuse` (state.lisp), not silently wrong: the bilinear
filter (sampled nearest), mipmaps (the level is LODmin), the detail
factor, palette and YIQ textures (formats 1, 5, 9, 14), fbzColorPath's
local override (bit 7), alpha-blend dither subtraction, anti-aliasing,
LFB writes through the pixel pipeline, LFB formats other than 0-2 and 15,
the aliased register map (fbiInit3 bit 0). The Voodoo2's triangle setup
registers (sSetupMode ... sDrawTriCMD), its CMDFIFO and its blitter are in
the register table but have no DEFVD yet.

Where [SST1] and [MAME] differ, the specification wins: fog's difference
is signed and the sum clamped once (MAME clamps the product to 0..255).

## Tests (tests/isa/voodoo)

`voodoo_regs` (the tables against the bit rows and optn64's offsets),
`voodoo_display` (the display's set-up and a picture on the reference),
`voodoo_regen` (REGEN builds), `voodoo_raster` (hand-computed pixels),
`voodoo_plan`, `voodoo_combine` (about 9 minutes), `lower_voodoo_lower`.
