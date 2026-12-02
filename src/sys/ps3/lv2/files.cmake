# SPDX-License-Identifier: GPL-3.0-or-later
# The HLE firmware, in load order; dispatch.lisp must stay last.
list(APPEND XSPE_LISP
    ${CMAKE_CURRENT_LIST_DIR}/package.lisp
    ${CMAKE_CURRENT_LIST_DIR}/nid.lisp
    ${CMAKE_CURRENT_LIST_DIR}/abi.lisp
    ${CMAKE_CURRENT_LIST_DIR}/error.lisp
    ${CMAKE_CURRENT_LIST_DIR}/hosts.lisp
    ${CMAKE_CURRENT_LIST_DIR}/alloc.lisp
    ${CMAKE_CURRENT_LIST_DIR}/lv2.lisp
    ${CMAKE_CURRENT_LIST_DIR}/thread.lisp
    ${CMAKE_CURRENT_LIST_DIR}/sync.lisp
    ${CMAKE_CURRENT_LIST_DIR}/event.lisp
    ${CMAKE_CURRENT_LIST_DIR}/timer.lisp
    ${CMAKE_CURRENT_LIST_DIR}/mmapper.lisp
    ${CMAKE_CURRENT_LIST_DIR}/prx4user.lisp
    ${CMAKE_CURRENT_LIST_DIR}/sched.lisp
    ${CMAKE_CURRENT_LIST_DIR}/sysutil.lisp
    ${CMAKE_CURRENT_LIST_DIR}/msgdlg.lisp
    ${CMAKE_CURRENT_LIST_DIR}/vidout.lisp
    ${CMAKE_CURRENT_LIST_DIR}/pad.lisp
    ${CMAKE_CURRENT_LIST_DIR}/kbmouse.lisp
    ${CMAKE_CURRENT_LIST_DIR}/gcmsys.lisp
    ${CMAKE_CURRENT_LIST_DIR}/fs.lisp
    ${CMAKE_CURRENT_LIST_DIR}/fsdir.lisp
    ${CMAKE_CURRENT_LIST_DIR}/game.lisp
    ${CMAKE_CURRENT_LIST_DIR}/audio.lisp
    ${CMAKE_CURRENT_LIST_DIR}/avconf.lisp
    ${CMAKE_CURRENT_LIST_DIR}/sync2.lisp
    ${CMAKE_CURRENT_LIST_DIR}/savedata.lisp
    ${CMAKE_CURRENT_LIST_DIR}/trophy.lisp
    ${CMAKE_CURRENT_LIST_DIR}/rtc.lisp
    ${CMAKE_CURRENT_LIST_DIR}/net.lisp
    ${CMAKE_CURRENT_LIST_DIR}/np.lisp
    ${CMAKE_CURRENT_LIST_DIR}/proc.lisp
    ${CMAKE_CURRENT_LIST_DIR}/plat.lisp
    ${CMAKE_CURRENT_LIST_DIR}/dispatch.lisp)
