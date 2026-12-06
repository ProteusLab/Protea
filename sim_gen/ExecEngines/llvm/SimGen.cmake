set(PROTEA_LLVM_HEADER
  "${CMAKE_CURRENT_BINARY_DIR}/llvmJit/llvm_runtime_symbols.hh"
  "${CMAKE_CURRENT_BINARY_DIR}/llvmJit/llvm_runtime_calls.hh")
set(PROTEA_LLVM_SOURCE "${CMAKE_CURRENT_BINARY_DIR}/llvmJit/llvm_runtime_symbols.cc")
list(APPEND PROTEA_SIMGEN_OUTPUT_FILES ${PROTEA_LLVM_HEADER} ${PROTEA_LLVM_SOURCE})
list(APPEND PROTEA_SIMGEN_ARGS --jit llvm-jit)
