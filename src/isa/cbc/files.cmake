# SPDX-License-Identifier: GPL-3.0-or-later
# The C bitcode (src/isa/cbc/README.md): the instruction set tools/xcc lowers C
# to. A guest so far: its state, its integer instructions, the executor and
# an assembler for tests. No host role: nothing emits it but tools/xcc.
list(APPEND XSPE_LISP
    ${CMAKE_CURRENT_LIST_DIR}/package.lisp
    ${CMAKE_CURRENT_LIST_DIR}/state.lisp
    ${CMAKE_CURRENT_LIST_DIR}/int.lisp
    ${CMAKE_CURRENT_LIST_DIR}/flow.lisp
    ${CMAKE_CURRENT_LIST_DIR}/exec.lisp
    ${CMAKE_CURRENT_LIST_DIR}/asm.lisp)
