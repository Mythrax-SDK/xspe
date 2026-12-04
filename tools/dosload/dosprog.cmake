# SPDX-License-Identifier: GPL-3.0-or-later
# dosprog.cmake: a program for the loader XSPE.COM (tools/dosload/README.md), included by the scripts
# that make one (tests/doscmp.cmake). The program is a static i386 ELF for the i486, freestanding,
# linked at 0x400000 (the loader keeps the low 4 MiB for itself and DOS), with the dos resolute
# (tools/ctil/resolute/dos: dos.c, dosrt.c, vdpci.c) and the 32-bit libm and compiler-rt of the
# building system for what the C needs beyond them.
#
# dos_program(OUT CC LLD RT LIBDIR CFLAGS... -- SOURCES...): RT is the resolute folder, LIBDIR where
# libm.a and libcompiler_rt.a are (FreeBSD: /usr/lib32); CFLAGS end at "--".
function(dos_program out cc lld rt libdir)
    set(flags)
    set(srcs)
    set(in_src FALSE)
    foreach(a ${ARGN})
        if(a STREQUAL "--")
            set(in_src TRUE)
        elseif(in_src)
            list(APPEND srcs ${a})
        else()
            list(APPEND flags ${a})
        endif()
    endforeach()
    list(APPEND srcs ${rt}/dos/dos.c ${rt}/dos/dosrt.c ${rt}/dos/vdpci.c)
    get_filename_component(dir ${out} DIRECTORY)
    get_filename_component(name ${out} NAME_WE)
    set(objs)
    foreach(s ${srcs})
        get_filename_component(b ${s} NAME_WE)
        set(o ${dir}/${name}.${b}.o)
        execute_process(COMMAND ${cc} -m32 -march=i486 -ffreestanding -fno-pic -fno-stack-protector -std=c99
                -ffp-contract=off -O2 ${flags} -I${rt}/dos -I${rt}/unix -I${rt}/common -c ${s} -o ${o}
            OUTPUT_VARIABLE cout ERROR_VARIABLE cerr RESULT_VARIABLE rc)
        if(NOT rc EQUAL 0)
            message(FATAL_ERROR "compiling ${s} for DOS failed (${rc}): ${cerr}${cout}")
        endif()
        list(APPEND objs ${o})
    endforeach()
    execute_process(COMMAND ${lld} -m elf_i386 -static -e _start --image-base=0x400000 -z max-page-size=4096
            -z norelro --no-dynamic-linker -o ${out} ${objs} ${libdir}/libm.a ${libdir}/libcompiler_rt.a
        OUTPUT_VARIABLE lout ERROR_VARIABLE lerr RESULT_VARIABLE rc)
    if(NOT rc EQUAL 0)
        message(FATAL_ERROR "linking ${out} failed (${rc}): ${lerr}${lout}")
    endif()
endfunction()
