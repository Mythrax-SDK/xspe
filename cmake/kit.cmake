# SPDX-License-Identifier: GPL-3.0-or-later
# The emulator binary (docs/run.md): ctil lowers the build's machine, the
# recompiler, the presenter and the machine's entry (XSPE_MAIN) to one C
# file, compiled with the unix and vulkan resolutes (and sdl3 when SDL 3 is
# installed: the window, input, audio). The target and the binary are
# named after the C prefix (XSPE_PREFIX, default kit).
include(${PROJECT_SOURCE_DIR}/src/files.cmake)
string(TOUPPER ${XSPE_PREFIX} xspe_env_prefix)
set(xspe_rt ${PROJECT_SOURCE_DIR}/tools/ctil/resolute)

find_path(XSPE_VULKAN_INCLUDE vulkan/vulkan.h)
find_library(XSPE_VULKAN_LIB vulkan)
find_path(XSPE_SDL3_INCLUDE SDL3/SDL.h)
find_library(XSPE_SDL3_LIBRARY SDL3)
option(XSPE_WITH_SDL3 "the binary opens a window, reads input and plays audio with SDL 3" ON)
option(XSPE_WITH_FFMPEG "the media layer decodes the consoles' audio and pictures with FFmpeg, built from the source cpmfile.json pins (cmake/ffmpeg.cmake)" ON)

option(XSPE_WITH_VULKAN "the binary has the Vulkan presenter (OFF: tools/ctil/resolute/nogpu, runs with --no-gpu only)" ON)
set(XSPE_HOST_C_FLAGS)
set(XSPE_HOST_LINK_FLAGS)
if(XSPE_HOST STREQUAL "i386")
    include(${PROJECT_SOURCE_DIR}/cmake/i386host.cmake)
endif()
# MS-DOS (XSPE_PLATFORM=dos): the dos resolute, a freestanding ELF for the loader XSPE.COM
if(XSPE_PLATFORM STREQUAL "dos")
    include(${PROJECT_SOURCE_DIR}/cmake/dosplat.cmake)
    set(xspe_resolutes dos,vulkan)
else()
    set(xspe_resolutes unix,vulkan)
endif()

if(XSPE_HOST_MISSING)
    # src/files.cmake warned what the host lacks
    message(STATUS "XSPE_HOST=${XSPE_HOST} is incomplete: the emulator binary is not built")
