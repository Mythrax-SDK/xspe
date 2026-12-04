# SPDX-License-Identifier: GPL-3.0-or-later
# switch.cmake: the build's switches, functionality decided at build time
# (docs/design.md, "Build switches"). Included by src/files.cmake right after
# the machine's machine.cmake.
#
# A switch is declared once, here, with xspe_switch:
#
#   xspe_switch(<name> VAR <cmake variable> DOC <text>
#               [DEFAULT ON|OFF] [HLE ON|OFF] [LLE ON|OFF])
#
# and its value is, first match wins:
#
#   1. the user's: -D<variable>=ON|OFF (the cache);
#   2. the machine's: set(<variable> ON|OFF) in its machine.cmake;
#   3. the mode's preset: HLE or LLE, by XSPE_MODE;
#   4. DEFAULT (OFF when not given).
#
# The mode, XSPE_MODE, is hle or lle: in hle the machine's firmware and system
# software are high-level emulated (XSPE_MACHINE_HLE_AREAS are in the build) and
# the transpiler may skip guarantees that cost speed or skew timing while
# keeping guest-visible results correct; in lle the machine is modelled in full
# and runs its own software ("raw", as system emulation). A machine lists the
# modes it supports in XSPE_MACHINE_MODES (the first is its default; hle when
# it lists none).
#
# The result, for CMake, is each switch's variable set to ON or OFF; for the
# Lisp, <build>/gen/build.lisp: the build as a model,
#
#   (defmodel build :family build :role :build :machine :ps1 :mode :hle
#     :features (:hle :interp :mips-bus))
#
# whose features are the switches that are on, read at transpile time with
# build-has, build-case and build-value (src/core/model.lisp). A switch puts
# code in the build or keeps it out; what a run does with it is the run's
# (threads-host: a run picks host threads or, with --deterministic, the
# deterministic scheduler).

set(XSPE_SWITCHES)

if(NOT XSPE_MACHINE_MODES)
    set(XSPE_MACHINE_MODES hle)
endif()
list(GET XSPE_MACHINE_MODES 0 xspe_default_mode)
set(XSPE_MODE ${xspe_default_mode} CACHE STRING
    "hle (firmware high-level emulated, relaxations allowed) or lle (full modelling, raw)")
set_property(CACHE XSPE_MODE PROPERTY STRINGS hle lle)
if(NOT XSPE_MODE MATCHES "^(hle|lle)$")
    message(FATAL_ERROR "XSPE_MODE=${XSPE_MODE}: hle or lle")
endif()
if(NOT XSPE_MODE IN_LIST XSPE_MACHINE_MODES)
    message(FATAL_ERROR "XSPE_MODE=${XSPE_MODE}: the machine ${XSPE_MACHINE} supports ${XSPE_MACHINE_MODES} "
        "(XSPE_MACHINE_MODES in src/sys/${XSPE_MACHINE}/machine.cmake); -DXSPE_MODE=${xspe_default_mode}")
endif()

# a macro, so that the switch's variable is set in the including scope
macro(xspe_switch name)
    cmake_parse_arguments(xs "" "VAR;DOC;DEFAULT;HLE;LLE" "" ${ARGN})
    if(NOT xs_VAR OR NOT xs_DOC)
        message(FATAL_ERROR "xspe_switch(${name}): VAR and DOC are required")
    endif()
    if(DEFINED CACHE{${xs_VAR}})
        # 1. the user's
        set(xs_value $CACHE{${xs_VAR}})
        set(xs_from "-D${xs_VAR}")
    elseif(DEFINED ${xs_VAR})
        # 2. the machine's
        set(xs_value ${${xs_VAR}})
        set(xs_from "src/sys/${XSPE_MACHINE}/machine.cmake")
    elseif(XSPE_MODE STREQUAL "hle" AND DEFINED xs_HLE)
        set(xs_value ${xs_HLE})
        set(xs_from "the hle preset")
    elseif(XSPE_MODE STREQUAL "lle" AND DEFINED xs_LLE)
        set(xs_value ${xs_LLE})
        set(xs_from "the lle preset")
    elseif(DEFINED xs_DEFAULT)
        set(xs_value ${xs_DEFAULT})
        set(xs_from "the default")
    else()
        set(xs_value OFF)
        set(xs_from "the default")
    endif()
    if(xs_value)
        set(${xs_VAR} ON)
    else()
        set(${xs_VAR} OFF)
    endif()
    list(APPEND XSPE_SWITCHES ${name})
    set(XSPE_SWITCH_VAR_${name} ${xs_VAR})
    set(XSPE_SWITCH_FROM_${name} "${xs_from}")
    set(XSPE_SWITCH_DOC_${name} "${xs_DOC}")
