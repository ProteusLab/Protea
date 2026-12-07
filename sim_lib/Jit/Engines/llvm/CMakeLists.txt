CPMAddPackage(
  NAME llvm
  VERSION 23.1.7
  URL https://github.com/llvm/llvm-project/releases/download/llvmorg-23.1.7/llvm-project-23.1.7.src.tar.xz
  URL_HASH SHA256=dad1251bcc0b96000c6dc68097b571b7de9794cb77c30c0adbd35d297de6923c
  SOURCE_SUBDIR llvm
  EXCLUDE_FROM_ALL True
  SYSTEM True
  OPTIONS
    "LLVM_TARGETS_TO_BUILD Native"
    "LLVM_INCLUDE_TESTS OFF")

include("${llvm_BINARY_DIR}/lib${LLVM_LIBDIR_SUFFIX}/cmake/llvm/LLVMConfig.cmake")
llvm_map_components_to_libnames(PROTEA_LLVM_LIBRARIES core orcjit native passes)
separate_arguments(PROTEA_LLVM_DEFINITIONS NATIVE_COMMAND "${LLVM_DEFINITIONS}")

add_library(protea_llvm_jit STATIC llvm_jit_engine.cc ${PROTEA_LLVM_SOURCE})
add_dependencies(protea_llvm_jit protea_simgen intrinsics_gen)
target_compile_features(protea_llvm_jit PRIVATE cxx_std_23)
target_include_directories(protea_llvm_jit PRIVATE
  ${CMAKE_CURRENT_SOURCE_DIR}
  ${protea_simgen_BINARY_DIR}
  ${protea_simlib_SOURCE_DIR}
  ${protea_simlib_SOURCE_DIR}/Jit)
target_include_directories(protea_llvm_jit SYSTEM PRIVATE ${LLVM_INCLUDE_DIRS})
target_compile_options(protea_llvm_jit PRIVATE ${PROTEA_LLVM_DEFINITIONS})

# Match the RTTI configuration of the LLVM classes used by the backend.
if(NOT LLVM_ENABLE_RTTI)
  target_compile_options(protea_llvm_jit PRIVATE -fno-rtti)
endif()

target_link_libraries(protea_llvm_jit PRIVATE fmt ${PROTEA_LLVM_LIBRARIES})
