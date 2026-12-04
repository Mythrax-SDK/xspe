# SPDX-License-Identifier: GPL-3.0-or-later
# XSPE_VOODOO_MODEL: the Voodoo the build describes (model/<name>.lisp, a core
# defmodel): sst1 (Voodoo Graphics) or voodoo2
file(GLOB xspe_voodoo_models RELATIVE ${CMAKE_CURRENT_LIST_DIR}/model ${CMAKE_CURRENT_LIST_DIR}/model/*.lisp)
list(TRANSFORM xspe_voodoo_models REPLACE "\\.lisp$" "")
set(XSPE_VOODOO_MODEL voodoo2 CACHE STRING "3dfx Voodoo model: src/isa/voodoo/model/<model>.lisp")
set_property(CACHE XSPE_VOODOO_MODEL PROPERTY STRINGS ${xspe_voodoo_models})
if(NOT XSPE_VOODOO_MODEL IN_LIST xspe_voodoo_models)
    message(FATAL_ERROR "XSPE_VOODOO_MODEL=${XSPE_VOODOO_MODEL}: no such model (${xspe_voodoo_models})")
endif()
# isel's pairs with the Voodoo are src/isel/<guest>vd.lisp
set(XSPE_PAIR_NAME_voodoo vd)
list(APPEND XSPE_LISP
    ${CMAKE_CURRENT_LIST_DIR}/package.lisp
    ${CMAKE_CURRENT_LIST_DIR}/model/${XSPE_VOODOO_MODEL}.lisp
    ${CMAKE_CURRENT_LIST_DIR}/regs.lisp
    ${CMAKE_CURRENT_LIST_DIR}/gen/sst1.lisp
    ${CMAKE_CURRENT_LIST_DIR}/gen/voodoo2.lisp
    ${CMAKE_CURRENT_LIST_DIR}/fields.lisp
    ${CMAKE_CURRENT_LIST_DIR}/state.lisp
    ${CMAKE_CURRENT_LIST_DIR}/format.lisp
    ${CMAKE_CURRENT_LIST_DIR}/combine.lisp
    ${CMAKE_CURRENT_LIST_DIR}/raster.lisp
    ${CMAKE_CURRENT_LIST_DIR}/sem.lisp
    ${CMAKE_CURRENT_LIST_DIR}/cost.lisp
    ${CMAKE_CURRENT_LIST_DIR}/plan.lisp
    ${CMAKE_CURRENT_LIST_DIR}/splan.lisp
    ${CMAKE_CURRENT_LIST_DIR}/host.lisp
    ${CMAKE_CURRENT_LIST_DIR}/display.lisp)
