# SPDX-License-Identifier: GPL-3.0-or-later
# The SPU2's description (src/dev/spu2), in a build whose machine has it (the
# PS2): an SPU2 of its own, its time and its DMA's memory the test's.
if(XSPE_SPU2)
    xspe_eval_test(dev_spu2 ${XSPE_CORE} ${XSPE_SPU2} ${CMAKE_CURRENT_LIST_DIR}/spu2.lisp)
endif()
