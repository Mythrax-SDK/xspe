# SPDX-License-Identifier: GPL-3.0-or-later
# The kit's files in load order, for one build: a machine (its guest ISAs
# and its system), a CPU host and a GPU host (docs/design.md, "Guests,
# hosts and machines"). Each area lists its own files in <area>/files.cmake
# (appending to XSPE_LISP); core comes first.
set(XSPE_MACHINE ps3 CACHE STRING "the machine: src/sys/<machine>")
set(XSPE_HOST x86 CACHE STRING "the CPU host ISA: src/isa/<host>")
set(XSPE_GPU vk CACHE STRING "the GPU host: vk (Vulkan, shaders in SPIR-V)")
if(NOT EXISTS ${CMAKE_CURRENT_LIST_DIR}/sys/${XSPE_MACHINE}/machine.cmake)
    message(FATAL_ERROR "XSPE_MACHINE=${XSPE_MACHINE}: no src/sys/${XSPE_MACHINE}/machine.cmake")
endif()
if(NOT EXISTS ${CMAKE_CURRENT_LIST_DIR}/isa/${XSPE_HOST}/files.cmake)
    message(FATAL_ERROR "XSPE_HOST=${XSPE_HOST}: no src/isa/${XSPE_HOST}")
endif()
if(NOT XSPE_GPU STREQUAL "vk")
    message(FATAL_ERROR "XSPE_GPU=${XSPE_GPU}: only vk is described")
endif()
set(XSPE_GPU_ISAS spirv vk)

set(XSPE_LISP
    ${CMAKE_CURRENT_LIST_DIR}/core/package.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/types.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/bits.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/float.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/vec.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/undef.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/host.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/native.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/console.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/mem.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/isa.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/model.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/regs.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/exc.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/flow.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/gfx.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/texfmt.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/bc.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/shade.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/cost.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/cost/generic.lisp)
set(XSPE_CORE ${XSPE_LISP})

# the machine: XSPE_GUESTS (its guest ISAs, src/isa/<isa>),
# XSPE_MACHINE_AREAS (its system, src/sys/<machine>/...), of which
# XSPE_MACHINE_HLE_AREAS are high-level emulation, XSPE_MACHINE_MODES, and the
# switches it sets (cmake/switch.cmake). A second inclusion (the tests pin
# other selections) starts the switches over, so that the machine's are told
# apart from the defaults again.
foreach(s ${XSPE_SWITCHES})
    unset(${XSPE_SWITCH_VAR_${s}})
endforeach()
set(XSPE_MACHINE_MODES)
set(XSPE_MACHINE_HLE_AREAS)
set(XSPE_MACHINE_BASE)
include(${CMAKE_CURRENT_LIST_DIR}/sys/${XSPE_MACHINE}/machine.cmake)
# the build's switches, decided now: each switch's variable ON or OFF, and
# <build>/gen/build.lisp, the build as a model (docs/design.md, "Build switches")
include(${CMAKE_CURRENT_LIST_DIR}/../cmake/switch.cmake)
list(APPEND XSPE_LISP ${XSPE_BUILD_LISP})

