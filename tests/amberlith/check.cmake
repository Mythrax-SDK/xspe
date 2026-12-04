# SPDX-License-Identifier: GPL-3.0-or-later
# tests/amberlith/disc.cmake's hold on the image, before any run: a file whose sha256 is not the one
# pinned, and one that is not there, each stop it with an error naming the sha256 found and the one
# pinned, or the file and the one pinned.
# cmake -DSCRIPT=<disc.cmake> -DOUT=<dir> -P check.cmake
file(REMOVE_RECURSE ${OUT})
file(MAKE_DIRECTORY ${OUT})
file(WRITE ${OUT}/disc.iso "not the release's image")
file(SHA256 ${OUT}/disc.iso found)
set(pinned 0000000000000000000000000000000000000000000000000000000000000000)
function(run files)
    execute_process(COMMAND ${CMAKE_COMMAND} -DKIT=/nonexistent/kit -DIMAGE=${OUT}/disc.iso "-DFILES=${files}"
        -DEXPECTED=${OUT}/never.out -DOUT=${OUT}/run -DFRAMES=1 -DTIMEOUT=10 -P ${SCRIPT}
        RESULT_VARIABLE rc OUTPUT_VARIABLE out ERROR_VARIABLE err)
    string(REGEX REPLACE "[ \t\r\n]+" " " text "${out}${err}")
    set(rc ${rc} PARENT_SCOPE)
    set(text "${text}" PARENT_SCOPE)
endfunction()
run("disc.iso=${pinned}")
if(rc EQUAL 0 OR NOT text MATCHES "disc.iso has sha256 ${found}; tests/amberlith/release.cmake pins ${pinned}")
    message(FATAL_ERROR "another image: rc ${rc}, no error naming both:\n${text}")
endif()
run("disc.bin=${pinned}")
if(rc EQUAL 0 OR NOT text MATCHES "no ${OUT}/disc.bin: tests/amberlith/release.cmake pins it at sha256 ${pinned}")
    message(FATAL_ERROR "a missing file: rc ${rc}, no error naming it:\n${text}")
endif()
message("another image: refused naming both sha256; a missing file: refused naming it")
