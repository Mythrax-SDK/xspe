# SPDX-License-Identifier: GPL-3.0-or-later
# Amberlith (scarletnx/amberlith), a test program for consoles and their emulators, booted from the disc
# images of the release tests/amberlith/release.cmake pins, in the machine's own build (label amberlith):
# each image held to its sha256, then run headless and deterministic, its report against a file in
# tests/golden that names every case that did not pass (tests/amberlith/disc.cmake). An image is an
# input (tests/input.cmake): not registered when its variable is empty.
#  - amberlith_ps1_disc (XSPE_TEST_AMBERLITH_PS1_CUE, the release zip's amberlith.cue, unpacked beside its
#    BIN): its run to the summary, the libc family Amberlith's PS1 build compiles in.
#  - amberlith_ps2_disc (XSPE_TEST_AMBERLITH_PS2_ISO): its run to the summary. Amberlith's PS2 build
#    writes its report on the EE's serial port (the "tty:" lines), so no FILEIO write is needed.
#  - amberlith_ps3_disc (XSPE_TEST_AMBERLITH_PS3_ISO): the judge's reference step runs in every mode and
#    its Wimsy references take hours in the binary, so the run stops after a fixed count of instructions
#    and every case it reported by then is checked; the golden file says which is the last.
#    amberlith_ps3_disc_full runs it to its summary in a quick mode file, hours long: registered only with
#    -DXSPE_TEST_AMBERLITH_PS3_FULL=ON, and configure says when it is not.
add_test(NAME amberlith_disc_check
    COMMAND ${CMAKE_COMMAND} -DSCRIPT=${CMAKE_CURRENT_LIST_DIR}/disc.cmake
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/amberlith_disc_check -P ${CMAKE_CURRENT_LIST_DIR}/check.cmake)
include(${PROJECT_SOURCE_DIR}/tests/input.cmake)
include(${CMAKE_CURRENT_LIST_DIR}/release.cmake)
set(amberlith_t ${CMAKE_CURRENT_LIST_DIR})
function(amberlith_disc_test name image files)
    add_test(NAME ${name}
        COMMAND ${CMAKE_COMMAND} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}> "-DIMAGE=${image}" "-DFILES=${files}"
            -DEXPECTED=${XSPE_GOLDEN_DIR}/${name}.out -DOUT=${CMAKE_CURRENT_BINARY_DIR}/${name} ${ARGN}
            ${xspe_golden_args} -P ${amberlith_t}/disc.cmake)
endfunction()
if(XSPE_MACHINE STREQUAL "ps1")
    xspe_test_input(XSPE_TEST_AMBERLITH_PS1_CUE FILEPATH
        "Amberlith's PS1 disc, amberlith.cue from ${XSPE_AMBERLITH_RELEASE}'s zip, unpacked" amberlith_ps1_disc)
    if(TARGET ${XSPE_PREFIX} AND XSPE_TEST_AMBERLITH_PS1_CUE_GIVEN)
        amberlith_disc_test(amberlith_ps1_disc ${XSPE_TEST_AMBERLITH_PS1_CUE} "${XSPE_AMBERLITH_PS1}"
            -DFRAMES=36000 -DTIMEOUT=600 -DSUMMARY=1)
        set_tests_properties(amberlith_ps1_disc PROPERTIES TIMEOUT 700 LABELS amberlith)
    endif()
elseif(XSPE_MACHINE STREQUAL "ps2")
    xspe_test_input(XSPE_TEST_AMBERLITH_PS2_ISO FILEPATH
        "Amberlith's PS2 disc image from ${XSPE_AMBERLITH_RELEASE}" amberlith_ps2_disc)
    if(TARGET ${XSPE_PREFIX} AND XSPE_TEST_AMBERLITH_PS2_ISO_GIVEN)
        amberlith_disc_test(amberlith_ps2_disc ${XSPE_TEST_AMBERLITH_PS2_ISO} "${XSPE_AMBERLITH_PS2}"
            -DFRAMES=360000 -DTIMEOUT=600 -DSUMMARY=1)
        set_tests_properties(amberlith_ps2_disc PROPERTIES TIMEOUT 700 LABELS amberlith)
    endif()
elseif(XSPE_MACHINE STREQUAL "ps3")
    xspe_test_input(XSPE_TEST_AMBERLITH_PS3_ISO FILEPATH
        "Amberlith's PS3 disc image from ${XSPE_AMBERLITH_RELEASE}" amberlith_ps3_disc)
    if(TARGET ${XSPE_PREFIX} AND XSPE_TEST_AMBERLITH_PS3_ISO_GIVEN)
        amberlith_disc_test(amberlith_ps3_disc ${XSPE_TEST_AMBERLITH_PS3_ISO} "${XSPE_AMBERLITH_PS3}"
            -DFRAMES=1000000 -DINSNS=${XSPE_AMBERLITH_PS3_INSNS} -DTIMEOUT=600 -DTTY=1 -DMODE=quick)
        set_tests_properties(amberlith_ps3_disc PROPERTIES TIMEOUT 700 LABELS amberlith)
        option(XSPE_TEST_AMBERLITH_PS3_FULL "amberlith_ps3_disc_full: Amberlith's PS3 run to its summary, hours long" OFF)
        if(XSPE_TEST_AMBERLITH_PS3_FULL)
            amberlith_disc_test(amberlith_ps3_disc_full ${XSPE_TEST_AMBERLITH_PS3_ISO} "${XSPE_AMBERLITH_PS3}"
                -DFRAMES=100000000 -DTIMEOUT=43200 -DTTY=1 -DMODE=quick -DSUMMARY=1)
            set_tests_properties(amberlith_ps3_disc_full PROPERTIES TIMEOUT 43300 LABELS "amberlith;long")
        else()
            message(STATUS "amberlith_ps3_disc_full: not registered, XSPE_TEST_AMBERLITH_PS3_FULL is OFF (hours long)")
        endif()
    endif()
endif()
