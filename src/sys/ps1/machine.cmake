# SPDX-License-Identifier: GPL-3.0-or-later
# The PlayStation (PS1): the R3000A (src/isa/mips, model r3000a) and its
# GTE, the GPU (src/isa/psxgpu); the hardware around them
# (src/sys/ps1/files.cmake), the HLE BIOS (sys/ps1/bios). Its guests run
# in their interpreters (the interp switch: no MIPS -> x86-64 recompiler
# yet); every CPU access goes through the PS1's memory map (the mips-bus
# switch, src/isa/mips/bus.lisp); the presenter (src/present) draws its
# GPU's primitives and shows its display area (present.lisp).
set(XSPE_GUESTS mips psxgpu)
# high-level emulated only: its BIOS is HLE (cmake/switch.cmake)
set(XSPE_MACHINE_MODES hle)
# switches: interpreted, the CPU's accesses through the memory map
set(XSPE_MACHINE_INTERP ON)
set(XSPE_MIPS_BUS ON)
# the root counters, a bank of the shared description (src/dev/rcnt)
set(XSPE_MACHINE_BASE dev/rcnt)
set(XSPE_MACHINE_AREAS sys/ps1/bios)
set(XSPE_MACHINE_HLE_AREAS sys/ps1/bios)
# the binary only: the picture shown through the presenter, the entry
set(XSPE_MACHINE_MAIN ${CMAKE_CURRENT_LIST_DIR}/show.lisp ${CMAKE_CURRENT_LIST_DIR}/main.lisp)
