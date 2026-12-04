# SPDX-License-Identifier: GPL-3.0-or-later
# The C bitcode (src/isa/cc): each instruction on sample values against what
# C gives for the operator, and a program run by the interpreter (ctil
# --eval, and lowered to C).
set(cc_isa_t ${CMAKE_CURRENT_LIST_DIR})
xspe_eval_test(cc_sem ${XSPE_CORE} ${XSPE_CC} ${cc_isa_t}/sem.lisp)
xspe_eval_test(cc_prog ${XSPE_CORE} ${XSPE_CC} ${cc_isa_t}/prog.lisp ${cc_isa_t}/run.lisp)
xspe_lower_test(cc ${XSPE_CORE} ${XSPE_CC} ${cc_isa_t}/prog.lisp)