elseif(NOT XSPE_WITH_VULKAN OR (XSPE_VULKAN_INCLUDE AND XSPE_VULKAN_LIB))
    set(kit_c ${CMAKE_BINARY_DIR}/${XSPE_PREFIX}.c)
    set(kit_lisp ${XSPE_LISP})
    # the PPU -> x86-64 plans, searched once per change of what they depend on
    # (cmake/isplans.cmake) and loaded before the recompiler makes its emitters
    if("ppcx86" IN_LIST xspe_isel_host_pairs)
        # the x86-64 tiles they are searched with, made once (cmake/x86tiles.lisp): making them
        # samples every flag pair
        set(kit_tiles ${XSPE_GEN_DIR}/x86tiles.lisp)
        set(kit_tiles_in ${XSPE_CORE} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86})
        add_custom_command(OUTPUT ${kit_tiles}
            COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> "-DINPUT=${kit_tiles_in}"
                -DSCRIPT=${PROJECT_SOURCE_DIR}/cmake/x86tiles.lisp -DOUT=${kit_tiles}
                -P ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
            DEPENDS ctil ${kit_tiles_in} ${PROJECT_SOURCE_DIR}/cmake/x86tiles.lisp ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
                ${PROJECT_SOURCE_DIR}/tools/ctil/lisp/prelude.lisp
            COMMENT "isel: the x86-64 tiles"
            VERBATIM)
        set(kit_plans ${XSPE_GEN_DIR}/ppcx86pl.lisp)
        set(kit_plans_in ${XSPE_CORE} ${XSPE_PPC} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${kit_tiles} ${XSPE_ISEL_PPCX86})
        add_custom_command(OUTPUT ${kit_plans}
            COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> "-DINPUT=${kit_plans_in}"
                -DSCRIPT=${PROJECT_SOURCE_DIR}/cmake/isplans.lisp -DOUT=${kit_plans}
                -P ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
            DEPENDS ctil ${kit_plans_in} ${PROJECT_SOURCE_DIR}/cmake/isplans.lisp ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
                ${PROJECT_SOURCE_DIR}/tools/ctil/lisp/prelude.lisp
            COMMENT "isel: the PPU -> x86-64 plans"
            VERBATIM)
        list(FIND kit_lisp ${PROJECT_SOURCE_DIR}/src/rec/package.lisp at)
        if(at LESS 0)
            message(FATAL_ERROR "kit.cmake: no src/rec/package.lisp in XSPE_LISP")
        endif()
        list(INSERT kit_lisp ${at} ${kit_plans})
    endif()
    # the AArch32 -> x86-64 plans, the same way, searched in parts at once
    # (src/isel/a32x86.lisp, DUMP-A32-X86-TILINGS's SHARD)
    if("a32x86" IN_LIST xspe_isel_host_pairs)
        set(a32_shards 3)
        set(a32_plans)
        set(a32_plans_in ${XSPE_CORE} ${XSPE_A32} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86}
            ${PROJECT_SOURCE_DIR}/src/isel/a32x86.lisp)
        math(EXPR a32_last "${a32_shards} - 1")
        foreach(k RANGE ${a32_last})
            set(out ${XSPE_GEN_DIR}/a32x86pl${k}.lisp)
            set(script ${XSPE_GEN_DIR}/a32x86pl${k}.in.lisp)
            file(WRITE ${script} "(in-package :isel)\n(dump-a32-x86-tilings ${k} ${a32_shards})\n")
            add_custom_command(OUTPUT ${out}
                COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> "-DINPUT=${a32_plans_in}"
                    -DSCRIPT=${script} -DOUT=${out} -P ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
                DEPENDS ctil ${a32_plans_in} ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
                    ${PROJECT_SOURCE_DIR}/tools/ctil/lisp/prelude.lisp
                COMMENT "isel: the AArch32 -> x86-64 plans, part ${k}"
                VERBATIM)
            list(APPEND a32_plans ${out})
        endforeach()
        list(FIND kit_lisp ${PROJECT_SOURCE_DIR}/src/rec/package.lisp at)
        if(at LESS 0)
            message(FATAL_ERROR "kit.cmake: no src/rec/package.lisp in XSPE_LISP")
        endif()
        list(INSERT kit_lisp ${at} ${a32_plans})
    endif()
    add_custom_command(OUTPUT ${kit_c}
        COMMAND $<TARGET_FILE:ctil> --emit ${kit_c} -R ${xspe_resolutes} --prefix ${XSPE_PREFIX} ${kit_lisp} ${XSPE_MAIN}
        DEPENDS ctil vk_limits ${kit_lisp} ${XSPE_MAIN} ${PROJECT_SOURCE_DIR}/tools/ctil/lisp/prelude.lisp
        COMMENT "ctil: the ${XSPE_MACHINE} machine to C"
        VERBATIM)
    if(XSPE_PLATFORM STREQUAL "dos")
        dos_kit_target(${kit_c})
        return()
    endif()
    if(XSPE_WITH_VULKAN)
        set(xspe_gpu_rt ${xspe_rt}/vulkan/vulkan.c ${xspe_rt}/vulkan/present.c)
    else()
        set(xspe_gpu_rt ${xspe_rt}/nogpu/nogpu.c)
    endif()
    add_executable(${XSPE_PREFIX} ${kit_c} ${xspe_rt}/unix/unix.c ${xspe_rt}/unix/media.c ${xspe_gpu_rt})
    target_compile_options(${XSPE_PREFIX} PRIVATE ${XSPE_HOST_C_FLAGS})
    target_link_options(${XSPE_PREFIX} PRIVATE ${XSPE_HOST_LINK_FLAGS})
    # the generated C: functions and variables it does not use are normal
    set_source_files_properties(${kit_c} PROPERTIES COMPILE_OPTIONS
        "-Wno-unused-variable;-Wno-unused-label;-Wno-unused-parameter;-Wno-unused-function;-Wno-unused-but-set-variable")
    target_compile_definitions(${XSPE_PREFIX} PRIVATE CTIL_PREFIX=${XSPE_PREFIX}
        "CTIL_ENV_PREFIX=\"${xspe_env_prefix}_\"")
    target_include_directories(${XSPE_PREFIX} PRIVATE ${xspe_rt}/common ${xspe_rt}/unix ${xspe_rt}/vulkan
        ${XSPE_GEN_DIR})
    if(XSPE_WITH_VULKAN)
        target_include_directories(${XSPE_PREFIX} PRIVATE ${XSPE_VULKAN_INCLUDE})
    endif()
    # XSPE_NATIVE_CFLAGS come with add_compile_options (a build is for the system it is made on)
    target_compile_options(${XSPE_PREFIX} PRIVATE -O2 -Wall -Wextra)
    if(XSPE_VK_LIMITS STREQUAL "device")
        # the GPU the build's limits come from is the one the binary opens
        target_compile_definitions(${XSPE_PREFIX} PRIVATE CTIL_VK_GPU=${XSPE_VK_GPU})
    endif()
    add_dependencies(${XSPE_PREFIX} vk_limits)
    # the unix resolute's host threads (src/sched, XSPE_THREADS_HOST)
    find_package(Threads REQUIRED)
    if(XSPE_WITH_VULKAN)
        target_link_libraries(${XSPE_PREFIX} PRIVATE ${XSPE_VULKAN_LIB})
    endif()
    target_link_libraries(${XSPE_PREFIX} PRIVATE m Threads::Threads)
    if(XSPE_WITH_FFMPEG)
        # the media layer's decoders (tools/ctil/resolute/unix/media.c)
        if(NOT DEFINED CPM_SOURCE_CACHE AND DEFINED ENV{CPM_SOURCE_CACHE})
            set(CPM_SOURCE_CACHE "$ENV{CPM_SOURCE_CACHE}" CACHE PATH "Directory to download CPM dependencies")
        endif()
        list(APPEND CMAKE_MODULE_PATH "${PROJECT_SOURCE_DIR}/cmake/cpmutil")
        include(CPMUtil)
        AddJsonPackage(NAME ffmpeg DOWNLOAD_ONLY FORCE_BUNDLED_PACKAGE ON)
        include(${PROJECT_SOURCE_DIR}/cmake/ffmpeg.cmake)
        target_compile_definitions(${XSPE_PREFIX} PRIVATE CTIL_HAVE_FFMPEG)
        target_link_libraries(${XSPE_PREFIX} PRIVATE FFmpeg::avcodec FFmpeg::swscale)
    endif()
    if(XSPE_WITH_SDL3 AND XSPE_SDL3_INCLUDE AND XSPE_SDL3_LIBRARY)
        target_sources(${XSPE_PREFIX} PRIVATE ${xspe_rt}/sdl3/sdl3.c)
        target_compile_definitions(${XSPE_PREFIX} PRIVATE CTIL_HAVE_SDL3)
        target_include_directories(${XSPE_PREFIX} PRIVATE ${xspe_rt}/sdl3 ${XSPE_SDL3_INCLUDE})
        target_link_libraries(${XSPE_PREFIX} PRIVATE ${XSPE_SDL3_LIBRARY})
    endif()
else()
    message(STATUS "no Vulkan headers or loader: the emulator binary is not built")
endif()
