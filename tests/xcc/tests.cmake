# SPDX-License-Identifier: GPL-3.0-or-later
# tools/xcc (-DXSPE_BUILD_XCC=ON), against golden files: the tree of a program of
# ours, a node a line with each expression's C type; a program it refuses;
# and what each target decides (sizes, alignment, char, the types of the
# built-in headers), one file a target.
if(XSPE_BUILD_XCC AND TARGET xcc)
    set(cc_t ${CMAKE_CURRENT_LIST_DIR})
    function(xspe_cc_test name mode input)
        add_test(NAME ${name}
            COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:xcc> "-DMODE=${mode}" -DINPUT=${cc_t}/${input}
                -DEXPECTED=${PROJECT_SOURCE_DIR}/tests/golden/${name}.out
                -DSRC=${PROJECT_SOURCE_DIR} -DBIN=${PROJECT_BINARY_DIR} -DACCEPT=${XSPE_ACCEPT}
                -P ${PROJECT_SOURCE_DIR}/tests/golden.cmake)
        set_tests_properties(${name} PROPERTIES LABELS golden)
    endfunction()
    xspe_cc_test(xcc_tree --tree tree.c)
    xspe_cc_test(xcc_refuse --tree refuse.c)
    foreach(target x86_64-sysv aarch64-aapcs mipsel-o32 arm-aapcs)
        string(REPLACE "-" "_" cc_target_id ${target})
        xspe_cc_test(xcc_layout_${cc_target_id} "-t ${target} --tree" layout.c)
    endforeach()
    # the lowering: a small program's words, a word a line; a program it
    # refuses; and lower.c run by the C bitcode's interpreter for each target,
    # from the image xcc writes at build time (the values are those a C
    # compiler gives for the same file)
    xspe_cc_test(xcc_bitcode --bitcode small.c)
    xspe_cc_test(xcc_lower_refuse --bitcode nolower.c)
    set(cc_images)
    foreach(target x86_64-sysv aarch64-aapcs mipsel-o32 arm-aapcs)
        string(REPLACE "-" "_" cc_target_id ${target})
        set(cc_image ${CMAKE_CURRENT_BINARY_DIR}/xcc_run_${cc_target_id}.lisp)
        add_custom_command(OUTPUT ${cc_image}
            COMMAND xcc -t ${target} --lisp -o ${cc_image} ${cc_t}/lower.c
            DEPENDS xcc ${cc_t}/lower.c
            COMMENT "xcc: tests/xcc/lower.c as bitcode for ${target}"
            VERBATIM)
        list(APPEND cc_images ${cc_image})
        xspe_eval_test(xcc_run_${cc_target_id} ${XSPE_CORE} ${XSPE_CBC} ${cc_image} ${cc_t}/lower.lisp)
    endforeach()
    # the same program with each object in the frame (--frame): the lowering
    # without the assignment of registers gives the same answers
    set(cc_image ${CMAKE_CURRENT_BINARY_DIR}/xcc_run_frame.lisp)
    add_custom_command(OUTPUT ${cc_image}
        COMMAND xcc --frame --lisp -o ${cc_image} ${cc_t}/lower.c
        DEPENDS xcc ${cc_t}/lower.c
        COMMENT "xcc: tests/xcc/lower.c as bitcode, objects in the frame"
        VERBATIM)
    list(APPEND cc_images ${cc_image})
    xspe_eval_test(xcc_run_frame ${XSPE_CORE} ${XSPE_CBC} ${cc_image} ${cc_t}/lower.lisp)
    add_custom_target(xcc_run_images ALL DEPENDS ${cc_images})
endif()
