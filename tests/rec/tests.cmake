# SPDX-License-Identifier: GPL-3.0-or-later
# The PPU recompiler (src/rec): emitters against their isel plans, and
# recompiled runs (the C ctil emits, whose blocks are real x86-64) against
# golden output (under XSPE_ECL_ORACLE also against ECL, which interprets).
# Only for a build whose CPU host has a recompiler (XSPE_REC, docs/isa.md)
# and whose guest is the PPU (the Vita's recompiler build has the AArch32
# guest's glue in XSPE_REC, which these tests do not load).
# The VR4300 recompiled onto IA-32 (src/rec/mipsi386*.lisp) against its interpreter, in any build: lowered
# to C with -m32 -march=i486 where the compiler can (XSPE_HAVE_I486, tests/CMakeLists.txt), so the blocks
# are i486 code; the machine's part is tests/rec/vrn64.lisp's
if(XSPE_HAVE_I486)
    xspe_mips_files(rec_vr vr4300 ON)
    i386_files(rec_vr_i386 i486 ${PROJECT_SOURCE_DIR}/tests/isa/i386/feat0.lisp)
    set(rec_vr_lisp ${XSPE_CORE} ${rec_vr} ${CMAKE_CURRENT_LIST_DIR}/vrn64.lisp ${rec_vr_i386}
        ${PROJECT_SOURCE_DIR}/src/isa/i386/cost/i486.lisp ${PROJECT_SOURCE_DIR}/src/isa/i386/cost.lisp
        ${XSPE_ISEL_CORE} ${XSPE_ISEL_I386} ${XSPE_ISEL_MIPSI386})
    foreach(f package regmap mipsi386m hosts emit gen block mipsi386)
        list(APPEND rec_vr_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
    endforeach()
    string(REPLACE ";" "\\;" rec_vr_cc "-DCC=${CMAKE_C_COMPILER};-m32;-march=i486")
    add_test(NAME rec_vr4300_i486
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DPREFIX=${XSPE_PREFIX} ${rec_vr_cc}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
            "-DINPUT=${rec_vr_lisp};${CMAKE_CURRENT_LIST_DIR}/vrdiff.lisp" -DNAME=rec_vr4300_i486
            -DEXPECTED=${XSPE_GOLDEN_DIR}/rec_vr4300_i486.out -P ${PROJECT_SOURCE_DIR}/tests/lowcmp.cmake)
    set_tests_properties(rec_vr4300_i486 PROPERTIES LABELS golden)
endif()

if(NOT XSPE_REC OR NOT "ppc" IN_LIST XSPE_GUESTS)
    return()
endif()
set(rec_t ${CMAKE_CURRENT_LIST_DIR})
set(rec_lisp ${XSPE_CORE} ${XSPE_PPC} ${XSPE_SPU} ${XSPE_SPIRV} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV} ${XSPE_ISEL_SPUSPV} ${XSPE_ISEL_X86} ${XSPE_ISEL_PPCX86} ${isel_ppu_plans} ${XSPE_REC})
xspe_eval_test(rec_enc ${rec_lisp} ${rec_t}/enc.lisp)
# the tests below run the recompiled code: the build's own x86 selection
# (its cost model, the building CPU's features; tests/CMakeLists.txt), and
# so the kit's plans, searched once per build (cmake/kit.cmake), when the
# build makes them
set(rec_plans)
if(kit_plans)
    set(rec_plans ${kit_plans})
endif()
set(rec_lisp ${XSPE_CORE} ${XSPE_PPC} ${XSPE_SPU} ${XSPE_SPIRV} ${XSPE_X86_BUILD} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV} ${XSPE_ISEL_SPUSPV} ${XSPE_ISEL_X86} ${XSPE_ISEL_PPCX86} ${rec_plans} ${XSPE_REC})
xspe_lower_run(rec_diff rec_diff ${rec_lisp} ${rec_t}/diff.lisp)

# the real disc (tests/sys/ps3/loader/tests.cmake's XSPE_TEST_DISC), compiled,
# interpreted and recompiled: both runs must end alike. A game run
# (gamerun_rec_disc), not a test, so the suite runs anywhere
include(${PROJECT_SOURCE_DIR}/tests/input.cmake)
xspe_test_input(XSPE_TEST_DISC FILEPATH "a PS3 disc image the game runs gamerun_kit_disc and gamerun_rec_disc boot" gamerun_rec_disc)
if(XSPE_TEST_DISC_GIVEN)
add_custom_target(gamerun_rec_disc
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
        -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/disc
        "-DDISC=${XSPE_TEST_DISC}"
        "-DINPUT=${XSPE_CORE};${XSPE_LIB};${XSPE_PPC};${XSPE_SPU};${XSPE_SPIRV};${XSPE_X86_BUILD};${XSPE_RSX};${XSPE_LV2};${XSPE_LOADER};${XSPE_ISEL_CORE};${XSPE_ISEL_SPV};${XSPE_ISEL_SPUSPV};${XSPE_ISEL_X86};${XSPE_ISEL_PPCX86};${rec_plans};${XSPE_REC};${rec_t}/disc.lisp"
        -P ${rec_t}/disc.cmake
    DEPENDS ctil USES_TERMINAL VERBATIM)
endif()

# the speed of recompiled code against the interpreter's (prints its times)
add_test(NAME rec_bench
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
        -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/bench
        "-DINPUT=${rec_lisp};${rec_t}/bench.lisp" -P ${rec_t}/bench.cmake)
