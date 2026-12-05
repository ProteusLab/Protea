#pragma once

#include <llvm/IR/IRBuilder.h>

namespace prot::engine {

struct EmitContext {
  llvm::IRBuilder<> &builder;
  llvm::Value *cpu;
  llvm::Value *nextPc = nullptr;
};

} // namespace prot::engine
