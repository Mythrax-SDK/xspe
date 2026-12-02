# SPDX-License-Identifier: GPL-3.0-or-later
# HLE firmware: SHA-1/NIDs, the calling convention and dispatchers, LV2 and
# sysPrxForUser, the libraries. Each checks itself (an error shows in the
# golden output as the exit status).
set(hle_tests ${CMAKE_CURRENT_LIST_DIR})
foreach(t nid calls libs trap audio game sync2 save gcm sysdev mmap rtc net np)
    xspe_eval_test(hle_${t} ${XSPE_CORE} ${XSPE_LIB} ${XSPE_PPC} ${XSPE_RSX} ${XSPE_LV2} ${hle_tests}/check.lisp ${hle_tests}/${t}.lisp)
endforeach()

# The scheduler: multi-thread programs and every LV2 synchronization object.
xspe_eval_test(hle_sched ${XSPE_CORE} ${XSPE_LIB} ${XSPE_PPC} ${XSPE_RSX} ${XSPE_LV2} ${hle_tests}/check.lisp
    ${hle_tests}/schedprg.lisp ${hle_tests}/sched.lisp)