# XSPE_<ISA>: every ISA's own files (src/isa/<isa>/files.cmake), whether or
# not the build gives it a role: tests load an ISA outside the build's roles
# (the x86 tests in a build for another host, a new ISA's tests in every
# build). XSPE_ISAS lists them. Only the ISAs with a role go into XSPE_LISP.
file(GLOB xspe_isa_dirs RELATIVE ${CMAKE_CURRENT_LIST_DIR}/isa ${CMAKE_CURRENT_LIST_DIR}/isa/*/files.cmake)
set(XSPE_ISAS)
set(xspe_lisp_saved ${XSPE_LISP})
foreach(f ${xspe_isa_dirs})
    get_filename_component(isa ${f} DIRECTORY)
    list(APPEND XSPE_ISAS ${isa})
    set(XSPE_LISP)
    include(${CMAKE_CURRENT_LIST_DIR}/isa/${isa}/files.cmake)
    string(TOUPPER ${isa} ISA)
    set(XSPE_${ISA} ${XSPE_LISP})
endforeach()
set(XSPE_LISP ${xspe_lisp_saved})

# XSPE_<AREA>: the files one area adds (tests load core + their area + its
# dependencies only, see tests/<area>/tests.cmake). Guests and hosts are
# roles of a build: every ISA lives in src/isa/<isa>, whichever it plays.
set(xspe_areas lib)
foreach(isa ${XSPE_GUESTS} ${XSPE_HOST} ${XSPE_GPU_ISAS})
    list(APPEND xspe_areas isa/${isa})
endforeach()
list(REMOVE_DUPLICATES xspe_areas)
# the presenter (src/present: the abstract graphics state on Vulkan, for
# every machine) before isel, whose GPU pairs with vk lower a GPU's own
# commands onto it (src/isel/rsxvk*.lisp: the RSX's)
# the machine's HLE areas only in a build with the hle switch on
set(xspe_machine_areas ${XSPE_MACHINE_AREAS})
if(NOT XSPE_HLE AND XSPE_MACHINE_HLE_AREAS)
    list(REMOVE_ITEM xspe_machine_areas ${XSPE_MACHINE_HLE_AREAS})
endif()
# XSPE_MACHINE_BASE: areas a machine shares with others of its family, loaded
# before the machine's own (src/sys/orbis for the PS4 and the PS5)
list(APPEND xspe_areas present isel ${XSPE_MACHINE_BASE} sys/${XSPE_MACHINE} ${xspe_machine_areas} rec run)
foreach(area ${xspe_areas})
    get_filename_component(name ${area} NAME)
    string(TOUPPER ${name} AREA)
    if(area MATCHES "^isa/")
        list(APPEND XSPE_LISP ${XSPE_${AREA}})
    elseif(EXISTS ${CMAKE_CURRENT_LIST_DIR}/${area}/files.cmake)
        set(before ${XSPE_LISP})
        include(${CMAKE_CURRENT_LIST_DIR}/${area}/files.cmake)
        set(added ${XSPE_LISP})
        list(REMOVE_ITEM added ${before})
        set(XSPE_${AREA} ${added})
    endif()
endforeach()

# What the CPU host lacks of what a build needs from it (docs/isa.md, "As
# a host"): a host ISA may be described before it is complete. The build
# then still configures, the description and its tests still run, but the
# parts that need what is missing (the emulator binary) are left out, with
# this list as the reason.
set(XSPE_HOST_MISSING)
# prices for its forms: models of its own (cost/<model>.lisp), or its forms
# priced by core's generic CPU model (cost.lisp, as RV64 does)
file(GLOB xspe_host_costs ${CMAKE_CURRENT_LIST_DIR}/isa/${XSPE_HOST}/cost/*.lisp
    ${CMAKE_CURRENT_LIST_DIR}/isa/${XSPE_HOST}/cost.lisp)
if(NOT xspe_host_costs)
    list(APPEND XSPE_HOST_MISSING
        "a cost model (src/isa/${XSPE_HOST}/cost/<model>.lisp, or cost.lisp pricing its forms by core's generic model, docs/cost.md)")
endif()
# A machine whose guests the build runs in their interpreters only sets the
# interp switch (XSPE_MACHINE_INTERP) in its machine.cmake (a new machine,
# before its pairs and recompiler exist: the PS1, the PS2): its binary needs
# no isel pair and no recompiler onto the CPU host.
if(NOT xspe_isel_host_pairs AND NOT XSPE_MACHINE_INTERP)
    string(REPLACE ";" " " xspe_guest_names "${XSPE_GUESTS}")
    list(APPEND XSPE_HOST_MISSING
        "an isel pair for a guest of ${XSPE_MACHINE} (src/isel/<guest>${XSPE_HOST}.lisp, guests: ${xspe_guest_names}, docs/isel.md)")
endif()
if(NOT XSPE_REC AND NOT XSPE_MACHINE_INTERP)
    list(APPEND XSPE_HOST_MISSING
        "a recompiler (its host layer, and src/rec/<guest>${XSPE_HOST}m.lisp and <guest>${XSPE_HOST}.lisp, docs/rec.md)")
endif()
get_property(xspe_host_reported GLOBAL PROPERTY XSPE_HOST_REPORTED)
if(XSPE_HOST_MISSING AND NOT xspe_host_reported)
    set_property(GLOBAL PROPERTY XSPE_HOST_REPORTED TRUE)
    list(JOIN XSPE_HOST_MISSING "\n  - " xspe_missing_text)
    message(WARNING "XSPE_HOST=${XSPE_HOST} is not a complete CPU host yet; it lacks\n  - ${xspe_missing_text}\n"
        "The emulator binary is not built; the descriptions and their tests are. See docs/isa.md.")
endif()

# the machine's entry for the emulator binary (src/CMakeLists.txt): loaded
# after everything else, and only by the binary
set(XSPE_MAIN ${XSPE_MACHINE_MAIN})
