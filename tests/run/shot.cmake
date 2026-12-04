# SPDX-License-Identifier: GPL-3.0-or-later
# A shot that writes nothing says so (src/run/machine.lisp): --shot at the
# end and the control mode's shot, with --no-gpu, name the file and why; and
# a run that wants a window (neither --headless nor --no-gpu) from a binary
# built without SDL3, with a display there, is refused with the build switch
# named. The binary is the watchdog test's machine (watchdog.lisp), built
# without SDL3.
# cmake -DCTIL=... -DCC=... -DRT=<resolute dir> -DVKINC=... -DVKLIB=... -DINPUT="files" -DOUT=dir -P shot.cmake
include(${CMAKE_CURRENT_LIST_DIR}/../prefix.cmake)
file(MAKE_DIRECTORY ${OUT})
execute_process(COMMAND ${CTIL} --emit ${OUT}/shot.c -R unix,vulkan ${ctil_prefix} ${INPUT}
    ERROR_VARIABLE err RESULT_VARIABLE rc)
if(NOT rc EQUAL 0)
    message(FATAL_ERROR "ctil --emit failed: ${err}")
endif()
set(flags -std=c99 -ffp-contract=off -O2 -Wall -Wextra -Werror -Wno-unused-variable -Wno-unused-label -Wno-unused-parameter
    -Wno-unused-function -Wno-unused-but-set-variable ${cc_prefix})
execute_process(COMMAND ${CC} ${flags} -I${RT}/common -I${RT}/unix -I${RT}/vulkan -I${VKINC}
        ${OUT}/shot.c ${RT}/unix/unix.c ${RT}/unix/media.c ${RT}/vulkan/vulkan.c ${RT}/vulkan/present.c ${VKLIB} -lm -pthread
        -o ${OUT}/shot
    ERROR_VARIABLE err RESULT_VARIABLE rc)
if(NOT rc EQUAL 0)
    message(FATAL_ERROR "compiling the binary failed: ${err}")
endif()
set(failed "")
# --shot at the end
file(REMOVE ${OUT}/kit-shot.ppm)
execute_process(COMMAND ${OUT}/shot --no-gpu --insns 1000 --shot image WORKING_DIRECTORY ${OUT}
    OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc TIMEOUT 60)
if(NOT "${out}${err}" MATCHES "run: shot kit-shot.ppm not written: --no-gpu, so no presenter holds a frame"
   OR "${out}${err}" MATCHES "run: shot kit-shot.ppm\n" OR EXISTS ${OUT}/kit-shot.ppm)
    string(APPEND failed "\n  --shot with --no-gpu (exit ${rc}):\n${out}${err}")
endif()
# the control mode's shot
file(WRITE ${OUT}/commands.txt "shot\nquit\n")
execute_process(COMMAND ${OUT}/shot --no-gpu --control image WORKING_DIRECTORY ${OUT} INPUT_FILE ${OUT}/commands.txt
    OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc TIMEOUT 60)
if(NOT "${out}${err}" MATCHES "error: shot kit-shot.ppm not written: --no-gpu, so no presenter holds a frame"
   OR "${out}${err}" MATCHES "ok shot" OR EXISTS ${OUT}/kit-shot.ppm)
    string(APPEND failed "\n  the control mode's shot with --no-gpu (exit ${rc}):\n${out}${err}")
endif()
# a window wanted from a build without SDL3, a display there: refused, exit 2
execute_process(COMMAND ${CMAKE_COMMAND} -E env DISPLAY=:99 ${OUT}/shot --insns 1000 image WORKING_DIRECTORY ${OUT}
    OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc TIMEOUT 60)
if(NOT rc EQUAL 2 OR NOT "${out}${err}" MATCHES "run: refused: a display is there and this binary has no window, built without SDL3 [(]XSPE_WITH_SDL3=OFF, or SDL3 not found[)]; give --headless or --no-gpu, or build it with SDL3")
    string(APPEND failed "\n  a window wanted without SDL3 (exit ${rc}, wanted 2):\n${out}${err}")
endif()
if(failed)
    message(FATAL_ERROR "the shots:${failed}")
endif()
message("the shots: said, and the window refused")