endmacro()

# The old XSPE_THREADS, read and mapped to the threads-host switch below
include(${CMAKE_CURRENT_LIST_DIR}/threads.cmake)
xspe_threads_map()

# ---- the switches ----

xspe_switch(hle VAR XSPE_HLE HLE ON LLE OFF
    DOC "the machine's firmware and system software high-level emulated: XSPE_MACHINE_HLE_AREAS are in the build")
xspe_switch(interp VAR XSPE_MACHINE_INTERP
    DOC "the guests run in their interpreters only: the binary needs no isel pair and no recompiler onto the CPU host")
xspe_switch(mips-bus VAR XSPE_MIPS_BUS
    DOC "the MIPS models' loads, stores and fetches go through the machine's memory map (src/isa/mips/bus.lisp)")
# the platform the binary runs on: unix (a POSIX system) or dos (MS-DOS under the loader XSPE.COM,
# tools/dosload; cmake/dosplat.cmake). DOS has no threads: a dos build carries the deterministic
# scheduler alone, whatever the machine says.
set(XSPE_PLATFORM unix CACHE STRING "the platform: unix, or dos (MS-DOS, XSPE_HOST=i386; cmake/dosplat.cmake)")
set_property(CACHE XSPE_PLATFORM PROPERTY STRINGS unix dos)
if(XSPE_PLATFORM STREQUAL "dos")
    if(NOT XSPE_HOST STREQUAL "i386")
        message(FATAL_ERROR "XSPE_PLATFORM=dos needs XSPE_HOST=i386 (and an XSPE_I386_MODEL of i486 or later), not ${XSPE_HOST}")
    endif()
    if(DEFINED CACHE{XSPE_THREADS_HOST} AND "$CACHE{XSPE_THREADS_HOST}")
        message(FATAL_ERROR "XSPE_PLATFORM=dos has no host threads: -DXSPE_THREADS_HOST=OFF or leave it out")
    endif()
    set(XSPE_THREADS_HOST OFF)
elseif(NOT XSPE_PLATFORM STREQUAL "unix")
    message(FATAL_ERROR "XSPE_PLATFORM=${XSPE_PLATFORM}: unix or dos")
endif()
xspe_switch(threads-host VAR XSPE_THREADS_HOST
    DOC "the kit carries host threads, one machine lock for the HLE (src/sched/host.lisp): a run uses them unless --deterministic")
xspe_switch(a64-cas VAR XSPE_A64_CAS DEFAULT ${XSPE_THREADS_HOST}
    DOC "A64's store-exclusives are host compare-and-swaps (src/isa/a64/ldst.lisp): on with threads-host")
xspe_switch(ppc-cas VAR XSPE_PPC_CAS DEFAULT ${XSPE_THREADS_HOST}
    DOC "the PowerPC's store-conditionals are host compare-and-swaps (src/isa/ppc/ldst.lisp): on with threads-host")
xspe_switch(spu-cas VAR XSPE_SPU_CAS DEFAULT ${XSPE_THREADS_HOST}
    DOC "the SPU's getllar, putllc and putlluc take their line's stripe (src/isa/spu/mfc.lisp): on with threads-host")
# a Debug build checks the {4:28} host map's aliasing (src/core/mem.lisp, HOST-EA); a release build has no check
if(CMAKE_BUILD_TYPE STREQUAL "Debug")
    set(xspe_alias_check ON)
else()
    set(xspe_alias_check OFF)
endif()
xspe_switch(mem-alias-check VAR XSPE_MEM_ALIAS_CHECK DEFAULT ${xspe_alias_check}
    DOC "a guest address whose bits 59:28 the {4:28} host map drops stops the program (HOST-EA): no cost when off")
xspe_switch(ps4-write-back VAR XSPE_PS4_WRITE_BACK
    DOC "the PS4's flipped GPU-drawn buffers are copied back to guest memory (re-tiled) at every flip: waits for the device")

# ---- <build>/gen/build.lisp ----

