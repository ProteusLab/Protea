find_program(PROTEA_IR_MAKE NAMES make REQUIRED)

# Requires for build libir, but not for jit compilation
find_path(PROTEA_IR_CAPSTONE_INCLUDE_DIR NAMES capstone/capstone.h REQUIRED)
find_library(PROTEA_IR_CAPSTONE_LIBRARY NAMES capstone REQUIRED)

CPMAddPackage(
  NAME dstogov_ir
  GITHUB_REPOSITORY dstogov/ir
  GIT_TAG de7d86f48c6905c94cc61f58313cbc622a457aae
  DOWNLOAD_ONLY YES)

set(PROTEA_IR_BUILD_DIR "${CMAKE_CURRENT_BINARY_DIR}/ir")
set(PROTEA_IR_LIBRARY "${PROTEA_IR_BUILD_DIR}/libir.a")

add_custom_command(
  OUTPUT "${PROTEA_IR_LIBRARY}"
  COMMAND ${CMAKE_COMMAND} -E make_directory "${PROTEA_IR_BUILD_DIR}"
  COMMAND "${PROTEA_IR_MAKE}" -f "${dstogov_ir_SOURCE_DIR}/Makefile"
    "SRC_DIR=${dstogov_ir_SOURCE_DIR}" "BUILD_DIR=${PROTEA_IR_BUILD_DIR}"
    "BUILD=release"
    "CC=${CMAKE_C_COMPILER}" "BUILD_CC=${CMAKE_C_COMPILER}"
    "CFLAGS=-I\"${PROTEA_IR_CAPSTONE_INCLUDE_DIR}\""
    "${PROTEA_IR_LIBRARY}"
  DEPENDS "${dstogov_ir_SOURCE_DIR}/Makefile"
  VERBATIM)
add_custom_target(protea_ir_build DEPENDS "${PROTEA_IR_LIBRARY}")

