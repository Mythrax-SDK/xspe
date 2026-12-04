# SPDX-License-Identifier: GPL-3.0-or-later
string(TOUPPER ${XSPE_PREFIX} XSPE_ENV_PREFIX)

# Golden tests: what ctil prints against checked-in files (tests/goldcmp.cmake).
# -DXSPE_ACCEPT=ON makes them write the files instead (then
# ctest -L golden; see docs/tests.md). The golden files hold the output of
# the default build selection (src/files.cmake); a build that selects other
# models points XSPE_GOLDEN_DIR at its own directory and accepts there.
option(XSPE_ACCEPT "golden tests write their golden files instead of comparing" OFF)
set(XSPE_GOLDEN_DIR ${CMAKE_CURRENT_SOURCE_DIR}/golden CACHE PATH "the golden files of the xspe_eval_test / xspe_lower_test tests")
set(xspe_golden_args -DACCEPT=${XSPE_ACCEPT} -DSRC=${PROJECT_SOURCE_DIR} -DBIN=${PROJECT_BINARY_DIR})
# The Vulkan limits of the tests that print what depends on them (the format
# plans, the presenter's trace, the SPIR-V of the RSX's programs, the frames
# the GPU tests draw), the same in every build: XSPE_VK_PINNED is XSPE_VK with
# them, XSPE_VK_PINNED_CC_ARG the C compiler with their vklimits.h
# (cmake/vklimits.cmake).
set(xspe_vk_test_limits spec)
xspe_vk_pinned(XSPE_VK_PINNED ${xspe_vk_test_limits})
file(MAKE_DIRECTORY ${PROJECT_BINARY_DIR}/tests/golden)

# The ECL oracle (off by default): every xspe_eval_test and xspe_lower_test
# also runs as <name>_ecl, the same files loaded in ECL, which must print the
# same; plus the tests that only exist in ECL (loader_disc, the autotests).
# ECL is the reference Common Lisp: where it and ctil differ, ctil is wrong.
option(XSPE_ECL_ORACLE "also cross-check ctil against ECL (*_ecl tests, loader_disc, auto_*)" OFF)
if(XSPE_ECL_ORACLE)
    find_program(XSPE_ECL ecl)
    if(NOT XSPE_ECL)
        message(FATAL_ERROR "XSPE_ECL_ORACLE=ON needs ecl (XSPE_ECL)")
    endif()
endif()

# ctil_golden(name mode expected input...): ctil MODE over the inputs, its
# output and exit status against EXPECTED (ctil's own reader, evaluator and
# rejection tests, whose golden files sit beside their inputs).
function(ctil_golden name mode expected)
    add_test(NAME ${name}
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> "-DMODE=${mode}" "-DINPUT=${ARGN}"
            -DEXPECTED=${expected} ${xspe_golden_args} -P ${xspe_tests}/golden.cmake)
    set_tests_properties(${name} PROPERTIES LABELS golden)
endfunction()
set(xspe_tests ${CMAKE_CURRENT_SOURCE_DIR})

# ctil's reader and evaluator: what they accept (small programs and their
# output) and what they reject (the error and exit status).
foreach(t basic)
    ctil_golden(reader_${t} --read ${xspe_tests}/reader/${t}.out ${xspe_tests}/reader/${t}.lisp)
endforeach()
file(GLOB reader_rejects RELATIVE ${xspe_tests}/reader ${xspe_tests}/reader/err_*.lisp)
foreach(f ${reader_rejects})
    get_filename_component(t ${f} NAME_WE)
    ctil_golden(reader_${t} --read ${xspe_tests}/reader/${t}.out ${xspe_tests}/reader/${f})
endforeach()
foreach(t basic package menv shadow native estack coerce)
    ctil_golden(eval_${t} --eval ${xspe_tests}/eval/${t}.out ${xspe_tests}/eval/${t}.lisp)
    if(XSPE_ECL_ORACLE)
        add_test(NAME eval_${t}_ecl
            COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DECL=${XSPE_ECL}
                -DINPUT=${xspe_tests}/eval/${t}.lisp -P ${xspe_tests}/eclcmp.cmake)
        set_tests_properties(eval_${t}_ecl PROPERTIES LABELS oracle)
    endif()
endforeach()
# the same, collecting every 2000 conses: a cons of the evaluator's stack kept by a heap object
# or a root stops ctil there
ctil_golden(eval_estack_gc --eval ${xspe_tests}/eval/estack.out ${xspe_tests}/eval/estack.lisp)
set_tests_properties(eval_estack_gc PROPERTIES ENVIRONMENT CTIL_GC_STRESS=2000)
file(GLOB eval_rejects RELATIVE ${xspe_tests}/eval ${xspe_tests}/eval/err_*.lisp)
foreach(f ${eval_rejects})
    get_filename_component(t ${f} NAME_WE)
    ctil_golden(eval_${t} --eval ${xspe_tests}/eval/${t}.out ${xspe_tests}/eval/${f})