# the host map: how a guest address becomes an offset in the flat 4 GiB (src/core/mem.lisp, HOST-EA):
# flat (the low 32 bits), r4o28 (the {4:28} map of a 64-bit guest), or xor:<hex> (guest XOR k). A
# 32-bit CPU host (XSPE_HOST=i386) defaults to r4o28, every other to flat.
if(XSPE_HOST STREQUAL "i386")
    set(xspe_host_map_default r4o28)
else()
    set(xspe_host_map_default flat)
endif()
set(XSPE_HOST_MAP ${xspe_host_map_default} CACHE STRING "the host map: flat, r4o28 or xor:<hex> (src/core/mem.lisp)")
# a 32-bit host's guest memory (cmake/i386host.cmake): the build model's :mem-size is the bytes of
# offsets there are, which the descriptions' own areas must fit in (src/lib/util.lisp's staging area)
set(XSPE_HOST_MEM window CACHE STRING "an i386 host's guest memory: window or regions (cmake/i386host.cmake)")
set_property(CACHE XSPE_HOST_MEM PROPERTY STRINGS window regions)
set(XSPE_HOST_MEM_WINDOW 1073741824 CACHE STRING "XSPE_HOST_MEM=window: its bytes (a power of two)")
set(XSPE_HOST_MEM_REGIONS 0x7FFE CACHE STRING "XSPE_HOST_MEM=regions: the mask of 256 MiB regions")
if(NOT XSPE_HOST_MEM MATCHES "^(window|regions)$")
    message(FATAL_ERROR "XSPE_HOST_MEM=${XSPE_HOST_MEM}: window or regions")
endif()
if(XSPE_HOST STREQUAL "i386" AND XSPE_HOST_MEM STREQUAL "window")
    set(xspe_mem_size ${XSPE_HOST_MEM_WINDOW})
else()
    set(xspe_mem_size 4294967296)
endif()
if(XSPE_HOST_MAP MATCHES "^(flat|r4o28)$")
    set(xspe_host_map_lisp ":${XSPE_HOST_MAP}")
elseif(XSPE_HOST_MAP MATCHES "^xor:([0-9A-Fa-f]+)$")
    set(xspe_host_map_lisp "(:xor #x${CMAKE_MATCH_1})")
else()
    message(FATAL_ERROR "XSPE_HOST_MAP=${XSPE_HOST_MAP}: flat, r4o28 or xor:<hex>")
endif()

if(NOT XSPE_GEN_DIR)
    set(XSPE_GEN_DIR ${CMAKE_BINARY_DIR}/gen)
endif()
set(XSPE_BUILD_LISP ${XSPE_GEN_DIR}/build.lisp)
set(xspe_on)
set(xspe_doc)
foreach(s ${XSPE_SWITCHES})
    if(${XSPE_SWITCH_VAR_${s}})
        list(APPEND xspe_on ":${s}")
        set(state on)
    else()
        set(state off)
    endif()
    string(APPEND xspe_doc ";;;;   ${s} (${XSPE_SWITCH_VAR_${s}}) ${state}, from ${XSPE_SWITCH_FROM_${s}}: ${XSPE_SWITCH_DOC_${s}}\n")
endforeach()
list(JOIN xspe_on " " xspe_on)
string(CONCAT xspe_build_text
    ";;;; build.lisp - this build's switches (generated by cmake/switch.cmake, do not edit).\n"
    ";;;; SPDX-License-Identifier: GPL-3.0-or-later\n"
    ";;;;\n"
    ";;;; docs/design.md, \"Build switches\". Machine ${XSPE_MACHINE}, mode ${XSPE_MODE}:\n"
    "${xspe_doc}"
    "\n(in-package :core)\n\n"
    "(defmodel build :family build :role :build :machine :${XSPE_MACHINE} :mode :${XSPE_MODE}\n"
    "  :host-map ${xspe_host_map_lisp} :mem-size ${xspe_mem_size}\n"
    "  :features (${xspe_on}))\n")
# rewritten only when it changes, so that a reconfigure does not retranspile
file(WRITE ${XSPE_BUILD_LISP}.new "${xspe_build_text}")
configure_file(${XSPE_BUILD_LISP}.new ${XSPE_BUILD_LISP} COPYONLY)
get_property(xspe_switches_reported GLOBAL PROPERTY XSPE_SWITCHES_REPORTED)
if(NOT xspe_switches_reported)
    set_property(GLOBAL PROPERTY XSPE_SWITCHES_REPORTED TRUE)
    message(STATUS "Build switches: machine ${XSPE_MACHINE}, mode ${XSPE_MODE}, on: ${xspe_on}")
endif()
