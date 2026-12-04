# SPDX-License-Identifier: GPL-3.0-or-later
# The Nintendo 64: the VR4300 (src/isa/mips, model vr4300), the RCP's
# signal processor (the same ISA, model rsp) and display processor
# (src/isa/rdp); the hardware around them (src/sys/n64/files.cmake,
# README.md). Its guests run in their interpreters (the interp switch: no
# MIPS -> x86-64 recompiler yet; on an IA-32 host, XSPE_HOST=i386,
# -DXSPE_MACHINE_INTERP=OFF runs the VR4300 in recompiled blocks,
# src/rec/mipsi386.lisp); every CPU access goes through the N64's
# memory map with a physical address (the mips-bus switch,
# src/isa/mips/bus.lisp); the presenter (src/present) shows the VI's
# picture (present.lisp, show.lisp).
set(XSPE_GUESTS mips rdp)
set(XSPE_MIPS_MODELS vr4300 rsp)
# hle (the default): the boot ROM skipped, the cartridge's IPL3 run from
# DMEM; lle: also what only the boot ROM and test programs see, and --pif
# (src/sys/n64/README.md, "HLE and LLE"). The HLE has no area of its own.
set(XSPE_MACHINE_MODES hle lle)
set(XSPE_MACHINE_AREAS)
# switches: interpreted, the CPU's accesses through the memory map
set(XSPE_MACHINE_INTERP ON)
set(XSPE_MIPS_BUS ON)
# the binary only: the picture shown through the presenter, the entry
set(XSPE_MACHINE_MAIN ${CMAKE_CURRENT_LIST_DIR}/show.lisp ${CMAKE_CURRENT_LIST_DIR}/main.lisp)
