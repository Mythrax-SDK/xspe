# SPDX-License-Identifier: GPL-3.0-or-later
# cc: C source to the C bitcode of src/isa/cbc (tools/cc/README.md). Built only
# with -DXSPE_BUILD_CC=ON: tests use it to build a program without a toolchain.
add_executable(xspe-cc main.c pp.c parse.c lower.c util.c)
set_target_properties(xspe-cc PROPERTIES C_STANDARD 99 C_STANDARD_REQUIRED ON C_EXTENSIONS OFF)
target_compile_options(xspe-cc PRIVATE -Wall -Wextra -Wno-unused-parameter)
