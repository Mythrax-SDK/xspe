# SPDX-License-Identifier: GPL-3.0-or-later
# The root counters of the PS1 and of the PS2's IOP (rcnt.lisp), which each
# machine instantiates (its XSPE_MACHINE_BASE).
list(APPEND XSPE_LISP
    ${CMAKE_CURRENT_LIST_DIR}/package.lisp
    ${CMAKE_CURRENT_LIST_DIR}/rcnt.lisp)
