# SPDX-License-Identifier: GPL-3.0-or-later
# Lower a description with ctil --emit -R dos, make it a program for the loader XSPE.COM
# (tools/dosload/dosprog.cmake), run it in 86Box under FreeDOS (tools/dosload/dos86.py), and compare
# what it wrote to port 0xE9 (its console) with the golden file EXPECTED (-DACCEPT=ON writes it;
# tests/goldcmp.cmake). The loader's report lines ("xspe-dos: ...") and 86Box's exit line are not
# compared; the exit status must be STATUS (default 0).
# cmake -DCTIL=... -DCC=... -DLLD=... -DLIBDIR=... -DRT=<resolute dir> -DLOADER=XSPE.COM
#       -DDOS86=dos86.py -DPYTHON=... -DBOX=86Box -DROMS=<86Box roms> -DFREEDOS=<FD14-LiteUSB.zip>
#       -DCACHE=<disk folder> -DOUT=<dir> -DNAME=... -DINPUT="a;b" -DEXPECTED=<golden>
#       [-DARGS="a;b"] [-DDATA="file;..."] [-DENVS="NAME=V;..."] [-DSTATUS=n] [-DTIMEOUT=s] -P doscmp.cmake
include(${CMAKE_CURRENT_LIST_DIR}/prefix.cmake)
include(${CMAKE_CURRENT_LIST_DIR}/goldcmp.cmake)
include(${CMAKE_CURRENT_LIST_DIR}/../tools/dosload/dosprog.cmake)
file(MAKE_DIRECTORY ${OUT})
if(NOT STATUS)
    set(STATUS 0)
endif()
if(NOT TIMEOUT)
    set(TIMEOUT 900)
endif()
execute_process(COMMAND ${CTIL} --emit ${OUT}/${NAME}.c -R dos ${ctil_prefix} ${INPUT}
    ERROR_VARIABLE err RESULT_VARIABLE rc)
if(NOT rc EQUAL 0)
    message(FATAL_ERROR "ctil --emit failed: ${err}")
endif()
dos_program(${OUT}/${NAME}.elf ${CC} ${LLD} ${RT} ${LIBDIR} ${cc_prefix} -DCTIL_MEM_WINDOW=0x40000000u
    -Wall -Wextra -Werror -Wno-unused-variable -Wno-unused-label -Wno-unused-parameter -Wno-unused-function
    -Wno-unused-but-set-variable -- ${OUT}/${NAME}.c)
set(run_args)
foreach(d ${DATA})
    list(APPEND run_args --data ${d})
endforeach()
foreach(e ${ENVS})
    list(APPEND run_args --env ${e})
endforeach()
execute_process(COMMAND ${CMAKE_COMMAND} -E env XSPE_86BOX=${BOX} XSPE_86BOX_ROMS=${ROMS} FREEDOS_ZIP=${FREEDOS}
        XSPE_DOS_CACHE=${CACHE}
        ${PYTHON} ${DOS86} --out ${OUT}/${NAME}.run --loader ${LOADER} --prog ${OUT}/${NAME}.elf
        --timeout ${TIMEOUT} ${run_args} -- ${ARGS}
    OUTPUT_VARIABLE run_out ERROR_VARIABLE run_err RESULT_VARIABLE rc)
if(NOT EXISTS ${OUT}/${NAME}.run/con.txt)
    message(FATAL_ERROR "86Box left no console (${rc}): ${run_out}${run_err}")
endif()
file(READ ${OUT}/${NAME}.run/con.txt con)
string(REPLACE "\r" "" con "${con}")
string(REGEX REPLACE "(^|\n)xspe-dos: [^\n]*" "" con "${con}")
string(REGEX REPLACE "\n*\\[86Box: exit [0-9]+ at port 0xEA\\]\n*$" "\n" con "${con}")
string(REGEX REPLACE "^\n+" "" con "${con}")
string(REGEX REPLACE "\n\n+$" "\n" con "${con}")
if(NOT rc EQUAL STATUS)
    message(FATAL_ERROR "the DOS program ended with ${rc}, not ${STATUS} (124: the time ran out):\n${con}\n${run_out}${run_err}")
endif()
golden_check("${con}" "${EXPECTED}")
