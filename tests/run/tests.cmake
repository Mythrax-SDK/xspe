# SPDX-License-Identifier: GPL-3.0-or-later
# An emulator binary and SIGTERM (stop.lisp, stop.cmake): it ends, from its
# run loop or, when the run is stuck, after its grace period. A paced run
# (pace.lisp, pace.cmake) says whether it kept up with real time. Linked like the
# kit (the vulkan resolute), so only where Vulkan's headers and library are.
find_library(XSPE_VULKAN_LIB vulkan)
if(XSPE_VULKAN_INCLUDE AND XSPE_VULKAN_LIB)
    add_test(NAME run_stop
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${XSPE_CORE};${XSPE_LIB};${XSPE_SPIRV};${XSPE_VK};${XSPE_PRESENT};${XSPE_RUN};${CMAKE_CURRENT_LIST_DIR}/stop.lisp"
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/stop -P ${CMAKE_CURRENT_LIST_DIR}/stop.cmake)
    set_tests_properties(run_stop PROPERTIES TIMEOUT 300)
    # the watchdog: a run with no new frame gets its stall dump once, and goes on
    add_test(NAME run_watchdog
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${XSPE_CORE};${XSPE_LIB};${XSPE_SPIRV};${XSPE_VK};${XSPE_PRESENT};${XSPE_RUN};${CMAKE_CURRENT_LIST_DIR}/watchdog.lisp"
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/watchdog -P ${CMAKE_CURRENT_LIST_DIR}/watchdog.cmake)
    set_tests_properties(run_watchdog PROPERTIES TIMEOUT 300)
    # a paced run's line: kept up, or fell behind with the fraction of real speed; none when deterministic
    add_test(NAME run_pace
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${XSPE_CORE};${XSPE_LIB};${XSPE_SPIRV};${XSPE_VK};${XSPE_PRESENT};${XSPE_RUN};${CMAKE_CURRENT_LIST_DIR}/pace.lisp"
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/pace -P ${CMAKE_CURRENT_LIST_DIR}/pace.cmake)
    set_tests_properties(run_pace PROPERTIES TIMEOUT 300)
    # a shot that writes nothing says so; a window wanted from a build without SDL3 is refused
    add_test(NAME run_shot
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${XSPE_CORE};${XSPE_LIB};${XSPE_SPIRV};${XSPE_VK};${XSPE_PRESENT};${XSPE_RUN};${CMAKE_CURRENT_LIST_DIR}/watchdog.lisp"
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/shot -P ${CMAKE_CURRENT_LIST_DIR}/shot.cmake)
    set_tests_properties(run_shot PROPERTIES TIMEOUT 300)
endif()
