# SPDX-License-Identifier: GPL-3.0-or-later
# dosplat.cmake: the emulator binary for MS-DOS (XSPE_PLATFORM=dos, XSPE_HOST=i386), included by
# cmake/kit.cmake in place of the unix binary. The machine is lowered with the dos resolute
# (tools/ctil/resolute/dos: ctil -R dos,vulkan, the vulkan declarations kept for the presenter's
# calls, which nogpu.c answers), compiled freestanding for XSPE_I386_MARCH and linked by ld.lld to
# a static i386 ELF at 0x400000: <build>/<prefix>.elf, which the loader XSPE.COM runs
# (tools/dosload/README.md). Guest memory is one window (XSPE_HOST_MEM=window, at most 1 GiB, at
# 0x40000000). No SDL 3, FFmpeg, Vulkan or host threads (cmake/switch.cmake turns them off).
# dos_kit_target(<kit.c>): the target ${XSPE_PREFIX}.
if(NOT CMAKE_C_COMPILER_ID MATCHES "Clang")
    message(FATAL_ERROR "XSPE_PLATFORM=dos needs clang (its -m32 freestanding output and ld.lld): ${CMAKE_C_COMPILER_ID}")
endif()
find_program(XSPE_LLD NAMES ld.lld ld.lld-19 ld.lld-18)
if(NOT XSPE_LLD)
    message(FATAL_ERROR "XSPE_PLATFORM=dos needs ld.lld (XSPE_LLD)")
endif()
if(NOT XSPE_HOST_MEM STREQUAL "window" OR XSPE_HOST_MEM_WINDOW GREATER 1073741824)
    message(FATAL_ERROR "XSPE_PLATFORM=dos: guest memory is one window of at most 1 GiB "
        "(XSPE_HOST_MEM=window, XSPE_HOST_MEM_WINDOW <= 1073741824)")
endif()
set(XSPE_DOS_LIBDIR /usr/lib32 CACHE PATH "the 32-bit libm.a and libcompiler_rt.a a DOS binary links (FreeBSD: /usr/lib32)")

function(dos_kit_target kit_c)
    set(rt ${PROJECT_SOURCE_DIR}/tools/ctil/resolute)
    add_executable(${XSPE_PREFIX} ${kit_c} ${rt}/dos/dos.c ${rt}/dos/dosrt.c ${rt}/dos/vdpci.c ${rt}/nogpu/nogpu.c)
    set_target_properties(${XSPE_PREFIX} PROPERTIES SUFFIX .elf)
    set_source_files_properties(${kit_c} PROPERTIES COMPILE_OPTIONS
        "-Wno-unused-variable;-Wno-unused-label;-Wno-unused-parameter;-Wno-unused-function;-Wno-unused-but-set-variable")
    # (after the native flags of add_compile_options: the last -march is the one the compiler takes)
    target_compile_options(${XSPE_PREFIX} PRIVATE -m32 -march=${XSPE_I386_MARCH} -ffreestanding -fno-pic
        -fno-stack-protector -O2 -Wall -Wextra)
    target_compile_definitions(${XSPE_PREFIX} PRIVATE CTIL_PREFIX=${XSPE_PREFIX}
        "CTIL_ENV_PREFIX=\"${xspe_env_prefix}_\"" CTIL_MEM_WINDOW=${XSPE_HOST_MEM_WINDOW}u)
    target_include_directories(${XSPE_PREFIX} PRIVATE ${rt}/dos ${rt}/unix ${rt}/common ${rt}/vulkan ${XSPE_GEN_DIR})
    target_link_options(${XSPE_PREFIX} PRIVATE -m32 -nostdlib -static -fuse-ld=lld --ld-path=${XSPE_LLD}
        -Wl,-e,_start -Wl,--image-base=0x400000 -Wl,-z,max-page-size=4096 -Wl,-z,norelro -Wl,--no-dynamic-linker)
    target_link_libraries(${XSPE_PREFIX} PRIVATE ${XSPE_DOS_LIBDIR}/libm.a ${XSPE_DOS_LIBDIR}/libcompiler_rt.a)
    add_dependencies(${XSPE_PREFIX} vk_limits)
endfunction()
