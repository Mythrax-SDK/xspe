# SPDX-License-Identifier: GPL-3.0-or-later
# xcc: C source to the C bitcode of src/isa/cbc (tools/xcc/README.md). Built only
# with -DXSPE_BUILD_XCC=ON: tests use it to build a program without a toolchain.
add_executable(xcc main.c pp.c parse.c lower.c util.c)
set_target_properties(xcc PROPERTIES C_STANDARD 99 C_STANDARD_REQUIRED ON C_EXTENSIONS OFF)
target_compile_options(xcc PRIVATE -Wall -Wextra -Wno-unused-parameter)
