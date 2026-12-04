# SPDX-License-Identifier: GPL-3.0-or-later
# The presenter: a hand-built RSX frame through it, against the reference
# device and Vulkan (golden output), and lowered with the vulkan resolute
# on the real device (pixels of the shown frame against gpu.out); the PS1
# GPU's primitives through its exact rasterizer against the reference.
set(present_t ${CMAKE_CURRENT_LIST_DIR})
# the device layer's byte-swapping copy against its byte-by-byte reference (no device needed)
add_test(NAME present_swapcopy
    COMMAND ${CMAKE_COMMAND} ${XSPE_CC_ARG} -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DT=${present_t}
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/present -P ${present_t}/swapcopy.cmake)
# the driver table (tools/ctil/resolute/vulkan/bans.h) against stand-in devices (no device needed)
add_test(NAME present_bans
    COMMAND ${CMAKE_COMMAND} ${XSPE_CC_ARG} -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DT=${present_t}
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/present -P ${present_t}/bans.cmake)
# the RSX frame tests load the PS3 machine's areas (XSPE_PS3): in a PS3 build only
if(XSPE_MACHINE STREQUAL "ps3")
    set(present_rsx ON)
else()
    set(present_rsx OFF)
endif()
set(present_lisp ${XSPE_CORE} ${XSPE_RSX} ${XSPE_SPIRV} ${XSPE_VK} ${XSPE_PRESENT} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV} ${XSPE_ISEL_RSXSPV}
    ${XSPE_ISEL_RSXVK} ${XSPE_PS3})
if(present_rsx)
    set(present_lisp_pinned ${XSPE_CORE} ${XSPE_RSX} ${XSPE_SPIRV} ${XSPE_VK_PINNED} ${XSPE_PRESENT} ${XSPE_ISEL_CORE}
        ${XSPE_ISEL_SPV} ${XSPE_ISEL_RSXSPV} ${XSPE_ISEL_RSXVK} ${XSPE_PS3})
    xspe_eval_test(present_trace ${present_lisp_pinned} ${present_t}/frame.lisp ${present_t}/trace.lisp)
    # a target whose surface format has no Vulkan format, named (noformat.lisp)
    xspe_eval_test(present_noformat ${present_lisp_pinned} ${present_t}/noformat.lisp)
    # each draw's textures bound without push descriptors (textrace.lisp)
    xspe_eval_test(present_textrace ${present_lisp_pinned} ${present_t}/texgpu.lisp ${present_t}/textrace.lisp)
    # a masked colour clear: a draw with a colour write mask (clearmask.lisp)
    xspe_eval_test(present_cleartrace ${present_lisp_pinned} ${present_t}/clearmask.lisp ${present_t}/clearmasktrace.lisp)
    # a texture whose format has no Vulkan format: drawn without it, counted, said once (notexformat.lisp)
    xspe_eval_test(present_notexformat ${present_lisp_pinned} ${present_t}/notexformat.lisp)
    # a depth format of the spec's "one of", the device's picked at open (depthpick.lisp)
    xspe_eval_test(present_depthpick ${present_lisp_pinned} ${present_t}/depthpick.lisp)
    # the pipeline cache: retired pipelines destroyed when the next frame begins
    xspe_eval_test(present_cache ${present_lisp_pinned} ${present_t}/cache.lisp)
endif()

find_library(XSPE_VULKAN_LIB vulkan)
if(XSPE_VULKAN_INCLUDE AND XSPE_VULKAN_LIB AND present_rsx)
    add_test(NAME present_gpu
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DPREFIX=${XSPE_PREFIX} ${XSPE_VK_PINNED_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${present_lisp_pinned};${present_t}/frame.lisp" -DEXPECTED=${present_t}/gpu.out
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/present -P ${present_t}/gpu.cmake)
    set_tests_properties(present_gpu PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # textures, vertex formats, render to texture, write-back (texgpu.lisp)
    add_test(NAME present_texgpu
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DPREFIX=${XSPE_PREFIX} ${XSPE_VK_PINNED_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${present_lisp_pinned};${present_t}/texgpu.lisp" -DEXPECTED=${PROJECT_SOURCE_DIR}/tests/golden/present_texgpu.out
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/texgpu -P ${present_t}/gpu.cmake)
    set_tests_properties(present_texgpu PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # the DXT formats with random interpolated blocks: the CPU decode under the pinned spec limits (texbc.lisp)
    add_test(NAME present_texbc
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DPREFIX=${XSPE_PREFIX} ${XSPE_VK_PINNED_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${present_lisp_pinned};${present_t}/texbc.lisp;${present_t}/texgpu.lisp"
            -DEXPECTED=${PROJECT_SOURCE_DIR}/tests/golden/present_texbc.out
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/texbc -P ${present_t}/gpu.cmake)
    set_tests_properties(present_texbc PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # the masked clear's pixels: the channels it masks keep the first clear's (clearmask.lisp)
    add_test(NAME present_cleargpu
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DPREFIX=${XSPE_PREFIX} ${XSPE_VK_PINNED_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${present_lisp_pinned};${present_t}/clearmask.lisp" -DEXPECTED=${PROJECT_SOURCE_DIR}/tests/golden/present_cleargpu.out
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/cleargpu -P ${present_t}/gpu.cmake)
    set_tests_properties(present_cleargpu PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # a viewport over a space of its own: positions outside [-1, 1] drawn, cut at the clip (viewport.lisp)
    add_test(NAME present_viewgpu
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DPREFIX=${XSPE_PREFIX} ${XSPE_VK_PINNED_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${present_lisp_pinned};${present_t}/viewport.lisp" -DEXPECTED=${PROJECT_SOURCE_DIR}/tests/golden/present_viewgpu.out
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/viewgpu -P ${present_t}/gpu.cmake)
    set_tests_properties(present_viewgpu PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
endif()
if(XSPE_VULKAN_INCLUDE AND XSPE_VULKAN_LIB)
    # the PS1 GPU's random command streams drawn by the exact compute rasterizer against its
    # reference rasterizer, VRAM compared (raster.lisp); a validation layer's message fails it
    add_test(NAME present_raster
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${XSPE_CORE};${XSPE_SPIRV};${XSPE_VK};${XSPE_PRESENT};${XSPE_PSXGPU};${present_t}/raster.lisp"
            -DEXPECTED=${present_t}/raster.out -DOUT=${CMAKE_CURRENT_BINARY_DIR}/raster -DVALIDATE=ON
            -P ${present_t}/gpu.cmake)
    set_tests_properties(present_raster PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # the device layer with the SDL3 window compiles; SDL3 audio out plays
    find_path(XSPE_SDL3_INCLUDE SDL3/SDL.h)
    find_library(XSPE_SDL3_LIBRARY SDL3)
    if(XSPE_SDL3_INCLUDE AND XSPE_SDL3_LIBRARY)
        get_filename_component(sdl3_libdir ${XSPE_SDL3_LIBRARY} DIRECTORY)
        add_test(NAME present_sdl3
            COMMAND ${CMAKE_COMMAND} ${XSPE_CC_ARG} -DPREFIX=${XSPE_PREFIX} -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute
                -DVKINC=${XSPE_VULKAN_INCLUDE} -DSDLINC=${XSPE_SDL3_INCLUDE} -DSDLLIB=${sdl3_libdir}
                -DT=${present_t} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/present -P ${present_t}/sdl3.cmake)
    endif()
endif()