endforeach()

# Machine-description files: ctil --eval against tests/golden/<name>.out,
# and against ECL under XSPE_ECL_ORACLE (<name>_ecl).
#
# Tests that run the recompiler's machine code (rec_diff, rec_bench,
# rec_disc) take the build's own x86 selection, XSPE_X86_BUILD: its cost
# model and the building CPU's features, so they run the code the kit runs.
# Every other test pins the selection the golden files were made with: the
# znver4 cost model and a CPU with every feature (src/isa/x86/hostall.lisp),
# and the gt1030 GPU model, so that printed plans and costs do not change
# with the machine.
include(${PROJECT_SOURCE_DIR}/src/files.cmake)
set(XSPE_X86_BUILD ${XSPE_X86})
set(XSPE_COST_CPU znver4)
set(XSPE_COST_GPU gt1030)
set(XSPE_HOST_CPU_LISP ${PROJECT_SOURCE_DIR}/src/isa/x86/hostall.lisp)
include(${PROJECT_SOURCE_DIR}/src/files.cmake)
# The x86-64 tiles of that pinned selection, made once per build as the kit's are (cmake/kit.cmake)
# and loaded by the tests that search with them, instead of each test sampling every flag pair again
set(isel_x86_tiles ${CMAKE_CURRENT_BINARY_DIR}/x86tiles.lisp)
set(isel_x86_tiles_in ${XSPE_CORE} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86})
add_custom_command(OUTPUT ${isel_x86_tiles}
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> "-DINPUT=${isel_x86_tiles_in}"
        -DSCRIPT=${PROJECT_SOURCE_DIR}/cmake/x86tiles.lisp -DOUT=${isel_x86_tiles}
        -P ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
    DEPENDS ctil ${isel_x86_tiles_in} ${PROJECT_SOURCE_DIR}/cmake/x86tiles.lisp ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
        ${PROJECT_SOURCE_DIR}/tools/ctil/lisp/prelude.lisp
    COMMENT "isel: the x86-64 tiles of the tests' pinned selection"
    VERBATIM)
add_custom_target(isel_x86_tiles ALL DEPENDS ${isel_x86_tiles})
# The PPU -> x86-64 plans of that pinned selection, searched once per build as the kit's are
# (cmake/kit.cmake) and loaded by the tests that read them, instead of each test searching again
set(isel_ppu_plans ${CMAKE_CURRENT_BINARY_DIR}/ppcx86pl.lisp)
set(isel_ppu_plans_in ${XSPE_CORE} ${XSPE_PPC} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${isel_x86_tiles} ${XSPE_ISEL_PPCX86})
add_custom_command(OUTPUT ${isel_ppu_plans}
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> "-DINPUT=${isel_ppu_plans_in}"
        -DSCRIPT=${PROJECT_SOURCE_DIR}/cmake/isplans.lisp -DOUT=${isel_ppu_plans}
        -P ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
    DEPENDS ctil ${isel_ppu_plans_in} ${PROJECT_SOURCE_DIR}/cmake/isplans.lisp ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
        ${PROJECT_SOURCE_DIR}/tools/ctil/lisp/prelude.lisp
    COMMENT "isel: the PPU -> x86-64 plans of the tests' pinned selection"
    VERBATIM)
add_custom_target(isel_ppu_plans ALL DEPENDS ${isel_ppu_plans})
function(xspe_eval_test name)
    ctil_golden(${name} --eval ${XSPE_GOLDEN_DIR}/${name}.out ${ARGN})
    if(XSPE_ECL_ORACLE)
        add_test(NAME ${name}_ecl
            COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DECL=${XSPE_ECL}
                "-DINPUT=${ARGN}" -P ${xspe_tests}/eclcmp.cmake)
        set_tests_properties(${name}_ecl PROPERTIES LABELS oracle)
    endif()
