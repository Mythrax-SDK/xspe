# SPDX-License-Identifier: GPL-3.0-or-later
# Programs for MS-DOS (the dos resolute under the loader XSPE.COM, tools/dosload), run in 86Box under
# FreeDOS: what they write to port 0xE9 against golden files. Registered only when the loader is built
# and the inputs are given: an 86Box with [OPTN64]'s dos/86box.patch (port 0xE9 to a file, the exit
# port 0xEA), its ROM folder, and the FreeDOS 1.4 Lite USB zip (the boot disk is made from it, under
# XSPE_DOS_CACHE; nothing of it goes into the tree).
include(${xspe_tests}/input.cmake)
xspe_test_input(XSPE_86BOX FILEPATH "an 86Box binary with tools/dosload's debug ports (86box.patch of [OPTN64])" dos_hello lower_x87_dos)
xspe_test_input(XSPE_86BOX_ROMS PATH "86Box's ROM folder" dos_hello lower_x87_dos)
xspe_test_input(XSPE_FREEDOS_ZIP FILEPATH "FreeDOS 1.4 Lite USB (FD14-LiteUSB.zip)" dos_hello lower_x87_dos)
set(XSPE_DOS_CACHE "$ENV{HOME}/.cache/xspe-dos" CACHE PATH "where the DOS tests keep their disks (not tmpfs: they are large)")
find_program(XSPE_PYTHON3 python3)
if(XSPE_86BOX_GIVEN AND XSPE_86BOX_ROMS_GIVEN AND XSPE_FREEDOS_ZIP_GIVEN AND XSPE_DOSLOAD AND XSPE_PYTHON3
        AND EXISTS /usr/lib32/libm.a)
    # a host file of 297900 bytes with a known pattern: read through the loader's file mapping (X_MAPFILE)
    set(dos_data ${CMAKE_CURRENT_BINARY_DIR}/dos/data.bin)
    string(REPEAT "xspe-dos 0123456789abcdef ABCDEFGHIJKLMNOPQRSTUV-\n" 5958 dos_text)
    file(MAKE_DIRECTORY ${CMAKE_CURRENT_BINARY_DIR}/dos)
    file(WRITE ${dos_data} "${dos_text}")
    set(dos_args -DCTIL=$<TARGET_FILE:ctil> -DPREFIX=${XSPE_PREFIX} -DCC=${CMAKE_C_COMPILER} -DLLD=${XSPE_LLD}
        -DLIBDIR=/usr/lib32 -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DLOADER=${XSPE_DOSLOAD}
        -DDOS86=${PROJECT_SOURCE_DIR}/tools/dosload/dos86.py -DPYTHON=${XSPE_PYTHON3} -DBOX=${XSPE_86BOX}
        -DROMS=${XSPE_86BOX_ROMS} -DFREEDOS=${XSPE_FREEDOS_ZIP} -DCACHE=${XSPE_DOS_CACHE}
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/dos ${xspe_golden_args})
    set(dos_hello_in ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/lib/package.lisp ${PROJECT_SOURCE_DIR}/src/lib/util.lisp
        ${PROJECT_SOURCE_DIR}/src/lib/gstruct.lisp ${PROJECT_SOURCE_DIR}/src/lib/hosts.lisp
        ${PROJECT_SOURCE_DIR}/src/run/package.lisp ${PROJECT_SOURCE_DIR}/src/run/hosts.lisp ${xspe_tests}/dos/hello.lisp)
    add_test(NAME dos_hello
        COMMAND ${CMAKE_COMMAND} ${dos_args} "-DINPUT=${dos_hello_in}" -DNAME=hello
            "-DARGS=alpha;beta-gamma;@1" -DDATA=${dos_data} -DSTATUS=3
            -DEXPECTED=${XSPE_GOLDEN_DIR}/dos_hello.out -P ${xspe_tests}/doscmp.cmake)
    # the x87 cases (tests/lower/x87.lisp) on the i486 under DOS: the resolute sets the precision control
    add_test(NAME lower_x87_dos
        COMMAND ${CMAKE_COMMAND} ${dos_args} "-DINPUT=${XSPE_CORE};${xspe_tests}/lower/x87.lisp" -DNAME=x87
            -DEXPECTED=${XSPE_GOLDEN_DIR}/lower_x87.out -P ${xspe_tests}/doscmp.cmake)
    # one 86Box at a time: they share the data disk's lock and the machine is slow
    set_tests_properties(dos_hello lower_x87_dos PROPERTIES LABELS "golden;dos" TIMEOUT 1200 RESOURCE_LOCK xspe_86box)
endif()
