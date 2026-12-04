# SPDX-License-Identifier: GPL-3.0-or-later
cmake_minimum_required(VERSION 3.28)
project(xspe LANGUAGES C)

if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
    # ctil evaluates the whole description at build time: build it optimised
    set(CMAKE_BUILD_TYPE RelWithDebInfo CACHE STRING "Build type" FORCE)
endif()

set(CMAKE_C_STANDARD 99)
set(CMAKE_C_STANDARD_REQUIRED ON)
set(CMAKE_C_EXTENSIONS OFF)

enable_testing()
include(cmake/deps.cmake)

# A build is made for the system that builds it (README, docs/design.md): every C target, and
# the C the tests and scripts compile from generated code, use the host CPU's full ISA.
set(XSPE_NATIVE_CFLAGS -march=native -mtune=native CACHE STRING "C flags for the building system's CPU")
include(CheckCCompilerFlag)
list(JOIN XSPE_NATIVE_CFLAGS " " xspe_native)
check_c_compiler_flag("${xspe_native}" XSPE_NATIVE_CFLAGS_OK)
if(NOT XSPE_NATIVE_CFLAGS_OK)
    message(FATAL_ERROR "${CMAKE_C_COMPILER} does not take XSPE_NATIVE_CFLAGS (${xspe_native})")
endif()
add_compile_options(${XSPE_NATIVE_CFLAGS})
# IEEE float operations stay one rounding each: never contracted into fused multiply-adds, which
# the native ISA has (docs/float.md); the tests' own compiles of generated C say it too
add_compile_options(-ffp-contract=off)

# the C prefix of the code ctil emits (ctil --prefix; tests/prefix.cmake)
set(XSPE_PREFIX kit CACHE STRING "the C prefix of the generated code and the resolutes")
# the Vulkan limits: <build>/gen/vklimits.{lisp,h} (XSPE_VK_LIMITS, XSPE_VK_API, XSPE_VK_GPU)
include(cmake/vklimits.cmake)
# the building CPU's x86-64 features and cost model: <build>/gen/hostcpu.{lisp,h} (XSPE_X86_FEATURES)
include(cmake/hostcpu.cmake)
# the building GPU's cost model (XSPE_COST_GPU=auto), from the Vulkan device above
include(cmake/hostgpu.cmake)

# the C compiler as scripts and tests run it on generated C (-DCC=${XSPE_CC}: a list),
# with the build's headers (<build>/gen/vklimits.h)
set(XSPE_CC ${CMAKE_C_COMPILER} ${XSPE_NATIVE_CFLAGS} -I${XSPE_GEN_DIR})
# ... as one -DCC= argument: ${XSPE_CC_ARG} in add_test, "${XSPE_CC_ARG}" in set() of a list
string(REPLACE ";" "\\;" xspe_cc_escaped "${XSPE_CC}")
set(XSPE_CC_ARG "-DCC=${xspe_cc_escaped}")

# ctil (Clisp TranspILer): the build-time transpiler (Common Lisp machine description -> C99)
add_subdirectory(tools/ctil)
# Horizon's tables from a ScarletNX tree (XSPE_SCARLETNX_DIR), before the binary that loads them;
include(cmake/horizon.cmake)
# the Vita's NID table from the same tree (XSPE_SCARLETNX_DIR)
include(cmake/vita.cmake)
include(cmake/kit.cmake)
# the MS-DOS loader XSPE.COM (XSPE_PLATFORM=dos programs run under it)
add_subdirectory(tools/dosload)
if(XSPE_REGEN)
    add_subdirectory(tools/spvgen)
    add_subdirectory(tools/sdmgen)
    add_subdirectory(tools/gcngen)
    add_subdirectory(tools/vdgen)
    add_subdirectory(tools/vkgen)
    add_subdirectory(tools/rvgen)
    add_subdirectory(tools/sailscaf)
    add_subdirectory(tools/mipsgen)
    add_subdirectory(tools/m68kgen)
    add_subdirectory(tools/shgen)
    set(XSPE_UCAS_DIR "" CACHE PATH "a ucas checkout, for tools/costgen (the cost models)")
    if(XSPE_UCAS_DIR)
        add_subdirectory(tools/costgen)
    endif()
endif()
# the C compiler to the C bitcode (tools/xcc): not built by default
option(XSPE_BUILD_XCC "build tools/xcc, the C compiler to the C bitcode of src/isa/cbc" OFF)
if(XSPE_BUILD_XCC)
    add_subdirectory(tools/xcc)
endif()
add_subdirectory(tests)
