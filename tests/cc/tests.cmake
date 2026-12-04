# SPDX-License-Identifier: GPL-3.0-or-later
# tools/cc (-DXSPE_BUILD_CC=ON), against golden files: the tree of a program of
# ours, a node a line with each expression's C type; a program it refuses;
# and what each target decides (sizes, alignment, char, the types of the
# built-in headers), one file a target.
if(XSPE_BUILD_CC AND TARGET xspe-cc)
    set(cc_t ${CMAKE_CURRENT_LIST_DIR})
    function(xspe_cc_test name mode input)
        add_test(NAME ${name}
            COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:xspe-cc> "-DMODE=${mode}" -DINPUT=${cc_t}/${input}
                -DEXPECTED=${PROJECT_SOURCE_DIR}/tests/golden/${name}.out
                -DSRC=${PROJECT_SOURCE_DIR} -DBIN=${PROJECT_BINARY_DIR} -DACCEPT=${XSPE_ACCEPT}
                -P ${PROJECT_SOURCE_DIR}/tests/golden.cmake)
        set_tests_properties(${name} PROPERTIES LABELS golden)
    endfunction()
    xspe_cc_test(cc_tree --tree tree.c)
    xspe_cc_test(cc_refuse --tree refuse.c)
    foreach(target x86_64-sysv aarch64-aapcs mipsel-o32 arm-aapcs)
        string(REPLACE "-" "_" cc_target_id ${target})
        xspe_cc_test(cc_layout_${cc_target_id} "-t ${target} --tree" layout.c)
    endforeach()
endif()