endfunction()
xspe_eval_test(core_isa ${XSPE_CORE} ${xspe_tests}/core/isa.lisp)
xspe_eval_test(core_vecmem ${XSPE_CORE} ${xspe_tests}/core/vecmem.lisp)
xspe_eval_test(core_wmem ${XSPE_CORE} ${xspe_tests}/core/wmem.lisp ${xspe_tests}/core/run.lisp)
# the normalized vocabulary (docs/norm.md) on a test ISA, evaluated and lowered
xspe_eval_test(core_norm ${XSPE_CORE} ${xspe_tests}/core/nisa.lisp ${xspe_tests}/core/norm.lisp)
xspe_eval_test(core_float ${XSPE_CORE} ${xspe_tests}/core/float.lisp)
# BC1, BC2 and BC3 blocks decoded, against the Khronos Data Format spec's equations (src/core/bc.lisp)
xspe_eval_test(core_bc ${XSPE_CORE} ${xspe_tests}/core/bc.lisp)
# the build's switches as a model (cmake/switch.cmake, docs/design.md "Build switches")
xspe_eval_test(core_build ${XSPE_CORE} ${xspe_tests}/core/build.lisp)
# the generic CPU cost model (src/core/cost/generic.lisp) and pricing by semantics
xspe_eval_test(core_cost ${XSPE_CORE} ${xspe_tests}/core/cost.lisp)
# XSPE_COST_CPU=auto and XSPE_COST_GPU=auto: the model of each CPU core and GPU (cmake/costauto.cmake)
add_test(NAME cost_auto COMMAND ${CMAKE_COMMAND} -DSRC=${PROJECT_SOURCE_DIR} -P ${xspe_tests}/core/costauto.cmake)
# the old XSPE_THREADS in a tree's cache: read as XSPE_THREADS_HOST, a note once (cmake/threads.cmake)
add_test(NAME cmake_threads_map COMMAND ${CMAKE_COMMAND} -DSRC=${PROJECT_SOURCE_DIR}
    -DOUT=${CMAKE_CURRENT_BINARY_DIR}/threadsmap -P ${xspe_tests}/core/threadsmap.cmake)
# the flags of the C programs that write float reference cases from the host's
# floats (tests/core/fltcases.cmake): strict IEEE semantics
if(CMAKE_C_COMPILER_ID MATCHES "Clang")
    set(xspe_strict_fp -ffp-model=strict)
else()
    set(xspe_strict_fp -frounding-math -fsignaling-nans -ffp-contract=off)
endif()

# Lowering: ctil --emit, compiled and run with the unix resolute, against
# tests/golden/lower_<name>.out, and against ECL under XSPE_ECL_ORACLE
# (lower_<name>_ecl). xspe_lower_run(test golden-name files...) is the
# general form, for tests named otherwise.
function(xspe_lower_run test name)
    set(args -DCTIL=$<TARGET_FILE:ctil> -DPREFIX=${XSPE_PREFIX} "${XSPE_CC_ARG}"
        -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower)
    add_test(NAME ${test}
        COMMAND ${CMAKE_COMMAND} ${args} "-DINPUT=${ARGN}" -DNAME=${name} -DEXPECTED=${XSPE_GOLDEN_DIR}/${test}.out
            ${xspe_golden_args} -P ${xspe_tests}/lowcmp.cmake)
    set_tests_properties(${test} PROPERTIES LABELS golden)
    if(XSPE_ECL_ORACLE)
        add_test(NAME ${test}_ecl
            COMMAND ${CMAKE_COMMAND} ${args} "-DINPUT=${ARGN}" -DNAME=${name}_ecl -DECL=${XSPE_ECL} -P ${xspe_tests}/lowcmp.cmake)
        set_tests_properties(${test}_ecl PROPERTIES LABELS oracle)
    endif()
endfunction()
function(xspe_lower_test name)
    xspe_lower_run(lower_${name} ${name} ${ARGN})
endfunction()

