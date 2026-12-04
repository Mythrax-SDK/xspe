# References

xspe cites its sources. **Rule:** every fact, algorithm or table taken
from somewhere else is cited here, and the code or document that uses it
points at the entry by its key, e.g. `[BURS88]`. That includes
specifications, papers, other projects read as a facts reference, and
measurements. A cited version must be exact: an edition, an order number, a
tag or a commit. Something known only from memory, with no source yet, is
marked *(unverified)* where it is used, and is not listed here until a source
is found. Generated files name their input and its version or hash in their
header, as well as being listed here.

Keys are stable: never renumber or reuse one. Add new entries in the section
they belong to.

## Specifications and manuals

### Guest: PowerPC and Cell

- **[PPCISA]** IBM. *PowerPC Architecture Book, Version 2.02*, Books I–III
  (User Instruction Set, Virtual Environment, Operating Environment), January
  28, 2005. The PPU's instruction semantics (src/isa/ppc). Book I
  (`PPC_Vers202_Book1_public.pdf`, PDF SHA-256
  `d7802da975d0787feb5fecebec8116cf0b9413716c838037d8397cb623055246`, as
  mirrored at https://kib.kiev.ua/x86docs/POWER/ISA/) chapter 4 is the FPU
  of src/isa/ppc/fpu.lisp and ldst.lisp (sections and pages cited there):
  the FPSCR (4.2.2), single precision (4.3.5.1), rounding (4.3.6), the
  exceptions (4.4), the instructions (4.6), the estimates and fsel (5.2.1.1,
  5.2.2), the conversion models (appendix A).
- **[AVPEM]** Freescale Semiconductor. *AltiVec Technology Programming
  Environments Manual* (ALTIVECPEM), Rev. 3, 04/2006 (`ALTIVECPEM.pdf` from
  https://www.nxp.com/docs/en/reference-manual/ALTIVECPEM.pdf, PDF SHA-256
  `c16686d07e509cf059d9d11d7c3c807dea259497fc74d8fced41846f865406cd`). The
  VMX instructions (src/isa/ppc/vmx.lisp); its floating point (3.2: NJ,
  NaNs, the exceptions' results) and each float instruction's page.
- **[CBEPH]** IBM, Sony, Toshiba. *Cell Broadband Engine Programming Handbook*.
  The PPU's Cell-specific behaviour (src/isa/ppc/model/cell.lisp), the SPU
  channels and MFC (src/isa/spu). *Version not pinned.*
- **[SPUISA]** IBM, Sony, Toshiba. *Synergistic Processor Unit Instruction Set
  Architecture*, Version 1.2, January 27, 2007 (`SPU_ISA_v12.pdf`, PDF
  SHA-256 `36b38bc02b0317c1bb1c8500999138cb1ebba2248e4b38a96bca33d896e8e395`,
  as mirrored at http://www.ece.stonybrook.edu/~midor/ESE545/). The SPU's
  instructions (src/isa/spu); section 9 (p. 195-201: the extended-range
  single precision, double precision, the FPSCR) is src/isa/spu/float.lisp.
- **[PPC64ELF]** *64-bit PowerPC ELF Application Binary Interface Supplement*,
  version 1.9. 2004. Function descriptors (OPDs), the TOC, calling convention
  (src/sys/ps3/lv2/abi.lisp).

### Host: x86-64, SPIR-V, Vulkan

- **[SDM]** Intel Corporation. *Intel 64 and IA-32 Architectures Software
  Developer's Manual, Volume 2: Instruction Set Reference*, order number
  325383-093US. PDF SHA-256
  `d137a7887787bbb06c1a8b8bafd51958d8d2e16b4dff987a03226c845cca1516`. Every
  x86-64 form in src/isa/x86/gen (tools/sdmgen; cpmfile `intel-sdm-vol2`),
  and every IA-32 form in src/isa/i386/gen (`sdmgen --mode 32`: the rows
  whose "Compat/Leg Mode" column is Valid). The IA-32 models' features
  (src/isa/i386/model.lisp) quote the instruction pages: BSWAP, CMPXCHG,
  XADD, INVD, INVLPG, WBINVD ("introduced in the Intel486 processor
  family"), CPUID, CMPXCHG8B (CPUID.01H:EDX.CX8), RDTSC (.TSC), RDMSR and
  WRMSR (.MSR), CMOVcc and FCMOVcc (.CMOV), FCOMI/FUCOMI, RDPMC ("introduced
  in the Pentium Pro processor and the Pentium processor with MMX
  technology"), SYSENTER/SYSEXIT (.SEP), FXSAVE/FXRSTOR (.FXSR), and NOP's
  multi-byte form ("CPUID.01H:EAX[Bytes 11:8] = 0110B or 1111B").
- **[AGNER]** Agner Fog. *Instruction tables: Lists of instruction
  latencies, throughputs and micro-operation breakdowns for Intel, AMD, and
  VIA CPUs*, last updated 2025-09-20,
  https://www.agner.org/optimize/instruction_tables.pdf, PDF SHA-256
  `6b9b58d1177884f9dcb5b88fbb4ac43135565a4295e76101464d1a5d286fe25a`
  (cpmfile `agner-instruction-tables`). The IA-32 cost models
  src/isa/i386/cost/p5.lisp ("Intel Pentium and Pentium MMX", pages
  178-180: clocks and U/V pairability) and p6.lisp ("Intel Pentium II and
  Pentium III", pages 182-184: uops per port, latency, reciprocal
  throughput).
- **[I486PRM]** Intel Corporation. *Intel486 Microprocessor Family
  Programmer's Reference Manual*, 1992, as scanned by bitsavers
  (`components/intel/80486/1992_Intel_486_Programmers_Reference_Manual.pdf`),
  PDF SHA-256
  `d86207aaebd9b10464f2058efc61559e6141d3b072db100e89bfe17c8187e143`
  (cpmfile `intel-i486-prm`). The IA-32 cost model
  src/isa/i386/cost/i486.lisp: Table 10.1 "Intel486 Microprocessor Integer
  Clock Count Summary" (appendix E) and the clocks of the chapter 26
  instruction pages.
- **[HOTSPOT]** OpenJDK, tag `jdk-17-ga`,
  `src/hotspot/cpu/x86/stubGenerator_x86_32.cpp` lines 3870-3876: the JVM's
  strict double multiply and divide on the x87 scale an operand by 2^-15360
  and the result by 2^+15360 (`_fpu_subnormal_bias1`, `_fpu_subnormal_bias2`),
  so that a subnormal result is rounded once. The evidence for the x87
  sequences of an IEEE double product and quotient (docs/handoffs/i386.md).
- **[FIGUEROA95]** S. A. Figueroa. "When is double rounding innocuous?",
  *ACM SIGNUM Newsletter* 30(3), 1995, doi:10.1145/221332.221334: a single's
  + - * / and square root computed at 53 bits and rounded again to 24 give
  the single's result; the evidence that a single-precision operation on the
  x87 at 53-bit precision needs no fix-up (as ~/optn64's docs/cpu.md says).
- **[SPIRV]** The Khronos Group. *SPIR-V* machine-readable grammars, from
  KhronosGroup/SPIRV-Headers commit `496543121ce6419f23d6fa5d7194ba66c36212d2`
  (core grammar, and `extinst.glsl.std.450.grammar.json` version 100
  revision 2). src/isa/spirv/gen (tools/spvgen; cpmfile `spirv-headers`).
- **[VKXML]** The Khronos Group. Vulkan API registry `registry/vk.xml`, from
  KhronosGroup/Vulkan-Headers tag `v1.4.367`. src/isa/vk/gen (tools/vkgen;
  cpmfile `vulkan-headers`).
- **[VKPROF]** The Khronos Group / LunarG. *Vulkan-Profiles*, profile
  `profiles/LunarG/VP_LUNARG_minimum_requirements.json`, tag
  `vulkan-sdk-1.4.363.0`. The spec's required limits and features in
  src/isa/vk/gen/limits.lisp (tools/vkgen/limits.cmake; cpmfile
  `vulkan-profiles`).
- **[GLSL450]** The Khronos Group. *GLSL.std.450*, the extended instruction
  set specification, version 1.00, revision 2 (its grammar is [SPIRV]'s
  `extinst.glsl.std.450.grammar.json`). The semantics of the GLSL.std.450
  instructions in src/isa/spirv/ext450.lisp, the packing functions of
  src/core/shade.lisp (packUnorm4x8 and friends).
- **[VKSPEC]** The Khronos Group. *Vulkan 1.4 specification*, Vulkan-Docs tag
  `v1.4.367` (the release of [VKXML]): "Precision and Operation of SPIR-V
  Instructions" (operation precisions in src/isa/spirv/flt.lisp, ext450.lisp)
  and the shader interface rules (src/isa/spirv/shade.lisp).
- **[FLOATCTL]** The Khronos Group. *SPV_KHR_float_controls*, SPIR-V
  extension, revision 4 (the revision the GT 1030's driver reports, [GT1030]).
  The SignedZeroInfNanPreserve execution mode translated RSX programs declare.
- **[SRGB]** IEC 61966-2-1:1999, *Multimedia systems and equipment – Colour
  measurement and management – Default RGB colour space – sRGB*. The sRGB
  transfer functions of src/core/shade.lisp and the PKG/UPG and texture sRGB
  conversions in src/isel/rsxspvt.lisp.
- **[IEEE754]** IEEE. *IEEE Standard for Floating-Point Arithmetic*, IEEE Std
  754-2019. doi:10.1109/IEEESTD.2019.8766229. The IEEE primitives every float
  semantics is written with (src/core/float.lisp, docs/float.md): the
  operations (5.3-5.7), rounding (4.3), NaNs (6.2), exceptions and tininess
  (7), minimum/maximum (9.6).
- **[BoldoMuller11]** S. Boldo, J.-M. Muller. *Exact and Approximated Error
  of the FMA*, IEEE Transactions on Computers 60(2), 2011, 157-164.
  doi:10.1109/TC.2010.139. ErrFma (Algorithm 4) and its Theorem 2: the exact
  error of a fused multiply-add under bounds on the exponents, which the
  directed-rounding lowering of `ffma` checks (docs/float.md, ctilrt.h).
- **[IEEE754R08]** IEEE. *IEEE Standard for Floating-Point Arithmetic*, IEEE
  Std 754-2008. doi:10.1109/IEEESTD.2008.4610935. minNum and maxNum (5.3.1),
  the primitives `fminnum`/`fmaxnum` (src/core/float.lisp).

### GPU: AMD GCN (src/isa/gcn)

- **[AMDCI]** Advanced Micro Devices. *AMD Sea Islands Series Instruction
  Set Architecture*, Reference Guide, Revision 1.3, December 2013 (AMD
  document 70653), https://docs.amd.com/api/khub/documents/YO8RUh~LIQ5Cx3M_Kq9qkg/content,
  PDF SHA-512 `25901878594d84854d9456393410b81360771beb221b5b95b4373f940968bbc09e9374ca9edc5df17c4c1d8cd870efc7f1d247241ed4bf99435454c9eb128955`
  (pinned in cpmfile.json). Chapter 13, "Microcode Formats": the formats
  and opcodes of src/isa/gcn/gen (tools/gcngen), errata G-1 to G-6 in
  src/isa/gcn/README.md.
- **[X8664ABI]** *System V Application Binary Interface, AMD64 Architecture
  Processor Supplement* (the psABI): argument registers (3.2.3), the
  relocation types src/sys/orbis/link.lisp applies. *Version not pinned.*
- **[DREPPER-TLS]** U. Drepper. *ELF Handling For Thread-Local Storage*,
  version 0.20, 2013: TLS variant II (src/sys/orbis/cpu.lisp).
- **[LSB-EH]** The Linux Foundation. *Linux Standard Base Core
  Specification 3.0*, 10.6 "Exception Frames" (`.eh_frame_hdr`: version,
  `eh_frame_ptr_enc`, the encoded `eh_frame_ptr`; the DWARF pointer
  encodings, 10.5.1): the unwind information libkernel reports
  (src/sys/orbis/hle/posix.lisp). *Version as named.*

### RISC-V (src/isa/rv64, the skeleton of docs/isa.md)

- **[RVUNPRIV]** RISC-V International. *The RISC-V Instruction Set Manual,
  Volume I: Unprivileged Architecture*, version 20240411
  (`unpriv-isa-asciidoc.pdf` of riscv/riscv-isa-manual release `20240411`,
  PDF SHA-256
  `82f88088f1a159062f0dee6b8fc1f43afb9c889d6eea69083c21f1e79f55d83d`),
  CC-BY-4.0. Chapters 1.4-1.5 (byte order), 2 (RV32I) and 4 (RV64I): the
  semantics in src/isa/rv64/rv64i.lisp and state.lisp, quoted there.
- **[RVOPC]** riscv/riscv-opcodes, https://github.com/riscv/riscv-opcodes,
  commit `0d854ad60bdd23ddbd13986563005a7187313e78`, BSD-3-Clause:
  `arg_lut.csv` and `extensions/{rv_i,rv64_i,rv_m,rv64_m,rv_a,rv64_a,rv_f,
  rv64_f,rv_d,rv64_d,rv_zicsr,rv_zifencei}`. Every encoding in
  src/isa/rv64/gen/opcodes.lisp (tools/rvgen; cpmfile `riscv-opcodes`).

### MIPS (src/isa/mips: the PS1's R3000A, the PS2's R5900)

- **[BINUTILS]** GNU binutils 2.44, `opcodes/mips-opc.c` (the MIPS opcode
  table of the GNU assembler and disassembler), GPL-3.0-or-later;
  `binutils-2.44.tar.xz` from https://ftp.gnu.org/gnu/binutils/, SHA-512 in
  cpmfile.json (`binutils`). Every encoding in src/isa/mips/gen/opcodes.lisp
  (tools/mipsgen), with each instruction's membership of MIPS I, MIPS III
  and the R5900 (`INSN_5900`).
- **[MIPSIV]** C. Price. *MIPS IV Instruction Set*, revision 3.2, MIPS
  Technologies, September 1995. The instruction descriptions (operation
  pseudo-code) of MIPS I-IV for 32- and 64-bit processors: the semantics in
  src/isa/mips/mips1.lisp, quoted there; the delay slots and the 32-bit
  results sign-extended in 64-bit registers (state.lisp).
- **[R3000]** Integrated Device Technology. *IDT R30xx Family Software
  Reference Manual*, revision 1.0, 1994. The R3000A's load delay slot and
  coprocessor 0 (src/isa/mips/model/r3000a.lisp, exec.lisp).
- **[PSXSPX]** M. Korth (nocash) and contributors. *Nocash PSX
  Specifications* (psx-spx), the community-maintained edition,
  https://github.com/psx-spx/psx-spx.github.io, commit
  `6d7d1bc106a7e0b616b0330fe58401ab1ba57f0f` (2026-10-08), chapters
  "CPU Specifications" (`docs/cpuspecifications.md`) and "Geometry
  Transformation Engine (GTE)" (`docs/geometrytransformationenginegte.md`).
  The PS1's R3000A as measured on the hardware: values MIPS leaves
  undefined (division by zero, bltzal/bgezal linking), the load delay and
  lwl/lwr's merge with a load in flight (src/isa/mips/mips1.lisp,
  exec.lisp); coprocessor 0, the exception entry, the interrupt quirk of
  GTE commands (cop0r3k.lisp); the GTE's registers, every command's
  formulas, its saturation, FLAG and the UNR division table (gte.lisp);
  the PS-X EXE header (tests/isa/mips/psexe.c). The PS1 machine
  (src/sys/ps1, src/isa/psxgpu) relies on the chapters "Memory Map",
  "I/O Map", "Interrupts", "DMA Channels", "Timers", "Graphics Processing
  Unit (GPU)" (commands, rendering attributes, masking, wrapping, GPUSTAT,
  GP1, timings, dithering), "Sound Processing Unit (SPU)" (ADPCM, pitch,
  the Gaussian table, envelopes, voice flags, noise, transfers, IRQ),
  "CDROM Drive" (ports, commands, responses, delays, stat, GetID, sector
  delivery) and "CDROM Format", "Serial Interfaces (SIO)", "Controllers and
  Memory Cards" (the pad's sequence), "Kernel (BIOS)" (the function tables,
  memory map, events, threads, exceptions), "CDROM File Formats" (SYSTEM.CNF,
  PS-X EXE), each cited where used (`docs/<chapter>.md` of the same commit).
- **[PS1TESTS]** J. Czekański. *ps1-tests*,
  https://github.com/JaCzekanski/ps1-tests, commit
  `f727802fead11f1daa7549285548392ef87749cb` (2023-03-05), MIT. Test
  programs for the PS1, each with the log that a console printed
  (`<area>/<program>/psx.log`). Read for facts only: what a program
  executes (`main.cpp`) and which result the console gave. The description
  that relies on a result names the program and its test, and the tests of
  xspe use programs of their own.
- **[EECORE]** Sony Computer Entertainment Inc. *EE Core Instruction Set
  Manual* (PlayStation 2 developer documentation). The R5900's own
  instructions (MULT with rd, MADD, pipeline 1, SA, LQ/SQ, MMI, COP0, the
  FPU, the COP2 moves) in src/isa/mips/ee.lisp, cop0.lisp, mmi.lisp,
  fpu.lisp, vu0.lisp. *Version not pinned: no copy was at hand while the
  files were written; the operations quoted were checked against
  [PCSX2].*
- **[EEUM]** Sony Computer Entertainment Inc. *EE Core User's Manual*
  (PlayStation 2 developer documentation). The 128-bit GPRs, HI/LO and
  pipeline 1 (ch. 3), exception processing and COP0 (ch. 4, 5), the FPU's
  non-IEEE arithmetic and flags (ch. 8). *Version not pinned, as
  [EECORE].*
- **[VUUM]** Sony Computer Entertainment Inc. *VU User's Manual*
  (PlayStation 2 developer documentation). VU0's macro mode, its
  registers, flags (MAC, Status, Clipping) and arithmetic
  (src/isa/mips/vu0.lisp, eefloat.lisp). *Version not pinned, as
  [EECORE].*
- **[PCSX2]** PCSX2, https://github.com/PCSX2/pcsx2, commit
  `2d5faa627ff54f3fb2a69a43286181bee071a1c3` (tag v2.2.0),
  GPL-3.0-or-later; the files `pcsx2/R5900OpcodeTables.cpp` (SHA-256
  `b2ca3198b76b5bb152dfab9e46e049c0eaef9b9d94584c122af98726e6c05af0`),
  `R5900OpcodeImpl.cpp`, `MMI.cpp`, `FPU.cpp`, `R5900.cpp`, `COP2.cpp`,
  `VU0.cpp`, `VUops.cpp`, `VUflags.cpp`, `DebugTools/DisR5900asm.cpp`,
  `x86/iFPUd.cpp` (FPU_ADD_SUB: the FPU adder's single guard bit),
  `x86/microVU_Misc.inl` (ADD_SS_Single_Guard_Bit: the VUs' adder),
  `x86/microVU_Lower.inl` (mVU_SQRT), `Pcsx2Config.cpp` (the rounding
  modes: FPUDivFPCR nearest, the VUs' their own)
  (read, not copied, except the decode tables); `pcsx2/SIO/Memcard/
  MemoryCardProtocol.cpp` and `pcsx2/SIO/Sio2.cpp` (the memory card's
  answers, src/sys/ps2/mcard.lisp). An EE implementation
  written apart from binutils: its decode tables are the independent
  reference of the R5900's encodings (tests/isa/mips/pcsx2.lisp,
  `mips_eeenc`), and its interpreter settles what the manuals leave open
  (division by zero, SA's unit, the odd words of PHMADH/PHMSBH, VRNEXT's
  LFSR, CTC2's writable bits, CPCOND[2], the operand of SQRT.S), each
  cited where used. For the PS2 machine (src/sys/ps2, src/isa/gs,
  src/isa/vu) also, of the same commit and read the same way: the GS's
  local memory tables `pcsx2/GS/GSTables.cpp` and `GSLocalMemory.h`
  (the layouts of src/isa/gs/lmem.lisp were checked against them),
  `GS/GSRegs.h`, `GS/GSState.cpp` (the vertex queue, PACKED registers),
  `Gif*.cpp`, `Vif_Codes.cpp`, `Vif_Unpack.cpp` (UNPACK's V2/V3 writes,
  filling, MODE 3), `VUops.cpp` (the micro decode tables), `Dmac.h`,
  `Hw.h`, `Counters.cpp`.
- **[GSUM]** Sony Computer Entertainment Inc. *GS User's Manual*
  (PlayStation 2 developer documentation): the GS's registers, local
  memory, drawing and transfers. *Version not pinned (not on the
  server); every fact taken from it was checked against [PCSX2] or
  [PS2TEK].*
- **[PS2TEK]** psi-rockin, *ps2tek*, https://github.com/psi-rockin/ps2tek,
  commit `1c9166066c3ab9ad089a4d12088acaa9476df4b6` (`index.html`):
  the PS2's memory maps (EE, IOP), registers, DMAC, GIF, VIF, SIF, and
  "IOP Timers" (the IOP's six root counters: src/sys/ps2/iopcnt.lisp),
  "SIO2 Registers" and "IOP DMA" (src/sys/ps2/sio2.lisp, iopcpu.lisp).

### AArch64 and the Switch's GPUs (src/isa/a64, src/isa/sm53, src/isa/sm86)

- **[SCARLETNX]** ScarletNX, https://github.com/scarletnx/ScarletNX, commit
  `6954af4202ee3073a3ea4f6effdac90cdfbe9f09` (2026-11-29),
  GPL-3.0-or-later. The Sail and the decode files that `tools/sailscaf`
  reads (docs/a64-from-sail.md): `src/common/cpu/aarch64/sail/a64.sail`
  (an extract of [SAILARM]), `nx.sail` (its EL0 fixups) and `a64.roots`;
  `src/nx/gpu/shader/sail/*.sail` with `sm53.roots` and `sm86.roots`;
  `src/nx/gpu/shader/sm53.decode` (its encodings are [EDEN]'s) and
  `sm86.decode` (its encodings are [NAK]'s); `src/nx/hle/svc/hos.svc`, which
  the build reads (cmake/horizon.cmake), and `tools/svcgen/svcgen.c`, which
  xspe's tools/svcgen ports: both carry Eden's `tools/svc_generator.py`
  (its declarations and register allocation, GPL-3.0-or-later and
  GPL-2.0-or-later). `tools/sailscaf/parse.c` and
  `sailgen.h` are ScarletNX's `tools/sailgen` front end, copied unchanged.
  Horizon's IPC and services (src/sys/horizon/ipc, src/sys/horizon/service):
  `src/nx/hle/kernel/ipc.c` and
  `ipc.h` (HIPC and CMIF parsed and answered, domains, sessions, the
  control requests), `src/nx/hle/services/sm.c` and `set.c` (ported from
  Eden's `sm.cpp` and `settings_server.cpp`, `system_settings_server.cpp`,
  `settings_types.h`, `system_version.cpp`: copyright 2026 Eden Emulator
  Project, 2018 and 2021 yuzu Emulator Project, GPL-2.0-or-later),
  `result_codes.inc` (the results' names), and `tools/swipc/swipc.c`, whose
  lexer, parser and layout of each command xspe's tools/swipcgen ports.
  src/sys/horizon/ipc/gen/ifaces.lisp as committed is what swipcgen writes
  from this commit's `types.swipc`, `sm.swipc` and `set.swipc`, then
  src/sys/horizon/service/fs.swipc, time.swipc and pl.swipc. These three
  are the .swipc files that ScarletNX removed when it answered their
  services natively, each copied unchanged (below a note) from the last
  commit that has it: `src/nx/hle/filesystem/fs.swipc` at
  `3e55ae453d8ce31449e508785bdd5f0dd98e35e5` (removed by 3781d4c4),
  `src/nx/hle/services/time.swipc` at
  `8faabf0862601fbf283ea64115ba27eee4539bb1` (removed by d0e7cedb) and
  `src/nx/hle/services/pl.swipc` at
  `d0e7cedbc0c659a9640d8d25a5ad7ea43cc91dc4` (removed by 9d371eb8); its
  `types.swipc` is the same at those commits and at this one. Horizon's
  file system service (src/sys/horizon/fs, src/sys/horizon/service/fsp.lisp):
  at commit `3e55ae453d8ce31449e508785bdd5f0dd98e35e5`, the last before its
  fsp-srv went (3781d4c4: ScarletNX answers `nn::fs` natively since), `fs.c`
  (the RomFS image from a `romfs/` folder, ported from Eden's
  `src/core/file_sys/fsmitm_romfsbuild.cpp`, copyright 2018 and 2019 yuzu
  Emulator Project, GPL-2.0-or-later; the save folders; the IStorage,
  IFileSystem, IFile and IDirectory handlers and their checks) and
  `src/common/filesystem/tree.c` (the paths, create, remove and rename).
  src/isa/a64/gen/enc.lisp (412 encodings), src/isa/sm53/gen/enc.lisp (252
  forms) and src/isa/sm86/gen/enc.lisp (355 forms) as committed are what
  sailscaf writes from this commit, byte for byte. The input is not pinned
  (`XSPE_SCARLETNX_DIR`): a later commit is cited here when a regeneration
  changes a file. Its PS Vita driver at commit
  `9ef32632dafe236dc06939e93b9ac1e3a4e366fd` (2026-11-29), read for facts
  and behaviour, not translated (src/sys/vita): `docs/platforms/vita/README.md`,
  `src/vita/loader/image.c` (the SELF, the SCE ELF, the relocation formats,
  the import stubs and variable references), `src/vita/runtime/process.c`,
  `process.h` and `main.c` (the memory map, the module_start chain, the
  shipped modules' places), `src/vita/hle/*.c` (what each system function
  answers), and `src/vita/hle/*.hook`, which the build reads
  (cmake/vita.cmake, tools/vnidgen, written for xspe): the NIDs, names and
  signatures of the system's functions. Copyright the ScarletNX
  contributors, GPL-3.0-or-later.
- **[SAILARM]** sail-arm, https://github.com/rems-project/sail-arm, commit
  `5416ef6b43e9527c38dc71fb752259c1d01a47e1`, the Armv9.4-A model
  (`arm-v9.4-a/src/instrs64.sail`, `v8_base.sail`): Arm's ASL translated to
  Sail, copyright Arm Limited and its authors, BSD-3-Clause-Clear.
  [SCARLETNX]'s `a64.sail` is the part of it that its subsets reach, copied
  as it is. The A64 decode clauses (the encodings of src/isa/a64/gen) and
  the pseudocode the semantics in src/isa/a64 are written from.
- **[EDEN]** Eden, https://git.eden-emu.dev/eden-emu/eden, commit
  `33bd5c78d6f4d97e7c7d6167096e798b82da2c54`,
  `src/shader_recompiler/frontend/maxwell/maxwell.inc` (copyright 2021
  yuzu Emulator Project, GPL-2.0-or-later). The Maxwell (SM53) opcode
  patterns of [SCARLETNX]'s `sm53.decode`, and through it of
  src/isa/sm53/gen/enc.lisp. Checked: each of the 257 patterns of
  `sm53.decode` whose name maps to one of `maxwell.inc`'s (`_R` `_reg`,
  `_C` `_cbuf`, `_I` `_imm`) has the same bits at this commit; the other
  nine are SHF and LEA under other names.
- **[NAK]** Mesa's NAK, the NVIDIA compiler of Mesa,
  `src/nouveau/compiler/nak/sm70_encode.rs` (the encoder of SM70 to SM89)
  and `sph.rs`, copyright 2022-2023 Collabora, Ltd., MIT; read in the
  scarletnx/mesa fork at commit `ddccd84425715d8b60525627bcd526800b863235`
  (the file last changed in `3c253c7f2363f07bff5167cc6a51148333fc55f3`).
  The SM86 opcodes and operand fields of [SCARLETNX]'s `sm86.decode`, and
  through it of src/isa/sm86/gen/enc.lisp. The opcodes NAK does not emit
  (FSEL, R2P, I2FP, DEPBAR and four surface forms) are ScarletNX's own,
  from programs it captured, as `sm86.decode`'s header says.

- **[LZ4BLOCK]** Y. Collet. *LZ4 Block Format Description*,
  `doc/lz4_Block_format.md` of https://github.com/lz4/lz4, tag `v1.10.0`
  (commit `ebb370ca83af193212df4dcbadcc5d87bc0de2f0`), BSD-2-Clause. The
  block format src/sys/horizon/loader/lz4.lisp decodes and
  tests/sys/horizon/nxpack.c writes (sequences, the end rules).
- **[AAELF64]** Arm. *ELF for the Arm 64-bit Architecture (AArch64)*,
  `aaelf64/aaelf64.rst` of https://github.com/ARM-software/abi-aa, commit
  `47ff1c95a125e34ada367b497684e5b3fd4670a9`. The dynamic relocations
  (5.7.12) src/sys/horizon/loader/relocate.lisp applies.
- **[SWITCHBREW]** Switchbrew, https://switchbrew.org/wiki, the pages
  "NSO", "NRO", "NPDM" and "SVC" as of 2026-12-02, and "IPC Marshalling"
  and "Error codes" as of 2026-12-03 (a wiki: no revision is pinned, the
  facts are checked against [SCARLETNX]'s loader.c, hos.svc, ipc.c and
  result_codes.inc). The executable formats of src/sys/horizon/loader, the
  SVC numbers, the message format and the results of src/sys/horizon/ipc.

### PlayStation Vita (src/sys/vita)

- **[VITADEVWIKI]** The PS Vita developer wiki, https://wiki.henkaku.xyz/vita,
  the pages "SELF File Format", "SCE ELF", "System File Object (SFO) (PSF)"
  and "ScePower" as of 2026-12-02 (a wiki: no revision is pinned; the
  formats are checked against [SCARLETNX]'s image.c and the games' files).
  The SELF header's offsets and segment infos, the module info, the import
  and export tables, the relocation entry formats, param.sfo.
- **[VITAHEADERS]** vitasdk, vita-headers, https://github.com/vitasdk/vita-headers,
  MIT. `include/psp2/kernel/*.h`, `io/*.h`, `ctrl.h`, `display.h`, `rtc.h`:
  the structures, flags and error codes of the system's functions; `db/360/*.yml`
  (firmware 3.60): the names of the NIDs that [SCARLETNX]'s .hook files do
  not have (sceKernelGetStdin, sceKernelGetStdout, sceKernelGetStderr,
  sceKernelGetModuleInfoByAddr, _sceUlobjMgrRegisterLibultProtocolRevision,
  sceDisplayGetVcount), looked up as of 2026-12-02. [SCARLETNX]'s NIDs are
  vita-headers'. `include/psp2/gxm.h` at commit
  `c00157c2abd6dfa05c126e7f2f4efb29e8431ba6` (2026-12-02): SceGxm's error
  codes and enumerations (texture, colour, depth and attribute formats and
  their swizzles, the texture types, filters and address modes, depth and
  stencil functions and operations, cull, polygon, region clip and primitive
  modes, blend factors and functions, the parameter categories, types and
  semantics) and its structures' layouts (src/isa/gxm, src/sys/vita/hle/gxm.lisp).
  At commit `c00157c2abd6dfa05c126e7f2f4efb29e8431ba6`
  (2026-11-11): `db/360/*.yml`, the 717 names of src/sys/vita/nidmore.lisp;
  `include/psp2/fiber.h`, `touch.h`, `motion.h`, `ctrl.h`, `common_dialog.h`,
  `message_dialog.h`, `ime_dialog.h`, `savedata_dialog.h`, `apputil.h`,
  `registrymgr.h`, `sysmodule.h`, `audioout.h`, `audioin.h`, `ngs.h`,
  `net/*.h`, `np/*.h`, `kernel/modulemgr.h`, `io/dirent.h` and
  `psp2common/kernel/*.h`: the structures, constants and error codes of the
  functions in src/sys/vita/hle.
- **[VITATOOLCHAIN]** vitasdk, vita-toolchain, https://github.com/vitasdk/vita-toolchain,
  `src/sce-elf.h` (MIT): the layouts of `sce_module_info_raw`, the import
  and export entries (`sce_module_imports_raw`, `_short_raw`,
  `sce_module_exports_raw`) and the relocation entries.
- **[AAPCS32]** Arm. *Procedure Call Standard for the Arm Architecture*,
  `aapcs32/aapcs32.rst` of https://github.com/ARM-software/abi-aa (2024Q3):
  6.1.2 (the base standard's parameter passing), 6.5 (the VFP variant's
  co-processor registers, back-filling), the results' places, as
  tools/vnidgen lays the HLE's arguments out.
- **[AAELF32]** Arm. *ELF for the Arm Architecture*, `aaelf32/aaelf32.rst` of
  the same repository (2024Q3), 5.6: the relocation codes
  src/sys/vita/loader/reloc.lisp applies (ABS32, REL32, PREL31, the
  branches, MOVW and MOVT in A32 and Thumb, TARGET1, TARGET2, V4BX).
- **[ARMARM]** Arm. *Arm Architecture Reference Manual for A-profile
  architecture*, DDI 0487 K.a: TPIDRURO (CP15 c13, c0, 3), the user
  read-only thread ID register the Vita's kernel points at a thread's TLS.
- **[FFMPEG]** FFmpeg 9.0.2 (the release cpmfile.json pins, its hash
  there), LGPL-2.1-or-later, `libavcodec/atrac9tab.h`: ATRAC9's sample
  rates by index (`at9_tab_samplerates`), samples a frame
  (`at9_tab_sri_frame_log2`) and channel layouts (`at9_block_layout`),
  which src/sys/vita/hle/audiodec.lisp reads from a configuration word;
  `libavcodec/atrac9dec.c`: the extradata it takes (12 bytes, the
  configuration at 4) and the block size.
- **[C99]** ISO/IEC 9899:1999, *Programming languages - C*, 7.19.6.1 (the
  fprintf conversions f F e E g G a A, their flags, width and precision),
  which src/sys/vita/hle/clib.lisp's formatted output follows; checked
  against the host's libc on 13 formats (tests/sys/vita/sys.s).

### The PS Vita's GPU shaders (src/isa/usse, src/isel/ussespv*.lisp)

- [SCARLETNX-BANS] ScarletNX at commit `9ef32632dafe236dc06939e93b9ac1e3a4e366fd`,
  `src/common/gpu/vk/extension_bans.txt` (its driver ban table), with
  `extension_bans.c` and `.h` (how a line is read and matched),
  `cmake/vk_extension_bans.cmake`, `tests/vk_extension_bans.c` and
  `docs/dev/development.md` "Driver bans". ScarletNX is GPL-3.0-or-later
  (its LICENSE: the GNU GPL version 3), as xspe is. Used as facts, not
  code: xspe's table (tools/ctil/resolute/vulkan/bans.h) holds the lines
  whose key the presenter or the translated programs use, each with its
  ScarletNX line number, ScarletNX's own source for it (Dolphin, ANGLE,
  yuzu, Eden, ScarletNX issues, Amberlith runs) and what breaks; the
  numbering of each driver's versions (NVIDIA A<<22|B<<14|C<<6|D, Intel's
  Windows driver its last two numbers N3<<14|N4, MoltenVK
  A*10000+B*100+C, the rest VK_MAKE_VERSION) and the driver names of each
  VkDriverId are ScarletNX's. The matching code is xspe's own. Taken:
  lines 85, 86 (OpConvertSToF, OpConvertUToF off on Turnip: xspe has no
  other way yet, said), 87-90 (Fma, OpImageSampleExplicitLod), 163, 164
  (VK_EXT_custom_border_color), 190-192 (extendedDynamicState,
  VK_DYNAMIC_STATE_CULL_MODE on Mali), 195-197 (primitiveRestartEnable),
  198-200 (VkViewport.minDepth), 201 (VK_FORMAT_D32_SFLOAT), 202, 203
  (vkCmdClearAttachments), 208 (VK_IMAGE_CREATE_CUBE_COMPATIBLE_BIT), 216
  (vkCmdCopyImageToBuffer), 217 (VK_MEMORY_PROPERTY_HOST_CACHED_BIT on
  Mali), all "warn" but 85 and 86. Not taken: the lines about what xspe
  does not use (timeline semaphores, geometry shaders, transform
  feedback, clip and cull distances, scaled vertex formats, compute,
  topology as dynamic state, 32 vertex bindings, the rasterizer discard
  state), the "prefer" lines (no plan takes a driver's preference yet),
  and line 132 (vkCreateGraphicsPipelines off on NVIDIA on unix: pipelines
  made from several threads at once; xspe makes them on one thread).
- [SCARLETNX] at commit `9ef32632dafe236dc06939e93b9ac1e3a4e366fd`
  (2026-11-29), its `src/vita/gpu/`: `usse.decode` (the encodings, which
  are Vita3K's patterns: written as src/isa/usse's DEFUSSE strings),
  `sail/usse*.sail` (what each instruction computes, the operand decode of
  each: written by hand as the OPS- functions and bodies), `usse.c` (the
  operand model: banks, doubled registers, the internal registers, the
  swizzle tables, loads, stores, packing, repeats, predicates, the walk of
  a program's blocks, the GXP interface), `usse_constants.inc` (the
  FPCONSTANT tables), `gxp.h` (the GXP layout), `sail/usse_mem_spirv.h`
  (the gather's register layout and weights). GPL-3.0-or-later; ScarletNX
  ported them from [VITA3K] (GPL-2.0-or-later). The viewport transform of
  the vertex outputs (`usse.c` vertex_outputs, `render.c` its push
  constants): with the viewport on, Vulkan's viewport from GXM's x and y
  offsets and scales, and z' = zscale z + zoffset w in the program; off,
  x' = 2 x / width - 1 over the target, y' alike, and z' = w: xspe does
  the same. No other source gives these; *(unverified)*: the user took
  ScarletNX as the source for them (2026-12-03). ScarletNX makes the
  depth transform in the program only (`render.c`: the viewport's depth
  range 0..1, z in UssePush); xspe's second form puts it in the viewport's
  depth range with clip z in [-w, w], VkPipelineViewportDepthClipControl-
  CreateInfoEXT's negativeOneToOne ([VKXML]: VK_EXT_depth_clip_control),
  with VK_EXT_depth_range_unrestricted for a range past [0, 1]. No driver
  bug with either form is known from a source; [SCARLETNX-BANS]'s lines
  198-200 (VkViewport.minDepth above maxDepth, said on three drivers)
  touch form 1, which sets minDepth above maxDepth where GXM's z scale is
  negative. A fragment program with GXP flag 7
  (FRAGCOLOR_USED, `usse.c` 1295-1314: `reads_color`) starts with its
  pixel's colour in O0-O3 in the output type (varyings byte 10), read as a
  SubpassData input attachment (InputAttachmentIndex 0) at (0, 0);
  `render.c` (color_layout, its draw: 2119-2183) reads colour target 0 in
  place with VK_KHR_dynamic_rendering_local_read: the target in GENERAL with
  INPUT_ATTACHMENT usage, the input attachment written with the draw's
  set, and a by-region barrier (colour attachment writes to input
  attachment reads) before such a draw. xspe's presenter does the same,
  the target in GENERAL only in a pass whose draws read it
  (src/present/frame.lisp present-pass), the input attachment in set 0
  with the textures by the planner's plan (src/isa/vk/sampler.lisp
  VK-EMIT-DESCRIPTORS: pushed, or a set written and bound), the barrier
  host_vkp_read_barrier (tools/ctil/resolute/vulkan/present.c); the
  Khronos validation layer (Vulkan SDK on fbsd-srv, 2026-12-03) finds no
  error in vita_gxm's three scenes on the GT 1030 and on lavapipe.
- [VITA3K] at commit `f68b6ee` (2026), read for facts: the patterns of
  `vita3k/shader/src/usse_translator_entry.cpp` for SOP3, I8MAD, VLDST,
  SMP, PHAS, NOP, BR, SMLSI, SMBO, KILL, LIMM, DEPTHF and SPEC (tests/isa/usse
  checks the fixed bits of ours against them); `translator/alu.cpp` sop3
  (its operands, selectors, complements and operations); `translator/data.cpp`
  vldst (the store: op 2, src2 the data, the address and REG_INDEX_BASE);
  `translator/texture.cpp` smp (sb_mode 2 ".info", dim 3 a cube). Vita3K
  has no semantics for I8MAD, I8MAD2, a call or a return: xspe refuses them.
- No document of the SGX's USSE from Imagination is used: none is public.
  What no source gives is marked *(unverified)* in the files.

### AArch32 (src/isa/a32: the Switch's Cortex-A57, the PS Vita's Cortex-A9)

- **[INSTRS32]** sail-arm's AArch32 instructions,
  `arm-v9.4-a/src/instrs32.sail` at [SAILARM]'s commit
  `5416ef6b43e9527c38dc71fb752259c1d01a47e1` (copyright Arm Limited and its
  authors, BSD-3-Clause-Clear). The decode clauses `tools/sailscaf --arm32`
  makes src/isa/a32/gen/enc.lisp from (1020 encodings: the roots of
  `tools/sailscaf/a32.roots`), and the decode and execute functions the
  semantics are written from, which gen/stubs.lisp quotes.
- **[ARMARM7]** Arm Limited. *ARM Architecture Reference Manual, ARMv7-A
  and ARMv7-R edition*, ARM DDI 0406C.d, 2018.
  https://developer.arm.com/documentation/ddi0406/cd/. The ARMv7-A the a9
  model is (src/isa/a32/model/a9.lisp): PL0's CP15 registers (B4.1), the
  VFPv3 and Advanced SIMD pseudocode where ARMv8 changed it (FPRecipStep,
  FPRSqrtStep not fused: A2.7.6; the FPSCR's Len and Stride: A2.7.4), the
  exclusive monitors (A3.4).
- **[ARMARM-A]** Arm Limited. *Arm Architecture Reference Manual for
  A-profile architecture*, ARM DDI 0487 (the AArch32 chapters, G and
  J1; [INSTRS32] is its Armv9.4-A pseudocode in Sail).
  https://developer.arm.com/documentation/ddi0487/. The a57 model's ARMv8.0
  AArch32 (src/isa/a32/model/a57.lisp).
- **[A9TRM]** Arm Limited. *Cortex-A9 Technical Reference Manual*, revision
  r4p1, ARM DDI 0388I, 2012.
  https://developer.arm.com/documentation/ddi0388/i/. The Cortex-A9's
  implementation choices: no generic timer, no hardware divide, the CP15
  registers PL0 reaches.
- **[A9FPU]** Arm Limited. *Cortex-A9 Floating-Point Unit Technical
  Reference Manual*, revision r4p1, ARM DDI 0408I, 2012.
  https://developer.arm.com/documentation/ddi0408/i/. VFPv3-D32 with the
  half-precision conversions; no trapped FP exceptions (the FPSCR's enables
  RAZ/WI); the short vectors not supported.
- **[A9NEON]** Arm Limited. *Cortex-A9 NEON Media Processing Engine
  Technical Reference Manual*, revision r4p1, ARM DDI 0409I, 2012.
  https://developer.arm.com/documentation/ddi0409/i/. The Advanced SIMD
  the a9 model has, with its half-precision conversions.
- **[A57TRM]** Arm Limited. *Cortex-A57 MPCore Processor Technical Reference
  Manual*, revision r1p3, ARM DDI 0488H, 2016.
  https://developer.arm.com/documentation/ddi0488/h/. The a57 model: the
  optional features it has (CRC32, the Cryptographic Extension), no trapped
  FP exceptions.

### PlayStation 5 (src/sys/ps5, src/isa/rdna)

- **[RDNA2ISA]** Advanced Micro Devices. *"RDNA 2" Instruction Set
  Architecture Reference Guide*, 30 November 2020 (AMD document 70648,
  `rdna2-shader-instruction-set-architecture.pdf` from
  https://gpuopen.com/download/rdna2-shader-instruction-set-architecture.pdf,
  291 pages, PDF SHA-256
  `22aec03f2706dba2e148ffde1f3a25d5cdd42c71a96f95240aeb48d995d44795`;
  cpmfile `amd-rdna2-isa`). Chapter 2.1 (wave32 and wave64), chapter 3
  (the wave's state: Table 2, the PC 3.2, EXEC 3.3, STATUS 3.4, SCC 3.8,
  VCC 3.9) for src/isa/rdna/state.lisp; chapter 13 (every microcode
  format's field table, 13.1-13.9, and the operand codes of Tables 63 and
  75) for src/isa/rdna/formats.lisp. Its licence lets it be read, not
  copied: it is not in the tree.

- **[ROADPS5]** Mark Cerny, *The Road to PS5*, Sony Interactive
  Entertainment, a presentation of 18 March 2020, and Sony's
  announcement of the same day ("Unveiling New Details of PlayStation 5:
  Hardware Technical Specs", PlayStation Blog). The PS5's hardware in
  src/sys/ps5/README.md: the Zen 2 cores and their clock, the GPU's
  compute units and clock, the memory, the SSD and its decompressor, the
  Tempest audio unit. *Not pinned (a video and a blog post).*

### GPU: the 3dfx Voodoo (src/isa/voodoo)

- **[SST1]** 3dfx Interactive. *SST-1 (a.k.a. Voodoo Graphics) High
  Performance Graphics Engine for 3D Game Acceleration*, Revision 1.61,
  December 1, 1999 (`voodoo_graphics.pdf` from
  http://www.o3one.org/hwdocs/video/voodoo_graphics.pdf, 91 pages, PDF
  SHA-256 `518d7706c6d3abae26ca06d8eee4dee024308c2df68a7d47235c091763bf4daf`;
  cpmfile `3dfx-sst1-spec`). Section 2 (the performance figures: cost.lisp),
  3 (the architecture), 4 (the address space), 5 (every register: the
  generated src/isa/voodoo/gen/sst1.lisp, tools/vdgen; the fields of
  fields.lisp by section), 5.15-5.30 (the pixel pipeline: combine.lisp,
  raster.lisp), 8 (texture memory: the levels' sizes and the download
  address), 9 (the triangle's equations, subpixel correction).
- **[V2SPEC]** 3dfx Interactive. *Voodoo2 Graphics High Performance Graphics
  Engine for 3D Game Acceleration*, Revision 1.16, December 1, 1999
  (`voodoo2.pdf` from http://www.o3one.org/hwdocs/video/voodoo2.pdf, 132
  pages, PDF SHA-256
  `21a9a74e3095ff3b23bc7d93ef73a4ee5f999196a922518d1f8e52489de604f8`;
  cpmfile `3dfx-voodoo2-spec`). The same sections for the Voodoo2
  (src/isa/voodoo/gen/voodoo2.lisp, model/voodoo2.lisp): its second TMU,
  the clamp bit (5.17), fogMode bits 6-7 (5.18), triangle setup (5.69-5.85),
  the 6-bit tile count (5.53), the performance figures of section 2.

- **[VDGAPS]** *Open gaps, not sources*: figures src/isa/voodoo uses
  with no source yet. The cost of one register write (cost.lisp `:state`:
  1 graphics clock, one FIFO entry) is neither in [SST1] nor in [V2SPEC]
  and was not measured (no card on the build server). To close: measure
  on a card, or find a 3dfx figure.

### Nintendo 64 (src/sys/n64, src/isa/mips models vr4300 and rsp, src/isa/rdp)

- **[AETHER64]** Aether64, an N64 emulator in C23, local checkout
  `~/aether64` on the build machine, commit
  `ace421b1979b73f6b2516aca4c6796e4bbddd6b0` (2026-12-03). The checkout
  has no licence file; its author gave the maintainer permission to use
  its code in full (2026-12-03), so its behaviour model is translated
  into the Lisp, not only read for facts: the VR4300 interpreter, COP0,
  TLB, COP1 and caches (src/cpu), the RSP's scalar and vector units
  (src/rsp: rsp_core.c, rsp_vu.c), the RDP's command decoder, rasteriser,
  TMEM and pixel pipeline (src/rdp: rdp.c, rdp_raster.c, rdp_tmem.c, and
  rdp_render.c's tail; src/isa/rdp, whose tests take the expectations of
  its tests/test_rdp.c, some of them console measurements with the
  snapper64 test ROMs that Aether64 reports), the
  memory map and the RCP's interfaces, the PIF and the boot (src/memory,
  src/interfaces, src/core). Its recompilers, its Vulkan RDP, its
  frontend and its texture packs are not used. Each file that translates
  it names the source file.
- **[N64BREW]** N64brew wiki, https://n64brew.dev/wiki/ (the pages
  "Memory map", "Reality Signal Processor", "Reality Display Processor",
  "Reality Display Processor/Pipeline" (read 2026-12-04: it names the
  copy pipeline's random alpha threshold and the perspective divide, not
  how the chip makes them), "Peripheral Interface", "Serial Interface", "PIF-NUS", "Joybus
  Protocol", "Video Interface", "Audio Interface", "MIPS Interface",
  "RDRAM", "VR4300"). *Not pinned (a wiki; read 2026-12).*
- **[RSPRUIN]** rsp-ruination, "N64 RSP Torture test": an RSP emulated
  on the N64's CPU, compared with the real RSP (its README). No upstream
  URL recorded in the copy; local copy
  `/tank/n64/tests/sources/rsp-ruination` on the build machine, commit
  `511b8385f922591b976122beeb95a210590d707e`. No licence file: read for
  facts only. Its rsp_rom.h lists the RSP's reciprocal and inverse
  square root ROMs, which its model checks against the hardware; tests/isa/mips/rsp.lisp
  checks the tables built from their formula against it (all 512
  entries of each agree; its inverse square root index is
  `index | ((lshift & 1) << 8)`, [AETHER64]'s `(index & 0x1FE) | (shift &
  1)`, the same entries in another order).
- **[N64SYSTEMTEST]** n64-systemtest (lemmy-64, MIT licence), the fork
  https://github.com/hacktarux/nemu64-test, commit
  `f9246a8b27659fd9d920f94ccce9b7fa216564c5` (2026-11-16); local copy
  `/tank/n64/tests/sources/nemu64-test` on the build machine. Its ROM
  (`/tank/n64/tests/n64-systemtest.z64`, local only) runs its tests on
  the console and prints each failure; its sources give the behaviour
  each test expects, measured on hardware: the COP0 and COP2 decoding
  (src/tests/exception_instructions/reserved.rs, cop_unusable), the
  partial-word stores (rdram), the narrow stores to the RCP's memories
  and registers (pif_memory, sp_memory, cart_memory/write.rs,
  mi/repeat.rs), the caches (cop0). Read for facts; no code taken.
- **[VR4300UM]** NEC, *VR4300, VR4305, VR4310 64-Bit Microprocessor
  User's Manual*, document U10504EJ7V0UM00 (7th edition). The pipeline,
  COP0, the TLB, exceptions, the FPU and its unimplemented operations,
  the caches. *(unverified: the edition is from memory.)*

### Motorola 680x0 (src/isa/m68k: the 68000 to the 68060, the CPU32, the SCC68070)

- **[BINUTILS]** (above) also gives `opcodes/m68k-opc.c` (with
  `include/opcode/m68k.h`), the 680x0 opcode table: every encoding in
  src/isa/m68k/gen/opcodes.lisp (tools/m68kgen) and each one's processors
  (binutils' `m68000` ... `m68060`, `cpu32`, `m68881`, `m68851`). Its
  operand strings give the effective address categories of each operand.
- **[M68000PM]** Motorola. *M68000 Family Programmer's Reference Manual*,
  M68000PM/AD REV. 1 (1992). The instructions (chapter 4, the supervisor
  ones in 6, the FPU's in 5, the MMU's in 6), the condition codes (3),
  the addressing modes (2), exception processing and the frames (B).
  *(unverified: read from memory, not from a copy at hand; each fact
  so marked in the files.)*
- **[MC68000UM]** Motorola. *M68000 8-/16-/32-Bit Microprocessors User's
  Manual*, M68000UM/AD REV. 9 (1993): the 68000's, 68008's and 68010's
  exception processing and frames. *(unverified, as above.)*
- **[MC68020UM]** Motorola. *MC68020 32-Bit Microprocessor User's Manual*,
  MC68020UM/AD REV. 2 (1992): the full extension word, the frames
  (formats 0, 1, 2, 9, A, B), the coprocessor interface. *(unverified.)*
- **[MC68030UM]** Motorola. *MC68030 Enhanced 32-Bit Microprocessor
  User's Manual*, MC68030UM/AD REV. 2 (1990): the PMMU, the frames.
  *(unverified.)*
- **[MC68040UM]** Motorola. *M68040 User's Manual*, M68040UM/AD REV. 1
  (1992): the 68040, 68LC040 and 68EC040; the MMU, the access error frame
  (format 7), the FPU subset and its unimplemented instructions.
  *(unverified.)*
- **[MC68060UM]** Motorola. *M68060 User's Manual*, M68060UM/AD REV. 1
  (1994): the 68060, 68LC060, 68EC060; the unimplemented integer
  instructions (vector 61), the access error frame (format 4, FSLW).
  *(unverified.)*
- **[CPU32RM]** Motorola. *CPU32 Central Processor Unit Reference Manual*,
  CPU32RM/AD REV. 1 (1990): the CPU32's instructions (TBL, LPSTOP, BGND),
  frames (format C). *(unverified.)*
- **[MC68881UM]** Motorola. *MC68881/MC68882 Floating-Point Coprocessor
  User's Manual*, MC68881UM/AD REV. 2 (1989). *(unverified.)*
- **[MC68851UM]** Motorola. *MC68851 Paged Memory Management Unit User's
  Manual*, MC68851UM/AD REV. 1 (1988). *(unverified.)*
- **[SCC68070UM]** Philips. *SCC68070 User Manual*, part 1 (1991): the
  SCC68070, a 68000-compatible core. Not at hand: its frames are taken as
  the 68000's, *(unverified)*.
- **[MUSASHI]** Karl Stenerud. *Musashi*, version 3.32, a 680x0 emulator in
  C, MIT license, https://github.com/kstenerud/Musashi, commit
  `313ebf1bd9f4d0d93341eb5ce21fd8a119e9dbdd` with xpos's
  `tools/emu/musashi.patch` (the checkout in ~/xpos/work/obj/emu/musashi).
  Read as a reference and a cross-check; src/isa/m68k/bcd.lisp ports its
  decimal adjust (ABCD, SBCD, NBCD) for digits that are not decimal, with
  its copyright and license lines. Its byte order for PACK and UNPK with
  -(An) differs from the description's (bcd.lisp).
- **[FPSP040]** Motorola. *M68040 Software Package* (FPSP), Copyright
  1990-1994 Motorola Inc., files dated 1991 (`round.sa 3.4 7/29/91`,
  `x_ovfl.sa 3.5 7/1/91`), as distributed in Linux 7.3.0-rc5
  `arch/m68k/fpsp040` (the checkout in
  /archive/menix/src/alpha-ports/os/src/kernel). Motorola's own emulation of
  what the 68040's FPU leaves out: the rounding to single and double
  precision with their exponent ranges (`round.S` denorm, `sgl_thresh`
  $3F81, `dbl_thresh` $3C01; `util.S` ovf_res), the unimplemented
  instructions and data types, the frames of FSAVE.
- **[IFPSP060]** Motorola. *M68060 Software Package* (FPSP, ISP), Copyright
  1993-1996 Motorola Inc., in the same Linux tree, `arch/m68k/ifpsp060`
  (`fpsp.sa`, `isp.sa`, `fplsp.doc`): the 68060's unimplemented
  floating-point and integer instructions and their exception frames.
- **[LINUX-M68K-TRAPS]** Linux 7.3.0-rc5, `arch/m68k/include/asm/traps.h`
  and `arch/m68k/kernel/traps.c` (the tree of [FPSP040]): the 68040's
  SSW bits (ATC_040 $400, RW_040 $100, TM_040 7) and the 68060's FSLW
  bits (MMU060_PF $200, _SP $100, _WP $80, _IO $8000, RW 24-23) that the
  kernel's access error handlers read. src/isa/m68k/mmu.lisp's faults.
- **[LINUX-M68K-SIGNAL]** Linux 7.3.0-rc5, `arch/m68k/kernel/signal.c`
  (the tree of [FPSP040]): the FSAVE frames Linux accepts, by FPU: 68881
  version $1F, idle $18 and busy $B4 bytes; 68882 idle $38 and busy $D4;
  68040 version $41, $00 $28 $60; 68060 the frame type in byte 2 ($00
  null, $60 idle, $E0 exception); bit 27 of a 6888x frame's last long
  (set: no exception pending). src/isa/m68k/fpu.lisp's frames.
- **[MPFR]** The GNU MPFR library, version 4.2.2 (`/usr/local`, FreeBSD
  package), https://www.mpfr.org: correctly rounded arbitrary precision.
  tests/core/extdiff.c takes the 680x0 extended format's reference values
  from it.
- **[QEMU-M68K]** QEMU, version 11.1.90, commit
  `6883fb508cb7a93e2e7b44c0582bfd9fc2196d4d` (~/QEMU): `target/m68k`
  (cpu.c sets `floatx80_pseudo_denormal_valid` and
  `floatx80_default_inf_int_bit_is_zero` for the 680x0) and
  `fpu/softfloat-parts.c.inc` (canonicalize: exponent 0 with the integer
  bit 1 is a normal number of the 680x0's extended format). A cross-check
  of the format's rules, not the source of the description.

### The 6502 family (src/isa/m6502)

- **[MCS6500]** MOS Technology, Inc. *MCS6500 Microcomputer Family
  Programming Manual*, publication 6500-50A, January 1976. The registers,
  the flags, every documented instruction and mode (appendix A, B), the
  decimal mode, the interrupts and BRK, the stack, JMP ($xxFF).
- **[64DOC]** J. West, M. Mäkelä. *Documentation for the NMOS 65xx/85xx
  Instruction Set* ("64doc"), the text of 1994-06-03 *(unverified: the
  date is from memory)*. Each instruction's cycles and bus addresses on
  the NMOS core, the dummy reads and writes, the branch timing, the
  interrupt poll and the NMI hijack.
- **[NMOS-NMS]** groepaz. *No More Secrets: NMOS 6510 Unintended Opcodes*,
  version 0.99, 2024-12-24 *(unverified: the version is from memory)*.
  The undocumented opcodes, their flags, the unstable ones (ANE, LXA,
  SHA, SHX, SHY, TAS) and their "magic" constant, the JAMs.
- **[DECIMAL]** B. Clark. *Decimal Mode*, 6502.org tutorial,
  http://www.6502.org/tutorials/decimal_mode.html, revision of 2004
  *(unverified: the revision is from memory)*. The decimal ADC and SBC
  of each core as sequences (appendix A: seq. 1, 2 for N, V on the 6502,
  3 for its SBC, 4 for the 65C02's), N, V and Z per core.
- **[MOS6510]** MOS Technology. *6510 Microprocessor with I/O* data sheet
  *(unverified: the revision is from memory)*. The on-chip port P0-P5 at
  $0000 (direction) and $0001 (data).
- **[MOS6507]** MOS Technology. *MCS6500 Microprocessors* data sheet (the
  6502-6507 family) *(unverified: the revision is from memory)*. The
  6507's 13 address lines and its missing IRQ and NMI pins.
- **[MOS8502]** Commodore Semiconductor Group. *8502 Microprocessor with
  I/O* data sheet *(unverified: the revision is from memory)*. The
  7-bit port of the C128's CPU.
- **[NESDEV]** NESdev wiki, https://www.nesdev.org/wiki/ (the pages
  "CPU", "CPU unofficial opcodes", "CPU interrupts"). *Not pinned (a wiki;
  read 2026-12).* The 2A03 and 2A07: the NMOS core without decimal mode.
- **[W65C02S]** The Western Design Center, Inc. *W65C02S 8-bit
  Microprocessor* data sheet *(unverified: the revision is from memory)*.
  The 65C02's instructions and modes (table 5-2), its cycles and bus
  (table 5-7), WAI and STP, the decimal mode's extra cycle.
- **[R65C02]** Rockwell International. *R65C00/21 and R65C29
  Microprocessors* data sheet *(unverified: the revision is from
  memory)*. RMB, SMB, BBR, BBS.
- **[W65C816S]** The Western Design Center, Inc. *W65C816S 8/16-bit
  Microprocessor* data sheet *(unverified: the revision is from memory)*.
- **[HUC6280]** Hudson Soft. *HuC6280 CMOS 8-bit Microprocessor Hardware
  Manual* *(unverified: the edition is from memory)*.
- **[SST65X02]** T. Harte et al. *SingleStepTests/65x02*,
  https://github.com/SingleStepTests/65x02, commit
  `2f6980a2d95757486c7bee24355c360e40e2a224`, MIT licence. 10000 random
  single instructions per opcode for the sets 6502, nes6502, wdc65c02,
  rockwell65c02 and synertek65c02: the state and memory before and after
  and every bus cycle. Fetched through cpmfile.json (`sst-65x02`); the
  tests m6502_sst_* sample it (tests/isa/m6502/sst.c). Facts the data
  gives and no data sheet does (the 65C02's bus addresses of its dummy
  cycles, the ANE and LXA constant $EE) cite it.
- **[SST65816]** T. Harte et al. *SingleStepTests/65816*,
  https://github.com/SingleStepTests/65816, commit
  `307c63f5673c8c6b861c52f71ddb89212a227480`, MIT licence. The same for
  the 65C816, emulation and native mode (`sst-65816`).

### Hitachi/Renesas SuperH (src/isa/sh: the SH-1, SH-2, SH-3, SH-4)

- **[BINUTILS]** (above) also gives `opcodes/sh-opc.h`, the SuperH opcode
  table (GPL-3.0-or-later): every encoding in src/isa/sh/gen/opcodes.lisp
  (tools/shgen, which includes the table as it is) and the architecture
  sets that have it (binutils' `arch_sh1` ... `arch_sh4`, joined by
  `SH_MERGE_ARCH_SET_VALID`). The decoding authority of the description.
- **[SH1SH2PM]** Hitachi. *SH-1/SH-2 Programming Manual* (the SH7000 and
  SH7600 series), ADE-602-063 (1st edition, 1996), also published as
  Renesas *SH-1/SH-2/SH-DSP Software Manual* REJ09B0171. The instructions
  and their operation (chapter 6), the instruction codes, SR, exception
  processing (vector table, stack frame of SR and PC), the DIV1 examples.
  *(unverified: not at hand; the document numbers and chapters are from
  memory, each fact so marked in the files.)*
- **[SH3SM]** Hitachi. *SH-3/SH-3E/SH3-DSP Programming Manual*,
  ADE-602-096 (1998), Renesas REJ09B0317. The banked registers, SSR/SPC,
  EXPEVT/INTEVT/TRA, the VBR offsets. *(unverified.)*
- **[SH4SM]** Renesas. *SH-4 Software Manual*, REJ09B0318-0600 (Rev. 6.00,
  2006). The SH-4's instructions (chapter 9), the FPU and FPSCR (6), the
  MMU, UTLB and store queues (3), the exception codes and SPC rules (5),
  the operand cache and its RAM mode (4). *(unverified.)*
- **[MAME]** (below, the same commit `9827254c29b32cbb3bfc7b34e7f362354d3ee318`,
  2026-11-18) also gives `src/devices/cpu/sh`: `sh.cpp` (the common
  interpreter, BSD-3-Clause, David Haywood), `sh2.cpp`, `sh7604.cpp`,
  `sh7032.cpp` (BSD-3-Clause, Juergen Buchmueller, R. Belmont, Angelo
  Salese), `sh4.cpp`, `sh4comn.cpp`, `sh3comn.cpp` (BSD-3-Clause, R.
  Belmont) and `sh4fpu.cpp` (MIT, Stefanos Kornilios Mitsis Poiitidis, R.
  Belmont). Its behaviour is described again in Lisp where the manuals
  are not at hand: MAC.W and MAC.L saturation, DIV1, the address masks of
  the SH7604 and SH7032, the RTE and LDC.L SR order, the SH-4's exception
  codes, the CCN register addresses of the SH-3 and SH-4, the store queue
  flush (PREFM). src/isa/sh/fpu.lisp translates `sh4fpu.cpp`'s FIPR, FTRV,
  FSCA and FSRRA bit for bit (its tables included) under its MIT license,
  with its copyright lines. Its cycle comments are the cost model's.

### File formats and algorithms

- **[ECMA119]** Ecma International. *ECMA-119, Volume and File Structure of
  CDROM for Information Interchange* (= ISO 9660). Disc images, directory
  records, multi-extent files (src/lib/iso.lisp). *Edition not pinned.*
- **[JOLIET]** Microsoft Corporation. *Joliet Specification: CD-ROM
  Recording Spec ISO 9660:1988 Extensions for Unicode*, version 1, 1995
  *(unverified: from memory)*: a supplementary volume descriptor whose
  escape sequence is "%/@", "%/C" or "%/E" holds a directory tree with
  UCS-2 big-endian names (src/lib/iso.lisp); a PS3 disc image read here
  has one, with names its primary tree cannot hold.
- **[ECMA130]** Ecma International. *ECMA-130, Data interchange on read-only
  120 mm optical data disks (CD-ROM)*, 2nd edition, June 1996. The 2352-byte
  raw sector (sync, header, the Mode 2 subheader before 2048 bytes of user
  data) of a PS1 disc's data track (tests/isa/mips/psexe.c).
- **[ELF]** *System V Application Binary Interface*, ELF generic ABI (gABI).
  Headers, program headers, TLS (src/lib/elf.lisp). *Edition not pinned.*
- **[RFC1950]** P. Deutsch, J-L. Gailly. *ZLIB Compressed Data Format
  Specification version 3.3*. RFC 1950, 1996.
- **[RFC1951]** P. Deutsch. *DEFLATE Compressed Data Format Specification
  version 1.3*. RFC 1951, 1996. Compressed SELF segments (src/lib/inflate.lisp).
- **[FIPS197]** NIST. *Advanced Encryption Standard (AES)*. FIPS PUB 197.
  SELF and disc sector decryption (src/lib/aes.lisp).
- **[FIPS180]** NIST. *Secure Hash Standard (SHS)*. FIPS PUB 180-4, 2015.
  SHA-1 for NIDs (src/lib/sha1.lisp).
- **[MORTON66]** G. M. Morton. *A computer oriented geodetic data base and a
  new technique in file sequencing*. Technical report, IBM Ltd., Ottawa, 1966.
  Z-order (Morton) layout of swizzled RSX textures and surfaces.

## Papers (methods)

- **[BURS88]** E. Pelegrí-Llopart, S. L. Graham. Optimal code generation for
  expression trees: an application BURS theory. *Proc. 15th ACM
  SIGPLAN-SIGACT Symposium on Principles of Programming Languages (POPL '88)*,
  pp. 294–308, 1988. doi:10.1145/73560.73586. Bottom-up rewrite tiling with
  costs: src/isel/tile.lisp.
- **[AGT89]** A. V. Aho, M. Ganapathi, S. W. K. Tjiang. Code generation using
  tree matching and dynamic programming. *ACM Transactions on Programming
  Languages and Systems* 11(4):491–516, 1989. doi:10.1145/69558.75700.
  Dynamic-programming covering (src/isel/tile.lisp `cover`).
- **[IBURG92]** C. W. Fraser, D. R. Hanson, T. A. Proebsting. Engineering a
  simple, efficient code-generator generator. *ACM Letters on Programming
  Languages and Systems* 1(3):213–226, 1992. doi:10.1145/151640.151642.
  Generating selectors from a tile grammar with costs.
- **[DR10]** J. Dias, N. Ramsey. Automatically generating instruction
  selectors using declarative machine descriptions. *Proc. 37th ACM
  SIGPLAN-SIGACT Symposium on Principles of Programming Languages (POPL '10)*,
  pp. 403–416, 2010. doi:10.1145/1706299.1706346. The closest prior work to
  xspe's approach: selectors derived from semantics of both machines
  (src/isel, docs/isel.md).
- **[SLED97]** N. Ramsey, M. F. Fernández. Specifying representations of
  machine instructions. *ACM Transactions on Programming Languages and
  Systems* 19(3):492–524, 1997. doi:10.1145/256167.256225. Encoders and
  decoders from declarative encodings (src/core/isa.lisp, src/isa/x86/enc.lisp).
- **[KING76]** J. C. King. Symbolic execution and program testing.
  *Communications of the ACM* 19(7):385–394, 1976.
  doi:10.1145/360248.360252. src/isel/symexec.lisp.
- **[MASS87]** H. Massalin. Superoptimizer: a look at the smallest program.
  *Proc. 2nd International Conference on Architectural Support for
  Programming Languages and Operating Systems (ASPLOS II)*, pp. 122–126,
  1987. doi:10.1145/36206.36194. Checking candidate code on random inputs
  (`verify-spu`, `verify-ppu`).
- **[DENALI02]** R. Joshi, G. Nelson, K. Randall. Denali: a goal-directed
  superoptimizer. *Proc. ACM SIGPLAN 2002 Conference on Programming Language
  Design and Implementation (PLDI '02)*, pp. 304–314, 2002.
  doi:10.1145/512529.512566 (also *ACM SIGPLAN Notices* 37(5),
  doi:10.1145/543552.512566). Equality axioms (rewrites) that let a matcher
  see equal values: `defrewrite`.
- **[BA06]** S. Bansal, A. Aiken. Automatic generation of peephole
  superoptimizers. *Proc. 12th International Conference on Architectural
  Support for Programming Languages and Operating Systems (ASPLOS XII)*,
  pp. 394–403, 2006. doi:10.1145/1168857.1168906. Equivalence-checked
  rewrite rules, guest-to-host translation by learned rules.
- **[HD13]** H. S. Warren, Jr. *Hacker's Delight*, 2nd edition.
  Addison-Wesley, 2013. ISBN 978-0-321-84268-8. Section 2-13, "Overflow
  Detection": the signed overflow of a sum or a difference from the signs of
  the operands and the result (the rewrites `add-overflow-signs` and
  `add-overflow-sub` of src/isel/tile.lisp).
- **[FNV]** G. Fowler, L. C. Noll, K.-P. Vo, D. Eastlake. The FNV
  Non-Cryptographic Hash Algorithm. IETF Internet-Draft
  draft-eastlake-fnv *(revision unverified)*. FNV-1a 64 (offset basis
  0xCBF29CE484222325, prime 0x100000001B3), applied to 64-bit words: the
  Vita's `--state-hash` (src/sys/vita/main.lisp).
- **[QEMU05]** F. Bellard. QEMU, a fast and portable dynamic translator.
  *Proc. USENIX Annual Technical Conference, FREENIX Track*, 2005. Block-based
  dynamic binary translation with a code cache (src/rec).
- **[RVSDG20]** N. Reissmann, J. C. Meyer, H. Bahmann, M. Själander. RVSDG:
  an intermediate representation for optimizing compilers. *ACM Transactions
  on Embedded Computing Systems* 19(6):1–28, 2020. doi:10.1145/3391902. The
  generated recompiler's region graph (docs/meta.md).
- **[STOKE13]** E. Schkufza, R. Sharma, A. Aiken. Stochastic
  superoptimization. *Proc. 18th International Conference on Architectural
  Support for Programming Languages and Operating Systems (ASPLOS '13)*,
  pp. 305–316, 2013. doi:10.1145/2451116.2451150. MCMC over host programs
  (docs/meta.md).
- **[EGG21]** M. Willsey, C. Nandi, Y. R. Wang, O. Flatt, Z. Tatlock,
  P. Panchekha. egg: fast and extensible equality saturation. *Proceedings
  of the ACM on Programming Languages* 5(POPL):1–29, 2021.
  doi:10.1145/3434304. E-graphs and saturation (docs/meta.md).
- **[TATE09]** R. Tate, M. Stepp, Z. Tatlock, S. Lerner. Equality
  saturation: a new approach to optimization. *Proc. 36th ACM
  SIGPLAN-SIGACT Symposium on Principles of Programming Languages (POPL '09)*,
  pp. 264–276, 2009. doi:10.1145/1480881.1480915. Equality saturation
  (docs/meta.md).
- **[SKETCH06]** A. Solar-Lezama, L. Tancau, R. Bodik, S. Seshia,
  V. Saraswat. Combinatorial sketching for finite programs. *Proc. 12th
  International Conference on Architectural Support for Programming Languages
  and Operating Systems (ASPLOS XII)*, pp. 404–415, 2006.
  doi:10.1145/1168857.1168907. CEGIS: holes solved against counterexamples
  (docs/meta.md).
- **[GJTV11]** S. Gulwani, S. Jha, A. Tiwari, R. Venkatesan. Synthesis of
  loop-free programs. *Proc. 32nd ACM SIGPLAN Conference on Programming
  Language Design and Implementation (PLDI '11)*, pp. 62–73, 2011.
  doi:10.1145/1993498.1993506. Synthesis from a library of components (the
  host catalogue) (docs/meta.md).
- **[SOUPER17]** R. Sasnauskas, Y. Chen, P. Collingbourne, J. Ketema,
  G. Lup, J. Taneja, J. Regehr. Souper: a synthesizing superoptimizer.
  arXiv:1711.04422v2, 2017. doi:10.48550/arXiv.1711.04422 (DataCite; no
  Crossref record). Solver-proved, costed, cached integer rules
  (docs/meta.md).
- **[GRASP99]** J. P. Marques-Silva, K. A. Sakallah. GRASP: a search
  algorithm for propositional satisfiability. *IEEE Transactions on
  Computers* 48(5):506–521, 1999. doi:10.1109/12.769433. Conflict-driven
  clause learning (tools/ctil/src/sat.c).
- **[CHAFF01]** M. W. Moskewicz, C. F. Madigan, Y. Zhao, L. Zhang, S. Malik.
  Chaff: engineering an efficient SAT solver. *Proc. 38th Design Automation
  Conference (DAC '01)*, pp. 530–535, 2001. doi:10.1145/378239.379017. Two
  watched literals, VSIDS (tools/ctil/src/sat.c).
- **[BOLDO08]** S. Boldo, G. Melquiond. Emulation of FMA and correctly
  rounded sums: proved algorithms using rounding to odd. *IEEE Transactions
  on Computers* 57(4):462–471, 2008. doi:10.1109/TC.2007.70819. Rounding to
  odd at two or more extra bits makes a second rounding exact: the PowerPC
  single-precision instructions on double operands (src/isa/ppc/fpu.lisp
  `fp-round-op`) and vrsqrtefp (vmx.lisp).
- **[BLINN95]** J. Blinn. "Three Wrongs Make a Right", *IEEE Computer
  Graphics and Applications* 15(6), November 1995, pp. 90-93,
  https://doi.org/10.1109/38.469523. The exact 8-bit product x y / 255
  rounded to nearest as integer steps: i = x y + 128, (i + (i >> 8)) >> 8.
  The ideal N64-style products of tests/isa/voodoo/combine.lisp, in a form
  the prover (src/isel/prove.lisp) bit-blasts.
- **[TSEITIN70]** G. S. Tseitin. On the complexity of derivation in
  propositional calculus. *Studies in Constructive Mathematics and
  Mathematical Logic, Part 2*, pp. 115–125, 1970.
  doi:10.1007/978-1-4899-5327-8_25. The clauses of an AND gate
  (tools/ctil/src/sat.c).
- **[ERH94]** Ana M. Erosa and Laurie J. Hendren. "Taming Control Flow: A
  Structured Approach to Eliminating Goto Statements", Proceedings of the
  1994 International Conference on Computer Languages (ICCL '94), IEEE
  (pages and DOI *(unverified)*); read at
  http://citeseerx.ist.psu.edu/viewdoc/download?doi=10.1.1.42.1485&rep=rep1&type=pdf,
  the link [SHADPS4]'s `src/shader_recompiler/frontend/structured_control_flow.cpp`
  (lines 282-284, after yuzu's) gives for its structurizer. Goto elimination
  by moving a goto outward/inward until it is a sibling of its label, then
  replacing it by a conditional or a loop. src/isel/gcnspvt.lisp
  ("structured control flow": the forms a compiler emits, without the
  movements).

## Projects read as facts references

These are read for facts only (encodings, numbers, observed behaviour); their
code is never translated or copied. Cite the file and the commit.

- **[VITA3K]** Vita3K, https://github.com/Vita3K/Vita3K, GPL-2.0-or-later,
  commit `f68b6ee` for the shader facts (src/isa/usse, above):
  read for facts only, through [SCARLETNX], whose image.c follows its
  `vita3k/modules` relocation and import stub handling (the stub that the
  loader fills with MOVW, MOVT and BX R12) and whose GXM and USSE parts are
  ported from it. Nothing of it is in src/sys/vita. The PS Vita GPU's facts
  (src/isa/gxm: the swizzled and tiled layouts, the levels' and cube faces'
  places, SceGxmTexture's control words, the GXP header and parameters) come
  through [SCARLETNX]'s src/vita/gpu at commit
  `9ef32632dafe236dc06939e93b9ac1e3a4e366fd` (2026-11-29: gxm.h, gxp.h,
  texture.h, render.c, swizzle.glsl), which cites Vita3K at commit f68b6ee
  (*unverified* here: Vita3K itself was not read); its src/vita/hle/gxm.c
  for SceGxm's answers (src/sys/vita/hle/gxm.lisp, written again in Lisp).

- **[GCCINT11]** Free Software Foundation. *GNU Compiler Collection (GCC)
  Internals*, for GCC 11.1.0, section 18.15 "Condition Code Status" with
  18.15.1 "Representation of condition codes using (cc0)" and 18.15.2
  "Representation of condition codes using registers",
  https://gcc.gnu.org/onlinedocs/gcc-11.1.0/gccint/Condition-Code.html.
  The last release whose manual documents cc0: the implicit condition code
  ("all instructions can have an implicit clobber of the condition codes";
  "In the past the definition and use were always adjacent") and its
  replacement, condition codes in registers of a `MODE_CC` mode chosen per
  comparison by `SELECT_CC_MODE`. docs/norm.md, topic 2 (flags as
  registers).
- **[GCCCC0]** Segher Boessenkool. "Remove CC0", GCC commit
  `bd1cd0d0e0fecc6ac8632c266591767392480746` (2021-05-04; read on the
  gcc-mirror/gcc GitHub mirror,
  https://github.com/gcc-mirror/gcc/commit/bd1cd0d0e0fecc6ac8632c266591767392480746),
  in GCC 12's development: "This removes CC0 and all directly related
  infrastructure"; `CC_STATUS`, `NOTICE_UPDATE_CC` and friends deleted and
  poisoned. docs/norm.md, topic 2.

- **[SHADPS4]** The shadPS4 project, https://github.com/shadps4-emu/shadPS4,
  commit `8317cf44e0ac0a8f2bcde36f369ede568a1bc5a1` (2026-11-29),
  GPL-2.0-or-later. A reference for facts and behaviour only, as [RPCS3] is
  for the PS3: no code is translated from it. Used for: the SELF header
  and segment table, the PS4 ELF extensions (program header and dynamic
  tags, `src/core/loader/elf.h`), module loading, NID strings and the
  library/module ids of imported symbols (`src/core/module.cpp`), the
  relocations the linker applies (`src/core/linker.cpp`); the libraries'
  NIDs, arguments and results (`src/core/libraries/`); the Liverpool's
  PM4 packets and registers (`src/video_core/amdgpu/`). Each use names
  its file (src/sys/orbis, src/sys/ps4).
- **[ANYPS5]** AnyPS5, https://github.com/boykopovar/AnyPS5, commit
  `189134728476d32ed72f674ff0b382446680982e` (2026-12-02), GPL-2.0-only:
  a relinker of PS5 executables and implementations of the PS5's system
  libraries, read for facts only, no code taken (src/sys/ps5, src/isa/rdna): the SELF container's two
  magics, its header and segment records (`tools/unwrap_self.py`), the
  Sony ELF program header and dynamic tags
  (`core/relinker/elfpatcher/include/elfpatcher/general/ElfConstants.hpp`),
  the PS5's libraries and their NIDs (`core/libs/prx`), and its view of
  the GPU's ISA as gfx1013 (`tools/gfx1013_isa_forms.txt`,
  `tools/isa_profiles.py`).
- **[RPCS3]** The RPCS3 project, https://github.com/RPCS3/rpcs3, commit
  `4421bdee3e4584e51d389183eb236b8090a1bcdf` (2026-11-29), GPL-2.0-only.
  Used for: the PS3 key tables (src/sys/ps3/loader/keys.lisp), the disc
  region table and its crypto (`rpcs3/Loader/ISO.cpp`), the Cell `fres` /
  `frsqrte` estimate tables, RSX method and format numbers, LV2 syscall
  numbers and error codes. The HLE's checks, error codes and structure
  layouts (paths below `rpcs3/Emu/Cell/`):
  * LV2's mmapper (src/sys/ps3/lv2/mmapper.lisp): syscalls 329-337
    (`lv2/sys_mmapper.cpp`), where areas are searched
    (`rpcs3/Emu/Memory/vm.cpp`, `_find_map`), the IPC key rules
    (`lv2/sys_sync.h`, `lv2_obj::create`), sysPrxForUser's wrappers
    (`Modules/sys_mmapper_.cpp`);
  * cellFs's fsync and free space (src/sys/ps3/lv2/fs.lisp):
    `lv2/sys_fs.cpp` (`sys_fs_fsync`, `sys_fs_disk_free`, fcntl
    0xC0000002, the mount points' block sizes), `Modules/cellFs.cpp`;
  * cellGame's game data creation (src/sys/ps3/lv2/game.lisp):
    `Modules/cellGame.cpp` (`cellGameCreateGameData`,
    `cellGameContentPermit`), `Modules/cellGame.h`;
  * cellKb and cellMouse with nothing connected
    (src/sys/ps3/lv2/kbmouse.lisp): `Modules/cellKb.cpp`, `cellKb.h`,
    `Modules/cellMouse.cpp`, `cellMouse.h`, `Emu/Io/Keyboard.h`;
  * cellRtc (src/sys/ps3/lv2/rtc.lisp): `Modules/cellRtc.cpp`, `cellRtc.h`
    (the tick and its Unix epoch, `CellRtcDateTime`, the checks);
  * libnet and cellNetCtl with no network (src/sys/ps3/lv2/net.lisp):
    `Modules/sys_net_.cpp`, `sys_net_.h`, `Modules/cellNetCtl.cpp`,
    `cellNetCtl.h`;
  * sceNp and sceNpCommerce2 offline (src/sys/ps3/lv2/np.lisp):
    `Modules/sceNp.cpp`, `sceNp.h`, `Modules/sceNpCommerce2.cpp`,
    `sceNpCommerce2.h`;
  * sceNpTrophy's game info and unlock state (src/sys/ps3/lv2/trophy.lisp):
    `Modules/sceNpTrophy.cpp`, `sceNpTrophy.h`;
  * `cellGcmSetTileInfo` (src/sys/ps3/lv2/gcmsys.lisp): `Modules/cellGcmSys.cpp`;
  * the GCM user command and `cellGcmSetFlipImmediate`'s id check
    (src/isa/rsx/nv406e.lisp, src/sys/ps3/lv2/gcmsys.lisp):
    `rpcs3/Emu/RSX/rsx_methods.cpp` (`user_command`), `Modules/cellGcmSys.cpp`;
  * PS3 discs read by their Joliet tree (src/lib/iso.lisp):
    `rpcs3/Loader/ISO.cpp` (`iso_parse_file_system`).
  * cellSpurs (src/sys/ps3/lv2/spurs.lisp): `Modules/cellSpurs.h`,
    `Modules/cellSpurs.cpp`, `Modules/cellSpursSpu.cpp` (the instance and
    taskset layouts and checks, a task's info, its local store at start:
    the kernel context at 0x100, the taskset policy module's at 0x2700, its
    registers, the taskset system calls), `SPUThread.cpp` (an SPU thread's
    send_event and throw_event through its mailboxes, the event's source
    and data).
  * SPURS LF queues (src/sys/ps3/lv2/spurs.lisp): `Modules/cellSync.h`,
    `Modules/cellSync.cpp` (the CellSyncLFQueue layout, its checks and its
    initial state per direction; the version 1 push of the other
    directions: `_cellSyncLFQueueGetPushPointer`, `CompletePushPointer`),
    `Modules/cellSpurs.cpp` (an LF queue's errors as SPURS task errors,
    `SyncErrorToSpursError`). RPCS3 has nothing of SPURS queues
    (`cellSpursQueue*`): their layout and protocol (the counters and their
    open state, the waiter lists, which waiter the PPU signals) were
    measured by running a game task's own push code on queue states. RPCS3 leaves the ANY2ANY push and pop
    unimplemented; the ANY2ANY protocol the HLE follows (pointers, the
    waiter word and slots, which waiter a push signals) was measured
    instead, by running a game task's own libsync code (getting and
    completing a pop pointer) in an SPU interpreter on queue states, and
    checking 1627 pops and 472 waits against a model of the push.
  * `sys_spu_initialize` (src/sys/ps3/lv2/spu.lisp): `lv2/sys_spu.cpp`
    (at most 5 raw SPUs);
  * SPURS job chains (src/sys/ps3/lv2/spursjob.lisp): `Modules/cellSpurs.h`,
    `Modules/cellSpurs.cpp` (the job chain, its attribute and guard
    layouts, the command words, the checks and codes; RPCS3 has no job
    manager). What a job sees (its descriptor's header and DMA lists, its
    binary's entry at 0x10, its context's fields) was read from a game's
    job binaries and descriptors.
  * SPURS event flags (src/sys/ps3/lv2/spurs.lisp): `Modules/cellSpurs.h`,
    `Modules/cellSpurs.cpp` (the CellSpursEventFlag layout, its checks, the
    attach's queue and SPU port, a PPU waiter's mask, slot and pending
    receive, the events the SPU side leaves for it).

  The RSX programs (src/isa/rsx/vp.lisp, fp.lisp,
  src/isel/rsxspvt.lisp): the vertex program's word layout and opcodes
  (`rpcs3/Emu/RSX/Program/RSXVertexProgram.h`), its semantics, writeback and
  control flow (`VertexProgramDecompiler.cpp`,
  `GLSLInterpreter/VertexInterpreter.glsl`); the fragment program's word
  layout, opcodes, inputs and halfword swap (`RSXFragmentProgram.h`,
  `Assembler/FPOpcodes.h`, `Assembler/FPToCFG.cpp`), its semantics,
  precision clamps and hardware-test notes (`FragmentProgramDecompiler.cpp`),
  the R/H register aliasing (`Assembler/Passes/FP/RegisterDependencyPass.cpp`);
  the vertex outputs' meaning, output mask bits and user clip planes
  (`VK/VKVertexProgram.cpp`, `Program/GLSLCommon.cpp`, `rsx_decode.h`,
  `gcm_enums.h`). The area a clear covers, the scissor region
  (`rpcs3/Emu/RSX/VK/VKGSRender.cpp`, `VKGSRender::clear`), for
  NV4097_CLEAR_SURFACE in src/isa/rsx/nv4097.lisp. Where a texture's
  levels lie: a DXT texture without the LN bit is packed, its pitch
  register ignored, faces aligned to 128 bytes; with LN every level has
  the register's pitch (`rpcs3/Emu/RSX/Common/TextureUtils.cpp`,
  `get_subresources_layout_impl`), for src/isa/rsx/texture.lisp.
- **[PLAY]** Play!, https://github.com/jpd002/Play-, commit
  `1f27232772e484bfb79364b751b84f41f4c87481` (2026-10-24), BSD-2-Clause.
  An emulator whose PS2 kernel and IOP modules are HLE, read for that HLE's
  behaviour (src/sys/ps2): `Source/ee/PS2OS.cpp` (the syscalls, the
  interrupt dispatch, the custom syscall table at #x10000), `SIF.cpp`,
  `Source/SifDefs.h` (the SIF command protocol), `Source/iop/Iop_Cdvdfsv.cpp`,
  `Iop_FileIoHandler1000.cpp`, `Iop_Loadcore.cpp` (the RPC servers);
  `Iop_Timrman.cpp`, `Iop_Modload.cpp`, `Iop_Cdvdman.cpp`, `IopBios.cpp`
  (the IOP kernel's libraries, where [PS2SDK]'s reading is in doubt).
- **[PS2SDK]** ps2sdk, https://github.com/ps2dev/ps2sdk, commit
  `ed66925bd24ad521c3e5b2ccf94e968867a4e5a6` (AFL-2.0 / BSD): headers
  and sources read for facts: `ee/kernel/include/syscallnr.h` (syscall
  numbers), `sifcmd.h`, `sifdma.h`, `ee/kernel/src/sifcmd.c` (the EE's
  side of the command protocol), `iop/system/msifrpc/src/msifrpc.c` (the
  multi-threaded RPC's packets), `common/include/sifcmd-common.h`. For
  the IOP's kernel (src/sys/ps2/iop*.lisp), the reimplementations of the
  firmware's modules, read for their numbers, error codes and behaviour:
  `iop/kernel/include/irx.h`, `kerr.h`; `iop/system/loadcore/src/loadcore.c`;
  `iop/system/threadman/src/thbase.c`, `thsemap.c`, `thevent.c`,
  `thmsgbx.c`, `thcommon.c`, `thfpool.c`; `iop/system/intrman/src/intrman.c` (its
  exception handler: a line masked while its handler runs);
  `iop/system/sysmem/src/sysmem.c`; `iop/system/modload/src/modload.c`;
  `iop/system/dmacman/src/dmacman.c`; `iop/system/timrman/src/timrman.c`
  and `include/timrman.h` (the counters' table and clock rates);
  `iop/system/vblank/src/vblank.c`; `iop/cdvd/cdvdman/src/cdvdman.c`;
  `iop/sio/sio2man/src/sio2man.c` and `iop/sio/mx4sio_bd/src/sio2regs.h`
  (the SIO2's registers and sio2man's steps),
  `iop/memorycard/mcman/src/mcsio2.c` and `iop/input/padman/src/sio2Cmds.c`
  (how the card's and the pads' transfers are laid out); the
  headers of each library's exports under `iop/system/*/include`,
  `iop/security/secrman/include/secrman.h` and
  `iop/cdvd/cdvdman/include/cdvdman.h`.
- **[PS2AUTOTESTS]** ps2autotests,
  https://github.com/unknownbrackets/ps2autotests, commit
  `97469ffbed8631277b94e28d01dabd702aa97ef3` (2019-11-16), ISC. Test
  programs for the PS2 and the output a console printed for each (their
  `.expected` files), read for what the console gives (src/isa/mips/ee.lisp's
  SA; fpu.lisp's control registers, divider and multiply-add, eefloat.lisp's
  adder, each line cited where used, its cpu/ee_fpu outputs read as
  Amberlith's port carries them: https://github.com/scarletnx/amberlith, commit
  `9b92b3d9e6a59fac954a3d1198ba6efe454c805a`, `ps2/autotests/expected/cpu`).
- **[PS3AUTO]** RPCS3's PS3 autotests, https://github.com/RPCS3/ps3autotests,
  commit `b5cff063354cbfaa8027621f39561e4a2a1543dc` (2022-01-16). Expected
  outputs from real hardware (tests/sys/ps3/auto).
- **[UCAS-CFRONT]** ucas's cfront, https://github.com/scarletnx/ucas, commit
  `6371648fe1c6258e526a9ee7076be9fa1e2f7b3d` (GPL-3.0-or-later): its C preprocessor and
  lexer (`src/cf_pp.c`), its parser and type checker (`src/cf_parse.c`), their
  tables (`src/cfront.h`) and the buffers and interned names of `src/util.c`,
  ported as tools/xcc (`pp.c`, `parse.c`, `cc.h`, `util.c`).
- **[C23]** ISO/IEC 9899:2024, *Programming languages - C*, as its last public
  working draft N3220 (2024-02-22), https://www.open-std.org/jtc1/sc22/wg14/www/docs/n3220.pdf.
  6.3.1.3 (conversions of integers), 6.5.5 to 6.5.12 (the operators): what each
  instruction of the C bitcode does (src/isa/cbc), from memory of the text *(unverified)*.
- **[UCAS]** ucas, commit `526ad07c908c275242f399a13f96fa54166b101c`
  (2026-12-01): the x86-64, GT 1030, RTX 3060 Ti (ga104), Steam Deck
  (vangogh) and RTX 4090 cost tables, and the generic CPU and GPU models
  derived from them (src/isa/x86/cost, src/isa/spirv/cost, src/core/cost;
  tools/costgen): `src/x86data.c`, the prelude in `src/parse.c`,
  `src/model.c`, and `tests/{gt1030,ga104,vangogh,rtx4090}/results`. The
  tables' own sources are listed in ucas. Techniques reimplemented from it (docs/meta.md): the and-inverter
  graph and CDCL solver of `src/sat.c` (tools/ctil/src/sat.c), bit-blasting
  expressions into it from `src/nodesat.c` (src/isel/prove.lisp), CEGIS with
  holes from `src/cf_synth.c`, MCMC from `src/stoch.c`, saturation and
  extraction from `src/egraph.c`, fusion covering from `src/fuse.c`, float
  circuits from `src/fpsat.c`, block costs from `src/x86mca.c`.
- **[PSDEVWIKI]** PS3 Developer Wiki, https://www.psdevwiki.com/ps3/. Community
  documentation of PS3 formats and system software. *Pages and dates not
  pinned yet; cite the page and its revision when used.*
- **[ENVYTOOLS]** envytools / nouveau documentation of NVIDIA hardware
  (https://github.com/envytools/envytools), for the NV40-family 3D class the
  RSX derives from. *Commit not pinned yet.*

- **[XPS1EMU]** xps1emu, the PS1 emulator of the xpos project (its emulation
  core derived from psxe, https://github.com/allkern/psxe, by L. Alarcón,
  MIT), `src/bin/xps1emu/cpu.c` and `gte.c` at xpos commit
  `89713b2de6f94e28d82ccd916d6e63490983a03c` (2026-11-18). Not copied: the
  differential tests mips_gtediff and mips_cpudiff build them on the host
  from `XSPE_XPS1EMU_DIR` and compare the R3000A and GTE descriptions with
  them on random cases (tests/isa/mips/gtediff.c, cpudiff.c). Where it
  differs from [PSXSPX] (tests/isa/mips/cpudiff.c lists it), the
  description follows [PSXSPX]. Its GPU (`gpu.c`, `gpu_raster.c`,
  `gpu_defer.c`) is likewise built by tests/isa/psxgpu/rastdiff.c
  (psxgpu_rastdiff); its HLE BIOS (`hle.c`, after psx-spx and psxhlebios)
  and its machine (bus, timers, CD-ROM, video timing) were read for
  behaviour by src/sys/ps1 (no code taken; MIT, see its `LICENSE.psxe`),
  and the whole emulator built on the host gives the reference frames the
  PS1 machine's were compared with (src/sys/ps1/README.md, "State").
- **[OPTN64]** optn64, the author's N64 emulator (an i386 core in AT&T
  assembly with a DOS port), commit `75bdb30` (2026-11-29). Its 3dfx
  driver, `core/dos/voodoo.s`, `core/dos/voodoo.inc`, `core/dos/vd_kernel.s`
  and docs/platforms.md ("The 3dfx kernel"), is what a working driver for
  real cards does; read for facts only, nothing copied. The register
  offsets of voodoo.inc check the generated tables (tests/isa/voodoo,
  voodoo_regs); the PCI scan (vendor 121A, devices 0001 and 0002, BAR0 of
  16 MiB, initEnable at config 0x40), the reset and video set-up order,
  the 640x480 timings, the PLL writes through dacData and the 150 pages of
  fbiInit2 are src/isa/voodoo/host.lisp's and display.lisp's; its combiner search on four
  pseudo-random input sets (the guest combine matched by trial, fallbacks
  counted) is what src/isel/vd.lisp does with a proof instead. Its RDP
  mapping (docs/platforms.md "The 3dfx kernel", core/hle/raster.s,
  vd_kernel.s) is what src/isel/rdpvd.lisp's design follows, re-derived
  from src/isa/rdp: the primitive and environment colours in color0 and
  color1, the shade-free part of the combiner baked into the texture, a
  texture of one wrap period or the clamp range at a power of two up to
  256 texels with aspect up to 8:1, the 16-bit texel format chosen by
  content, a cache of uploaded textures, the blender as alphaMode's
  factors, the fog unit with the shade alpha, decal depth as a bias,
  depth fills when the colour image is the Z image, and the colour image
  read back before a TMEM load.
  Its loader `dos/o64.asm` (O64.COM, nasm Intel syntax) is taken, at the
  user's word (the author's own project), and translated to AT&T syntax as
  tools/dosload/dosload.S: the CPU and FPU checks, XMS, the demand paging
  and region table, rm_call, the clock, ring 3 with a TSS, the report.
  The file and console calls, X_MAPFILE of any file, mkdir and the exit
  port are this tree's (tools/dosload/README.md). The disk making of
  `dos/mkdisks.sh` and the 86Box driving of `dos/run86.py` are redone in
  tools/dosload/dos86.py; its `dos/86box.patch` (port 0xE9 to a file, the
  exit port 0xEA, the manager's screenshot/key/regs) is what the DOS tests
  need in 86Box.
- **[MAME]** MAME, https://github.com/mamedev/mame, BSD-3-Clause, commit
  `9827254c` (2026-11-18), `src/devices/video/voodoo.cpp` and
  `voodoo_render.cpp`. Read for facts only where [SST1] is silent or
  terse, nothing copied: the dither matrices and the 8-to-5/6-bit dither
  formulas, which it calls hardware-verified (raster.lisp, `vd-dither`);
  the start-and-step arithmetic of the iterated parameters from vertex A's
  pixel (`dx = x - (ax >> 4)`) and the subpixel adjustment (9.4); the
  W-float formula (`compute_wfloat`); the order of the combine's steps
  (sub, factor XOR #xFF then + 1, add, clamp, invert) and of the alpha
  blend's factors (each + 1, AONE 256).
- **[86BOX]** 86Box, https://github.com/86Box/86Box, GPL-2.0-or-later,
  commit `3434f88` (2026-11-29), `src/video/vid_voodoo*.c`. Read for facts
  only, to confirm [MAME]'s where they agree (the fog table's index and
  blend); nothing copied. The same tree, built with [OPTN64]'s
  `dos/86box.patch`, runs the DOS tests (tools/dosload/dos86.py): machine
  `alfredo` (Intel Classic/PCI, i486DX2-66), its `voodoo_2` card, and its
  SoftFloat x87 (`fpu_softfloat = 1`; the default x87 rounded a 64-bit
  FILD to 53 bits in tests/lower/x87.lisp case 4).
- **[PCI21]** PCI Special Interest Group. *PCI Local Bus Specification*,
  Revision 2.1, 1 June 1995. Section 3.7.4, the two configuration
  mechanisms (#1: the address dword at 0CF8h, the data at 0CFCh; #2: the
  key and function at 0CF8h, the bus at 0CFAh, the space at C000h-CFFFh)
  and how software finds which one a board has:
  tools/ctil/resolute/dos/vdpci.c. 86Box's `src/pci.c` [86BOX] implements
  the same ports.
- **[MSUN]** FreeBSD 15.1's libm (msun), `/usr/src/lib/msun/src/s_fmaf.c`
  (David Schultz, BSD-2-Clause): its method for a correctly rounded fmaf
  from double arithmetic (the half-way case decided by a sum toward zero),
  written again in tools/ctil/resolute/dos/dosrt.c for the i486. The
  host's 32-bit libm.a is not linked there: it uses SSE.
- **[FREEDOS]** FreeDOS 1.4, the "LiteUSB" image `FD14-LiteUSB.zip`
  (`FD14LITE.img`: kernel 2043, FreeCOM 0.86, HimemX 3.38), the DOS of the
  DOS tests; tools/dosload/dos86.py makes its boot disk from the zip,
  outside the tree. The loader's INT 21h and XMS calls are [OPTN64]'s,
  plus INT 21h 39h (mkdir) for the guest file system.
- **[LLVMMC]** LLVM 23.1.2, `llvm-mc --triple=riscv64 -show-encoding` (the
  FreeBSD package `llvm23`): the RV64 words that tests/isa/rv64/enc.lisp
  expects, an assembler written apart from riscv-opcodes. Likewise
  `--triple=mipsel -mcpu=mips1` and `--triple=mips64el -mcpu=r5900` for the
  MIPS words of tests/isa/mips/enc.lisp, enc1.lisp, gte.lisp and eeenc.lisp,
  apart from binutils (the R5900's MIPS III; movn/movz with `-mcpu=mips4`,
  which LLVM's r5900 does not enable). LLVM's r5900 has MIPS III but not the
  EE's own instructions: those are checked against [PCSX2]'s decode tables;
  its mips1 has no rfe, cfc2, ctc2, bc2f, bc2t: those are checked against
  [PSXSPX]'s encoding table. And LLVM 19.1.7, `llvm-mc -triple=i386 -x86-asm-syntax=intel
  -show-encoding` and `llvm-mc -disassemble -triple=i386` (the FreeBSD
  package `llvm19`): the IA-32 bytes of tests/isa/i386/enc.lisp, step.lisp
  and lower.lisp, apart from the SDM's tables that sdmgen reads.
  `--triple=mips -mcpu=mips3` gives the N64 RSP's scalar words of
  tests/isa/mips/rsp.lisp (the RSP's own vector words come from
  [AETHER64]'s tests/test_rsp.c).
  `--triple=mips64 -mcpu=mips3` (llvm-mc23) gives the VR4300's words of
  tests/isa/mips/vrenc.lisp (MIPS III big-endian, its FPU, COP0 and the
  TLB instructions).

## Measurements

- **[GT1030]** Costs and limits measured on, or reported by, the author's
  NVIDIA GT 1030: the gt1030 cost model ([UCAS]) and the device limits and
  format support from `vulkaninfo --json` at build time
  (`XSPE_VK_LIMITS=device`). Its driver 580 (FreeBSD) refuses a
  `vkAllocateMemory` of 256 MB from each memory type but type 7 (the
  device-local one, which gives 512 MB): `VK_ERROR_OUT_OF_DEVICE_MEMORY`,
  where 240 MB is given, although its heaps are
  2048 MB device-local, 18345 MB system and 246 MB device-local
  host-visible, and `maxMemoryAllocationSize` says 4292870144: a probe of
  each type in steps of 16 MB, 2026-12-03 (the split upload buffer of
  `tools/ctil/resolute/vulkan/present.c`).
- **[RTX4090]** Costs measured on an NVIDIA GeForce RTX 4090 (AD102, sm_89;
  driver 621.01, Windows 11, SM clock 2775 MHz) by ucas's GT 1030 corpus,
  2026-12-01: the rtx4090 cost model ([UCAS], `tests/rtx4090`).
- **[GA104]** Costs measured on an NVIDIA GeForce RTX 3060 Ti (GA104, sm_86;
  driver 620.70.06) by ucas's GT 1030 corpus, 2026-11-16: the ga104 cost
  model ([UCAS], `tests/ga104`).
- **[VANGOGH]** Costs measured on the Steam Deck's AMD Custom GPU 0932
  (VanGogh, gfx10.3 / RDNA2; RADV, Mesa 26.x) by ucas's GT 1030 corpus,
  2026-11-16, the mean of two runs: the vangogh cost model ([UCAS],
  `tests/vangogh`).
