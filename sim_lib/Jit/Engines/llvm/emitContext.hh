#pragma once

#include "llvmJit/llvm_runtime_functions.hh"

namespace prot::engine {

struct EmitContext {
  EmitContext(llvm::Module &module, llvm::IRBuilder<> &builder, llvm::Value *cpu)
      : builder(builder), runtimeFunctions(module, builder, cpu) {}

  llvm::IRBuilder<> &builder;
  RuntimeFunctions runtimeFunctions;
  llvm::Value *nextPc = nullptr;
  llvm::Value *pc = nullptr;
};

} // namespace prot::engine
