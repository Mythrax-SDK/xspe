# SPDX-License-Identifier: GPL-3.0-or-later
# The root counters' description (src/dev/rcnt), in a build whose machine
# has them (the PS1, the PS2): a bank of its own on a clock of the test's.
if(XSPE_RCNT)
    xspe_eval_test(dev_rcnt ${XSPE_CORE} ${XSPE_RCNT} ${CMAKE_CURRENT_LIST_DIR}/rcnt.lisp)
endif()
