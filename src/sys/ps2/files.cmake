# SPDX-License-Identifier: GPL-3.0-or-later
# The PlayStation 2 machine (README.md): the EE's bus and devices, the
# vector units' glue, the kernel and the IOP as HLE, the loader, the
# picture, the run loop. The entry (main.lisp) is XSPE_MACHINE_MAIN.
list(APPEND XSPE_LISP
    ${CMAKE_CURRENT_LIST_DIR}/package.lisp
    ${CMAKE_CURRENT_LIST_DIR}/mem.lisp
    ${CMAKE_CURRENT_LIST_DIR}/io.lisp
    ${CMAKE_CURRENT_LIST_DIR}/dmac.lisp
    ${CMAKE_CURRENT_LIST_DIR}/vu.lisp
    ${CMAKE_CURRENT_LIST_DIR}/kern.lisp
    ${CMAKE_CURRENT_LIST_DIR}/sys.lisp
    ${CMAKE_CURRENT_LIST_DIR}/load.lisp
    ${CMAKE_CURRENT_LIST_DIR}/iop.lisp
    ${CMAKE_CURRENT_LIST_DIR}/iopcpu.lisp
    ${CMAKE_CURRENT_LIST_DIR}/iopcnt.lisp
    ${CMAKE_CURRENT_LIST_DIR}/spu2io.lisp
    ${CMAKE_CURRENT_LIST_DIR}/sio2.lisp
    ${CMAKE_CURRENT_LIST_DIR}/ds2.lisp
    ${CMAKE_CURRENT_LIST_DIR}/mcard.lisp
    ${CMAKE_CURRENT_LIST_DIR}/iopk.lisp
    ${CMAKE_CURRENT_LIST_DIR}/iopthr.lisp
    ${CMAKE_CURRENT_LIST_DIR}/iopsif.lisp
    ${CMAKE_CURRENT_LIST_DIR}/iopk2.lisp
    ${CMAKE_CURRENT_LIST_DIR}/present.lisp
    ${CMAKE_CURRENT_LIST_DIR}/run.lisp)