# Lowering rejections: programs ctil must refuse to lower, each with the
# error and exit status it gives (tests/reject/<name>.out).
file(GLOB lower_rejects RELATIVE ${xspe_tests}/reject ${xspe_tests}/reject/*.lisp)
file(MAKE_DIRECTORY ${CMAKE_CURRENT_BINARY_DIR}/reject)
foreach(f ${lower_rejects})
    get_filename_component(t ${f} NAME_WE)
    ctil_golden(reject_${t} "--emit ${CMAKE_CURRENT_BINARY_DIR}/reject/${t}.c"
        ${xspe_tests}/reject/${t}.out ${XSPE_CORE} ${xspe_tests}/reject/${f})
endforeach()

# Each description area adds its own tests in tests/<area>/tests.cmake, using
# xspe_eval_test(name files...) with ${XSPE_CORE} or ${XSPE_LISP} first.
# Every ISA's tests run, whatever role the build gives it (XSPE_ISAS).
set(xspe_test_areas)
foreach(isa ${XSPE_ISAS})
    list(APPEND xspe_test_areas isa/${isa})
endforeach()
# the presenter's tests where the build has it (src/files.cmake); a machine's own tests (tests/sys/<machine>/...)
# check XSPE_MACHINE themselves
if(XSPE_PRESENT)
    set(xspe_present_tests present)
else()
    set(xspe_present_tests)
endif()
# the PS3's own (its areas are in the build only when it is the machine)
if(XSPE_MACHINE STREQUAL "ps3")
    set(xspe_ps3_tests sys/ps3/lv2 sys/ps3/loader)
    set(xspe_ps3_late_tests sys/ps3/auto)
else()
    set(xspe_ps3_tests)
    set(xspe_ps3_late_tests)
endif()
# can the compiler build and run a 32-bit i486 program (the lower_*_i486 tests below, rec_vr4300_i486)?
include(CheckCSourceRuns)
set(CMAKE_REQUIRED_FLAGS "-m32 -march=i486")
set(CMAKE_REQUIRED_LINK_OPTIONS -m32)
check_c_source_runs("int main(void) { volatile double x = 1.0; return x * 3.0 == 3.0 ? 0 : 1; }" XSPE_HAVE_I486)
unset(CMAKE_REQUIRED_FLAGS)
unset(CMAKE_REQUIRED_LINK_OPTIONS)
foreach(area lib ${xspe_test_areas} ${xspe_present_tests} ${xspe_ps3_tests} isel rec run ${xspe_ps3_late_tests} dev/rcnt sys/ps1 sys/ps2 sys/n64 sys/ps4 sys/ps5 sys/horizon sys/vita amberlith)
    if(EXISTS ${CMAKE_CURRENT_SOURCE_DIR}/${area}/tests.cmake)
        include(${CMAKE_CURRENT_SOURCE_DIR}/${area}/tests.cmake)
    endif()
endforeach()
# xcc's tests are on their own line: the list of areas above changes often
include(${CMAKE_CURRENT_SOURCE_DIR}/xcc/tests.cmake)

# an input a test needs (a disc, a ROM, a suite's checkout): empty leaves the test out and says so,
# missing stops configure naming it (tests/input.cmake)
add_test(NAME cmake_test_input
    COMMAND ${CMAKE_COMMAND} -DSRC=${CMAKE_CURRENT_SOURCE_DIR}/input -DOUT=${CMAKE_CURRENT_BINARY_DIR}/input
        -P ${CMAKE_CURRENT_SOURCE_DIR}/input/check.cmake)

xspe_lower_test(basic ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/basic.lisp)
# the same with every heap block the C library hands back filled with a pattern (glibc's
# MALLOC_PERTURB_; the threshold keeps ctil's arena chunks off mmap's zeroed pages): ctil
# reads no record field it did not set
set(perturbed_args -DCTIL=$<TARGET_FILE:ctil> -DPREFIX=${XSPE_PREFIX} "${XSPE_CC_ARG}"
    -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower)
add_test(NAME lower_basic_perturbed
    COMMAND ${CMAKE_COMMAND} ${perturbed_args} "-DINPUT=${XSPE_CORE};${CMAKE_CURRENT_SOURCE_DIR}/lower/basic.lisp"
        -DNAME=basic_perturbed -DEXPECTED=${XSPE_GOLDEN_DIR}/lower_basic.out ${xspe_golden_args}
        -P ${xspe_tests}/lowcmp.cmake)
set_tests_properties(lower_basic_perturbed PROPERTIES LABELS golden
    ENVIRONMENT "MALLOC_PERTURB_=165;MALLOC_MMAP_THRESHOLD_=67108864")
# the same lowered with a collection forced every 5000 and every 100000 allocations: the same C, byte for byte
add_test(NAME lower_gcnames
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
        "-DINPUT=${XSPE_CORE};${CMAKE_CURRENT_SOURCE_DIR}/lower/basic.lisp;${CMAKE_CURRENT_SOURCE_DIR}/lower/gcnames.lisp"
        "-DSTRESS=5000;100000"
        -P ${xspe_tests}/gcnames.cmake)
xspe_lower_test(toy ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/toy.lisp)
xspe_lower_test(vec ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/vec.lisp)
xspe_lower_test(deepif ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/deepif.lisp)
xspe_lower_test(wmem ${XSPE_CORE} ${xspe_tests}/core/wmem.lisp)
xspe_lower_test(norm ${XSPE_CORE} ${xspe_tests}/core/nisa.lisp ${CMAKE_CURRENT_SOURCE_DIR}/lower/norm.lisp)

# The IEEE primitives against the host's C floats: tests/core/fltdiff.c
# writes random cases in each rounding mode with the host's results and
# flags, checked evaluated (the reference) and lowered (the native C of
# round to nearest even, ctilrt.h's fdir helpers for fadd, fsub, fmul, ffma,
# fdiv and fsqrt in the other modes, the reference otherwise).
set(flt_cases ${CMAKE_CURRENT_BINARY_DIR}/core/fltcases.lisp)
add_test(NAME core_fltdiff_cases
    COMMAND ${CMAKE_COMMAND} -DCC=${CMAKE_C_COMPILER} "-DFLAGS=${XSPE_NATIVE_CFLAGS};${xspe_strict_fp}"
        -DSRC=${xspe_tests}/core/fltdiff.c "-DARGS=200;1" -DOUT=${flt_cases} -P ${xspe_tests}/core/fltcases.cmake)
set_tests_properties(core_fltdiff_cases PROPERTIES FIXTURES_SETUP flt_cases)
xspe_eval_test(core_fltdiff ${XSPE_CORE} ${flt_cases} ${xspe_tests}/core/fltdiff.lisp ${xspe_tests}/core/run.lisp)
xspe_lower_test(fltdiff ${XSPE_CORE} ${flt_cases} ${xspe_tests}/core/fltdiff.lisp)
set_tests_properties(core_fltdiff lower_fltdiff PROPERTIES FIXTURES_REQUIRED flt_cases)
# ctil's directed-rounding lowering of fadd, fsub, fmul, ffma, fdiv and fsqrt against the reference
xspe_lower_test(fltdir ${XSPE_CORE} ${xspe_tests}/core/fltdir.lisp)

# The primitives on the 680x0's extended format (:ext68k, :ext68k/24, :ext68k/53) against GNU MPFR:
# tests/core/extdiff.c writes random cases with MPFR's results and flags, checked evaluated and
# lowered. Skipped where MPFR is not installed.
find_path(XSPE_MPFR_INCLUDE mpfr.h)
find_library(XSPE_MPFR_LIB mpfr)
find_library(XSPE_GMP_LIB gmp)
if(XSPE_MPFR_INCLUDE AND XSPE_MPFR_LIB AND XSPE_GMP_LIB)
    set(ext_cases ${CMAKE_CURRENT_BINARY_DIR}/core/extcases.lisp)
    add_test(NAME core_extdiff_cases
        COMMAND ${CMAKE_COMMAND} -DCC=${CMAKE_C_COMPILER} -DFLAGS=-I${XSPE_MPFR_INCLUDE}
            "-DLIBS=${XSPE_MPFR_LIB};${XSPE_GMP_LIB}" -DSRC=${xspe_tests}/core/extdiff.c "-DARGS=100;1"
            -DOUT=${ext_cases} -P ${xspe_tests}/core/fltcases.cmake)
    set_tests_properties(core_extdiff_cases PROPERTIES FIXTURES_SETUP ext_cases)
    xspe_eval_test(core_extdiff ${XSPE_CORE} ${ext_cases} ${xspe_tests}/core/extdiff.lisp ${xspe_tests}/core/run.lisp)
    xspe_lower_test(extdiff ${XSPE_CORE} ${ext_cases} ${xspe_tests}/core/extdiff.lisp)
    set_tests_properties(core_extdiff lower_extdiff PROPERTIES FIXTURES_REQUIRED ext_cases)
endif()

# One IEEE rounding per operation where the floats are the x87's (ctilrt.h, CTIL_X87): the cases that two
# roundings get wrong (tests/lower/x87.lisp), lowered and run here and as a 32-bit i486 program; and the
# programs of lower_fltdir and lower_fltdiff as i486 programs, against their golden files.
xspe_lower_test(x87 ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/x87.lisp)
if(XSPE_HAVE_I486)
    string(REPLACE ";" "\\;" xspe_cc_i486 "-DCC=${CMAKE_C_COMPILER};-m32;-march=i486")
    foreach(t x87 fltdir fltdiff)
        if(t STREQUAL "x87")
            set(in "${XSPE_CORE};${CMAKE_CURRENT_SOURCE_DIR}/lower/x87.lisp")
        elseif(t STREQUAL "fltdir")
            set(in "${XSPE_CORE};${xspe_tests}/core/fltdir.lisp")
        else()
            set(in "${XSPE_CORE};${flt_cases};${xspe_tests}/core/fltdiff.lisp")
        endif()
        add_test(NAME lower_${t}_i486
            COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DPREFIX=${XSPE_PREFIX} ${xspe_cc_i486}
                -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
                "-DINPUT=${in}" -DNAME=${t}_i486 -DEXPECTED=${XSPE_GOLDEN_DIR}/lower_${t}.out
                -P ${xspe_tests}/lowcmp.cmake)
        set_tests_properties(lower_${t}_i486 PROPERTIES LABELS golden)
    endforeach()
    set_tests_properties(lower_fltdiff_i486 PROPERTIES FIXTURES_REQUIRED flt_cases)
endif()

# Programs for MS-DOS, run in 86Box (tests/dos/tests.cmake): registered only when 86Box and FreeDOS are given
include(${xspe_tests}/dos/tests.cmake)

# Guest memory on a 32-bit host (tools/ctil/resolute/unix/unix.h, XSPE_HOST_MEM): the window and the
# regions layouts, built -m32 where the compiler can. The floats are SSE2's here (-msse2 -mfpmath=sse):
# this test is of memory only (the x87's are lower_*_i486 above).
include(CheckCSourceCompiles)
set(CMAKE_REQUIRED_FLAGS "-m32 -msse2 -mfpmath=sse")
set(CMAKE_REQUIRED_LINK_OPTIONS -m32)
check_c_source_compiles("int main(void) { return 0; }" XSPE_HAVE_M32)
unset(CMAKE_REQUIRED_FLAGS)
unset(CMAKE_REQUIRED_LINK_OPTIONS)
if(XSPE_HAVE_M32)
    foreach(c window regions past)
        set(cc ${CMAKE_C_COMPILER} -m32 -msse2 -mfpmath=sse)
        if(c STREQUAL "regions")
            list(APPEND cc -DCTIL_MEM_REGIONS=0x18)
        endif()
        string(REPLACE ";" "\\;" cc "-DCC=${cc}")
        add_test(NAME lower_hostmem_${c}
            COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DPREFIX=${XSPE_PREFIX} ${cc}
                -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
                "-DINPUT=${XSPE_CORE};${xspe_tests}/core/hostmem-${c}.lisp;${xspe_tests}/core/hostmem.lisp"
                -DNAME=hostmem_${c} -DEXPECTED=${XSPE_GOLDEN_DIR}/lower_hostmem_${c}.out ${xspe_golden_args}
                -P ${xspe_tests}/lowcmp.cmake)
    endforeach()
    # the window's top: the program stops with the offset
    set_tests_properties(lower_hostmem_past PROPERTIES PASS_REGULAR_EXPRESSION "aborted.: kit: guest memory offset")
endif()

# Everything at once (the packages keep the areas apart).
if(XSPE_MACHINE STREQUAL "ps3")       # all.lisp names the PS3's packages
    # the plans before the recompiler, which makes its emitters from them as it loads (cmake/kit.cmake)
    set(all_lisp ${XSPE_LISP})
    list(FIND all_lisp ${PROJECT_SOURCE_DIR}/src/rec/package.lisp at)
    if(at LESS 0)
        message(FATAL_ERROR "tests/CMakeLists.txt: no src/rec/package.lisp in XSPE_LISP")
    endif()
    list(INSERT all_lisp ${at} ${isel_ppu_plans})
    xspe_eval_test(all_areas ${all_lisp} ${CMAKE_CURRENT_SOURCE_DIR}/all.lisp)
endif()
xspe_lower_test(spu ${XSPE_CORE} ${XSPE_SPU} ${CMAKE_CURRENT_SOURCE_DIR}/lower/spu.lisp)
# a decoder over one run of encoding bits dispatches once (decode-flat), against the tree it replaces
xspe_lower_test(flatdecode ${XSPE_CORE} ${XSPE_SPU} ${CMAKE_CURRENT_SOURCE_DIR}/lower/flatdecode.lisp)
# every SPU compare stepped from edge and random operands against ctil's evaluator, run while the program is lowered
xspe_lower_test(spucmp ${XSPE_CORE} ${XSPE_SPU} ${CMAKE_CURRENT_SOURCE_DIR}/lower/spucmp.lisp)
# every SPU instruction that only reads and writes registers, the same way
xspe_lower_test(spuops ${XSPE_CORE} ${XSPE_SPU} ${CMAKE_CURRENT_SOURCE_DIR}/lower/spuops.lisp)
xspe_lower_test(ppu ${XSPE_CORE} ${XSPE_PPC} ${CMAKE_CURRENT_SOURCE_DIR}/lower/ppu.lisp)
xspe_lower_test(rsx ${XSPE_CORE} ${XSPE_RSX} ${CMAKE_CURRENT_SOURCE_DIR}/lower/rsx.lisp)
xspe_lower_test(texfmt ${XSPE_CORE} ${XSPE_RSX} ${XSPE_VK_PINNED} ${CMAKE_CURRENT_SOURCE_DIR}/lower/texfmt.lisp)
# a 24-bit depth through a 32-bit float and back, every value (a D32 image for a D24 surface)
xspe_lower_test(depth24 ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/depth24.lisp)
xspe_lower_test(bytes ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/bytes.lisp)
# a loop gathering bytes big-endian, wrapping at the array's end, lowered to one load where it does not wrap
# (be_gather_rewrite in tools/ctil/src/lower.c), against the same gather unmatched
xspe_lower_test(begather ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/begather.lisp)
# a loop storing bytes big-endian, wrapping at the array's end, lowered to one store where it does not wrap
# (be_scatter_rewrite in tools/ctil/src/lower.c), against the same store unmatched
xspe_lower_test(bescatter ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/bescatter.lisp)
xspe_lower_test(case ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/case.lisp)
xspe_lower_test(recurse ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/recurse.lisp)
xspe_lower_test(mutual ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/mutual.lisp)
# define-state's table: the packages' globals and the variables named, less :except's
xspe_lower_test(state ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/state.h ${CMAKE_CURRENT_SOURCE_DIR}/lower/state.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/lower/state.c)
# a save state's open files: named by the guest's path, reopened under the fs root the state is loaded with; a
# KITSTAT1 state's host paths still reopened; a file that cannot be is said with both paths; the guest's clock goes
# on from the saved one
xspe_lower_test(statefs ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/statefs.h ${CMAKE_CURRENT_SOURCE_DIR}/lower/statefs.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/lower/statefs.c)
xspe_lower_test(condmod ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/condmod.lisp)
xspe_lower_test(wideconst ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/wideconst.lisp)
# 256-bit values of the run time (<prefix>_u256)
xspe_lower_test(wide256 ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/wide256.lisp)
xspe_lower_test(wideabs ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/wideabs.lisp)
# ASH of negative values by run-time counts; one whose result needs more
# than 128 bits must still trap
xspe_lower_test(ashneg ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/ashneg.lisp)
xspe_lower_run(lower_ashovf ashovf ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/ashovf.lisp)
set_tests_properties(lower_ashovf PROPERTIES PASS_REGULAR_EXPRESSION "integer overflow")
# the PS3 machine's lowered tests (its areas are in the build only when it is the machine)
if(XSPE_MACHINE STREQUAL "ps3")
xspe_lower_test(loader ${XSPE_CORE} ${XSPE_LIB} ${XSPE_PPC} ${XSPE_SPU} ${XSPE_RSX} ${XSPE_LV2} ${XSPE_LOADER} ${CMAKE_CURRENT_SOURCE_DIR}/lower/loader.lisp)
xspe_lower_test(png ${XSPE_CORE} ${XSPE_LIB} ${CMAKE_CURRENT_SOURCE_DIR}/lower/png.lisp)
# the HLE's host interfaces in the unix resolute: real files below a sandbox root
xspe_lower_test(hle ${XSPE_CORE} ${XSPE_LIB} ${XSPE_PPC} ${XSPE_SPU} ${XSPE_RSX} ${XSPE_LV2} ${CMAKE_CURRENT_SOURCE_DIR}/lower/hle.lisp)
set_tests_properties(lower_hle PROPERTIES ENVIRONMENT "${XSPE_ENV_PREFIX}_FS_ROOT=${CMAKE_CURRENT_BINARY_DIR}/lower/hlefs")
if(XSPE_ECL_ORACLE)
    set_tests_properties(lower_hle_ecl PROPERTIES ENVIRONMENT "${XSPE_ENV_PREFIX}_FS_ROOT=${CMAKE_CURRENT_BINARY_DIR}/lower/hlefs_ecl")
endif()
xspe_lower_test(sched ${XSPE_CORE} ${XSPE_LIB} ${XSPE_PPC} ${XSPE_SPU} ${XSPE_RSX} ${XSPE_LV2} ${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/schedprg.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/lower/sched.lisp)
# the watchdog's dump on the PS3 for a program built to livelock: each thread's state, wait, pc and last call
xspe_lower_test(stallreport ${XSPE_CORE} ${XSPE_LIB} ${XSPE_PPC} ${XSPE_SPU} ${XSPE_RSX} ${XSPE_LV2} ${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/schedprg.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/lower/stallreport.lisp)
# the PPU's time base on the deterministic scheduler: the virtual clock's, the same in every run
xspe_lower_test(timebase ${XSPE_CORE} ${XSPE_LIB} ${XSPE_PPC} ${XSPE_SPU} ${XSPE_RSX} ${XSPE_LV2} ${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/schedprg.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/lower/timebase.lisp)
# the time of the files the guest changes on the deterministic scheduler: the guest's date, the same in every run
xspe_lower_test(fstime ${XSPE_CORE} ${XSPE_LIB} ${XSPE_PPC} ${XSPE_SPU} ${XSPE_RSX} ${XSPE_LV2} ${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/schedprg.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/lower/fstime.lisp)
# the same programs in the host mode (src/sched/host.lisp): a host thread for
# each PPU thread. No ECL oracle: the reference has no threads (src/sched/hosts.lisp).
add_test(NAME lower_sched_host
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
        -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
        "-DINPUT=${XSPE_CORE};${CMAKE_CURRENT_SOURCE_DIR}/sched/hostmode.lisp;${XSPE_LIB};${XSPE_PPC};${XSPE_SPU};${XSPE_RSX};${XSPE_LV2};${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/schedprg.lisp;${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/casprg.lisp;${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/spucas.lisp;${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/spuhost.lisp;${CMAKE_CURRENT_SOURCE_DIR}/lower/schedhost.lisp"
        -DNAME=sched_host -DEXPECTED=${XSPE_GOLDEN_DIR}/lower_sched_host.out ${xspe_golden_args}
        # W's two SPUs on one watched word: either order, each line by the SPU whose mark it shows
        "-DMEMBERS=^watch: 0004023" -DMEMBERS_COUNT=2
        "-DMEMBERS_OK=by SPU 1 pc [0-9A-F]+: [0-9A-F]+ -> (5A0000)?01$|by SPU 2 pc [0-9A-F]+: [0-9A-F]+ -> (5A0000)?02$"
        -P ${xspe_tests}/lowcmp.cmake)
set_tests_properties(lower_sched_host PROPERTIES LABELS golden TIMEOUT 300)
# sched-stop-world: a fourth SPU stops the world 50 times while program F runs
add_test(NAME lower_stop_world
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
        -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
        "-DINPUT=${XSPE_CORE};${CMAKE_CURRENT_SOURCE_DIR}/sched/hostmode.lisp;${XSPE_LIB};${XSPE_PPC};${XSPE_SPU};${XSPE_RSX};${XSPE_LV2};${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/schedprg.lisp;${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/casprg.lisp;${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/spucas.lisp;${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/spuhost.lisp;${CMAKE_CURRENT_SOURCE_DIR}/lower/stopworld.lisp"
        -DNAME=stop_world -DEXPECTED=${XSPE_GOLDEN_DIR}/lower_stop_world.out ${xspe_golden_args}
        -P ${xspe_tests}/lowcmp.cmake)
set_tests_properties(lower_stop_world PROPERTIES LABELS golden TIMEOUT 300)
# the watchdog's dump on host threads: said in the run's next turn, the units at work, not parked
add_test(NAME lower_dump_host
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
        -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower/dumphost
        "-DINPUT=${XSPE_CORE};${CMAKE_CURRENT_SOURCE_DIR}/sched/hostmode.lisp;${XSPE_LIB};${XSPE_PPC};${XSPE_SPU};${XSPE_RSX};${XSPE_LV2};${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/schedprg.lisp;${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/casprg.lisp;${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/spucas.lisp;${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/spuhost.lisp;${CMAKE_CURRENT_SOURCE_DIR}/lower/dumphost.lisp"
        -P ${CMAKE_CURRENT_SOURCE_DIR}/sched/dumphost.cmake)
set_tests_properties(lower_dump_host PROPERTIES TIMEOUT 300)
xspe_lower_test(gcm ${XSPE_CORE} ${XSPE_LIB} ${XSPE_PPC} ${XSPE_SPU} ${XSPE_RSX} ${XSPE_LV2} ${CMAKE_CURRENT_SOURCE_DIR}/lower/gcm.lisp)
# cellJpgDec over the media layer on FFmpeg, in a build that has it (cmake/ffmpeg.cmake)
if(TARGET FFmpeg::avcodec)
    set(xspe_lower_media -DCTIL_HAVE_FFMPEG "-I$<TARGET_PROPERTY:FFmpeg::avutil,INTERFACE_INCLUDE_DIRECTORIES>"
        $<TARGET_FILE:FFmpeg::avcodec> $<TARGET_FILE:FFmpeg::swscale> $<TARGET_FILE:FFmpeg::avutil> -lpthread)
    foreach(l ${CMAKE_DL_LIBS})
        list(APPEND xspe_lower_media -l${l})
    endforeach()
    # as xspe_lower_run's: the compiler's list goes through a variable, unquoted
    set(args -DCTIL=$<TARGET_FILE:ctil> -DPREFIX=${XSPE_PREFIX} "${XSPE_CC_ARG}"
        -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower)
    add_test(NAME lower_jpgdec
        COMMAND ${CMAKE_COMMAND} ${args}
            "-DINPUT=${XSPE_CORE};${XSPE_LIB};${XSPE_PPC};${XSPE_SPU};${XSPE_RSX};${XSPE_LV2};${CMAKE_CURRENT_SOURCE_DIR}/lower/jpgdata.lisp;${CMAKE_CURRENT_SOURCE_DIR}/lower/jpgdec.lisp"
            "-DMEDIA=${xspe_lower_media}" -DNAME=jpgdec -DEXPECTED=${XSPE_GOLDEN_DIR}/lower_jpgdec.out
            ${xspe_golden_args} -P ${xspe_tests}/lowcmp.cmake)
    set_tests_properties(lower_jpgdec PROPERTIES LABELS golden)
endif()
endif()

# CLAUDE.md and .claude/ in ASD-STE100 (.claude/skills/ste100), the checker's own
# test, and the command guard's cases (.claude/hooks/guard.py)
find_package(Python3 COMPONENTS Interpreter QUIET)
if(Python3_Interpreter_FOUND)
    add_test(NAME claude_ste100 COMMAND ${Python3_EXECUTABLE} ${PROJECT_SOURCE_DIR}/.claude/skills/ste100/check.py --all)
    add_test(NAME claude_ste100_checker COMMAND sh ${PROJECT_SOURCE_DIR}/.claude/skills/ste100/test/test-check.sh)
    add_test(NAME claude_guard COMMAND sh ${PROJECT_SOURCE_DIR}/.claude/hooks/test-guard.sh)
    # the CI's choice of machines and heavy tests for a change (tools/ci/suite-set.py), on fixed trees
    add_test(NAME ci_suite_set COMMAND ${Python3_EXECUTABLE} ${PROJECT_SOURCE_DIR}/tools/ci/test-suite-set.py)
endif()
