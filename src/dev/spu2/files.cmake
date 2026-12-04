# SPDX-License-Identifier: GPL-3.0-or-later
# The SPU2 (spu2.lisp): its registers, sound RAM, transfers and interrupt, which
# the PS2 maps for its IOP (its XSPE_MACHINE_BASE).
list(APPEND XSPE_LISP
    ${CMAKE_CURRENT_LIST_DIR}/package.lisp
    ${CMAKE_CURRENT_LIST_DIR}/spu2.lisp)
