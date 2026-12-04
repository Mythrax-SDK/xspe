# SPDX-License-Identifier: GPL-3.0-or-later
# The PS2 machine (src/sys/ps2): the EE kernel HLE (DECI2 too) and the
# INTC's interrupt on small programs, the IOP's HLE servers on hand-made
# calls, PATH3's mask, CPCOND0, and the binary booting a disc
# (XSPE_TEST_PS2_DISC, not registered when empty).
# Only in a build of it (XSPE_MACHINE=ps2: its CPU's accesses go through its
# memory map, src/isa/mips/bus.lisp, which XSPE_MIPS then holds).
if(XSPE_MACHINE STREQUAL "ps2")
set(ps2_t ${CMAKE_CURRENT_LIST_DIR})
set(ps2_files ${XSPE_CORE} ${XSPE_LIB} ${XSPE_MIPS} ${XSPE_GS} ${XSPE_VU} ${XSPE_PS2})
# lowered: the evaluator is too slow for programs of thousands of instructions
xspe_lower_test(ps2_kern ${ps2_files} ${ps2_t}/kern.lisp)
# FILEIO's writes: the TTY's descriptors print, a disc file takes none (#121)
xspe_eval_test(ps2_fileio ${ps2_files} ${ps2_t}/fileio.lisp)
xspe_lower_test(ps2_intc ${ps2_files} ${ps2_t}/intc.lisp)
xspe_lower_test(ps2_deci2 ${ps2_files} ${ps2_t}/deci2.lisp)
# the IOP's RPC servers called directly, the GIF and the DMAC through their registers (no EE program)
xspe_eval_test(ps2_iop ${ps2_files} ${ps2_t}/iop.lisp)
xspe_eval_test(ps2_gif ${ps2_files} ${ps2_t}/gif.lisp)
xspe_eval_test(ps2_dmac ${ps2_files} ${ps2_t}/dmac.lisp)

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
