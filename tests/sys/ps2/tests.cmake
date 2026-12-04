# SPDX-License-Identifier: GPL-3.0-or-later
# The PS2 machine (src/sys/ps2): the EE kernel HLE (DECI2 too) and the
# INTC's interrupt on small programs, the IOP's HLE servers on hand-made
# calls, PATH3's mask, CPCOND0, the IOP's R3000A on a program, and the
# binary booting a disc (XSPE_TEST_PS2_DISC, not registered when empty).
# Only in a build of it (XSPE_MACHINE=ps2: its CPU's accesses go through its
# memory map, src/isa/mips/bus.lisp, which XSPE_MIPS then holds).
if(XSPE_MACHINE STREQUAL "ps2")
set(ps2_t ${CMAKE_CURRENT_LIST_DIR})
set(ps2_files ${XSPE_CORE} ${XSPE_LIB} ${XSPE_MIPS} ${XSPE_GS} ${XSPE_VU} ${XSPE_RCNT} ${XSPE_SPU2} ${XSPE_PS2})
# lowered: the evaluator is too slow for programs of thousands of instructions
xspe_lower_test(ps2_kern ${ps2_files} ${ps2_t}/kern.lisp)
# FILEIO's writes: the TTY's descriptors print, a disc file takes none (#121)
xspe_eval_test(ps2_fileio ${ps2_files} ${ps2_t}/fileio.lisp)
xspe_lower_test(ps2_intc ${ps2_files} ${ps2_t}/intc.lisp)
xspe_lower_test(ps2_deci2 ${ps2_files} ${ps2_t}/deci2.lisp)
# every name of the machine's files defined once: the EE's and the IOP's kernels share the package
add_test(NAME ps2_defs_once COMMAND ${CMAKE_COMMAND} -DDIR=${PROJECT_SOURCE_DIR}/src/sys/ps2 -P ${ps2_t}/defsonce.cmake)
# the IOP's RPC servers called directly, the GIF and the DMAC through their registers (no EE program)
xspe_eval_test(ps2_iop ${ps2_files} ${ps2_t}/iop.lisp)
xspe_eval_test(ps2_gif ${ps2_files} ${ps2_t}/gif.lisp)
xspe_eval_test(ps2_dmac ${ps2_files} ${ps2_t}/dmac.lisp)
# the IOP's R3000A on its memory map, a program assembled in the test
xspe_eval_test(ps2_iopcpu ${ps2_files} ${ps2_t}/iopcpu.lisp)
# loadcore: IRX files made in the test loaded, relocated, linked and started
xspe_eval_test(ps2_iopmod ${ps2_files} ${ps2_t}/irx.lisp ${ps2_t}/iopmod.lisp)
# the kernel's threads, semaphores, event flags, interrupts, memory and printf, run by an IRX made in the test
xspe_eval_test(ps2_iopthr ${ps2_files} ${ps2_t}/irx.lisp ${ps2_t}/iopthr.lisp)
# the kernel's message boxes, as ps2autotests' cases, run by an IRX made in the test
xspe_eval_test(ps2_iopmbx ${ps2_files} ${ps2_t}/irx.lisp ${ps2_t}/iopmbx.lisp)
# the kernel's alarms beside its delays, run by an IRX made in the test
xspe_eval_test(ps2_iopalm ${ps2_files} ${ps2_t}/irx.lisp ${ps2_t}/iopalm.lisp)
# sifcmd and sifman: an RPC server run by an IRX, called from the EE's side
xspe_eval_test(ps2_iopsif ${ps2_files} ${ps2_t}/irx.lisp ${ps2_t}/iopsif.lisp)
# intrman's DMA channel interrupts, sifcmd's command handlers, sifman's SetDmaIntr and cdvdman's version, by an IRX
xspe_eval_test(ps2_iopdma ${ps2_files} ${ps2_t}/irx.lisp ${ps2_t}/iopdma.lisp)
# LOADFILE's loads of a disc's modules on the IOP, beside the EE's clock
xspe_eval_test(ps2_ioplf ${ps2_files} ${ps2_t}/irx.lisp ${ps2_t}/ioplf.lisp)
# the SIO2 and its DMA channels through their registers, sio2man's steps
xspe_eval_test(ps2_sio2 ${ps2_files} ${ps2_t}/sio2.lisp)
# the DualShock 2 on the SIO2's pad ports
xspe_eval_test(ps2_ds2 ${ps2_files} ${ps2_t}/ds2.lisp)
# the memory cards on the SIO2's card ports
xspe_eval_test(ps2_mcard ${ps2_files} ${ps2_t}/mcard.lisp)
# the IOP's root counters through their registers
xspe_eval_test(ps2_iopcnt ${ps2_files} ${ps2_t}/iopcnt.lisp)
# the SPU2 on the bus, its DMA channels 4 and 7, its line 9 and its clock
xspe_eval_test(ps2_spu2 ${ps2_files} ${ps2_t}/spu2.lisp)
# dmacman, vblank, thfpool, modload, secrman, timrman, cdvdman and ioman, called as imports
xspe_eval_test(ps2_iopk2 ${ps2_files} ${ps2_t}/irx.lisp ${ps2_t}/iopk2.lisp)

# Vib-Ripple (or another PS2 disc) in the binary, headless and deterministic:
# kitdisc.cmake checks the boot and the pictures' hashes (tests/sys/ps2/disc.txt)
include(${PROJECT_SOURCE_DIR}/tests/input.cmake)
xspe_test_input(XSPE_TEST_PS2_DISC FILEPATH "a PS2 disc image the binary boots in the game runs gamerun_ps2_disc and gamerun_ps2_disc_3d" gamerun_ps2_disc gamerun_ps2_disc_3d)
if(TARGET ${XSPE_PREFIX} AND XSPE_TEST_PS2_DISC_GIVEN)
    add_custom_target(gamerun_ps2_disc
        COMMAND ${CMAKE_COMMAND} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}> "-DDISC=${XSPE_TEST_PS2_DISC}"
            -DEXPECTED=${ps2_t}/disc.txt -DOUT=${CMAKE_CURRENT_BINARY_DIR}/ps2_disc -P ${ps2_t}/kitdisc.cmake
        DEPENDS ${XSPE_PREFIX} USES_TERMINAL VERBATIM)
    # further, with a pad script: the intro's 3D scene (about 200 s)
    add_custom_target(gamerun_ps2_disc_3d
        COMMAND ${CMAKE_COMMAND} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}> "-DDISC=${XSPE_TEST_PS2_DISC}"
            -DEXPECTED=${ps2_t}/disc3d.txt -DOUT=${CMAKE_CURRENT_BINARY_DIR}/ps2_disc_3d -P ${ps2_t}/kitdisc.cmake
        DEPENDS ${XSPE_PREFIX} USES_TERMINAL VERBATIM)
endif()
endif()
