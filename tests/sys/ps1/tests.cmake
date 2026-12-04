# SPDX-License-Identifier: GPL-3.0-or-later
# The PS1 machine (src/sys/ps1), in a build of it (XSPE_MACHINE=ps1: its
# CPU accesses go through its memory map, src/isa/mips/bus.lisp): the
# devices on hand-made cases (ps1_dev), the MDEC against xps1emu's
# (ps1_mdecdiff), and a real disc in the emulator
# binary (ps1_disc, label disc, XSPE_TEST_PS1_CUE's .cue, not registered when
# empty): booted by the HLE BIOS, run headless and deterministic, the
# hashes of its displayed frames against ps1_disc.out; ps1_game the same
# into the first stage with a pad script (game.pad); ps1_game_raster the
# same with the primitives drawn on Vulkan too, VRAM compared.
if(XSPE_MACHINE STREQUAL "ps1")
    set(ps1_t ${CMAKE_CURRENT_LIST_DIR})
    set(ps1_lisp ${XSPE_CORE} ${XSPE_LIB} ${XSPE_MIPS} ${XSPE_PSXGPU} ${XSPE_RCNT} ${XSPE_PS1})
    xspe_eval_test(ps1_dev ${ps1_lisp} ${ps1_t}/dev.lisp)

    # the MDEC against xps1emu's mdec.c (random colour macroblocks; mdecdiff.c)
    if(EXISTS ${XSPE_XPS1EMU_DIR}/mdec.c)
        set(cases ${CMAKE_CURRENT_BINARY_DIR}/ps1/mdeccases.lisp)
        add_test(NAME ps1_mdecdiff_cases
            COMMAND ${CMAKE_COMMAND} -DCC=${CMAKE_C_COMPILER} -DXPS1EMU=${XSPE_XPS1EMU_DIR}
                "-DSRCS=${ps1_t}/mdecdiff.c;${XSPE_XPS1EMU_DIR}/mdec.c" "-DARGS=12;1" -DOUT=${cases}
                -P ${PROJECT_SOURCE_DIR}/tests/isa/mips/refcases.cmake)
        set_tests_properties(ps1_mdecdiff_cases PROPERTIES FIXTURES_SETUP ps1_mdeccases)
        xspe_eval_test(ps1_mdecdiff ${ps1_lisp} ${cases} ${ps1_t}/mdecdiff.lisp ${ps1_t}/run.lisp)
        xspe_lower_test(ps1_mdecdiff ${ps1_lisp} ${cases} ${ps1_t}/mdecdiff.lisp)
        set_tests_properties(ps1_mdecdiff lower_ps1_mdecdiff PROPERTIES FIXTURES_REQUIRED ps1_mdeccases)
    endif()

    # a DMA burst and the CPU: the instruction after the start sees it complete
    xspe_eval_test(ps1_dmawait ${ps1_lisp} ${ps1_t}/dmawait.lisp)

    include(${PROJECT_SOURCE_DIR}/tests/input.cmake)
    xspe_test_input(XSPE_TEST_PS1_CUE FILEPATH "a PS1 disc's CUE sheet for the game runs gamerun_ps1_disc, gamerun_ps1_game and gamerun_ps1_game_raster (their hashes: Vib-Ribbon (Europe)'s frames)" gamerun_ps1_disc gamerun_ps1_game gamerun_ps1_game_raster)
    if(TARGET ${XSPE_PREFIX} AND XSPE_TEST_PS1_CUE_GIVEN)
        add_custom_target(gamerun_ps1_disc
            COMMAND ${CMAKE_COMMAND} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}> "-DDISC=${XSPE_TEST_PS1_CUE}"
                -DEXPECTED=${XSPE_GOLDEN_DIR}/ps1_disc.out -DOUT=${CMAKE_CURRENT_BINARY_DIR}/ps1_disc
                -DFRAMES=1000 -DEVERY=100 ${xspe_golden_args} -P ${ps1_t}/boot.cmake
            DEPENDS ${XSPE_PREFIX} USES_TERMINAL VERBATIM)
        # into the game: the menus by a pad script, the first stage (CD-DA
        # playing, the SPU's capture buffers feeding the level generator)
        add_custom_target(gamerun_ps1_game
            COMMAND ${CMAKE_COMMAND} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}> "-DDISC=${XSPE_TEST_PS1_CUE}"
                -DEXPECTED=${XSPE_GOLDEN_DIR}/ps1_game.out -DOUT=${CMAKE_CURRENT_BINARY_DIR}/ps1_game
                -DFRAMES=3000 -DEVERY=250 -DPAD=${ps1_t}/game.pad ${xspe_golden_args} -P ${ps1_t}/boot.cmake
            DEPENDS ${XSPE_PREFIX} USES_TERMINAL VERBATIM)
        # the same with the GPU's primitives drawn on Vulkan too: the presenter's VRAM equal to the
        # reference's at every frame hashed (src/present/raster.lisp)
        add_custom_target(gamerun_ps1_game_raster
            COMMAND ${CMAKE_COMMAND} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}> "-DDISC=${XSPE_TEST_PS1_CUE}"
                -DEXPECTED=${XSPE_GOLDEN_DIR}/ps1_game_raster.out -DOUT=${CMAKE_CURRENT_BINARY_DIR}/ps1_game_raster
                -DFRAMES=3000 -DEVERY=250 -DPAD=${ps1_t}/game.pad -DRASTER=1 ${xspe_golden_args} -P ${ps1_t}/boot.cmake
            DEPENDS ${XSPE_PREFIX} USES_TERMINAL VERBATIM)
    endif()
endif()
