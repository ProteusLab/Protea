#include "llvm_jit_engine.hh"

#include "emitContext.hh"
#include "llvmJit/llvm_instruction_emitters.hh"
#include "llvmJit/llvm_runtime_symbols.hh"

#include <llvm/ExecutionEngine/Orc/Core.h>
#include <llvm/ExecutionEngine/Orc/LLJIT.h>
#include <llvm/IR/LLVMContext.h>
#include <llvm/IR/Module.h>
#include <llvm/IR/Verifier.h>
#include <llvm/Passes/PassBuilder.h>
#include <llvm/Support/Error.h>
#include <llvm/Support/TargetSelect.h>
#include <llvm/Transforms/InstCombine/InstCombine.h>
#include <llvm/Transforms/Scalar/DeadStoreElimination.h>
#include <llvm/Transforms/Scalar/EarlyCSE.h>

#include <algorithm>
#include <stdexcept>
#include <string>
#include <unordered_map>
#include <utility>

namespace prot::engine {

struct LlvmJitEngine::CodeResources {
  std::unordered_map<isa::Addr, llvm::orc::ResourceTrackerSP> trackers;

  llvm::Error remove(isa::Addr startPc) {
    const auto tracker = trackers.find(startPc);
    if (tracker == trackers.end()) {
      return llvm::Error::success();
    }
    if (auto error = tracker->second->remove()) {
      return error;
    }
    trackers.erase(tracker);
    return llvm::Error::success();
  }
};

struct LlvmJitEngine::OptimizationPipeline {
  llvm::FunctionAnalysisManager functionAnalyses;
  llvm::ModuleAnalysisManager moduleAnalyses;
  llvm::FunctionPassManager passes;

  OptimizationPipeline() {
    llvm::PassBuilder passBuilder;
    passBuilder.registerFunctionAnalyses(functionAnalyses);
    passBuilder.registerModuleAnalyses(moduleAnalyses);
    functionAnalyses.registerPass([this] {
      return llvm::ModuleAnalysisManagerFunctionProxy(moduleAnalyses);
    });
    moduleAnalyses.registerPass([this] {
      return llvm::FunctionAnalysisManagerModuleProxy(functionAnalyses);
    });

    passes.addPass(llvm::InstCombinePass());
    passes.addPass(llvm::EarlyCSEPass());
    passes.addPass(llvm::DSEPass());
  }

  void run(llvm::Function &function) {
    passes.run(function, functionAnalyses);
    functionAnalyses.clear();
    moduleAnalyses.clear();
  }
};

LlvmJitEngine::LlvmJitEngine()
    : codeResources_(std::make_unique<CodeResources>()),
      optimizationPipeline_(std::make_unique<OptimizationPipeline>()) {
  if (llvm::InitializeNativeTarget() || llvm::InitializeNativeTargetAsmPrinter()) {
    throw std::runtime_error("Failed to initialize the native LLVM target");
  }

  auto jit = llvm::orc::LLJITBuilder().create();
  if (!jit) {
    throw std::runtime_error("Failed to create LLVM JIT: " +
                              llvm::toString(jit.takeError()));
  }
  jit_ = std::move(*jit);
  
  if (auto error = registerRuntimeSymbols(*jit_)) {
    throw std::runtime_error("Failed to register LLVM runtime symbols: " +
                             llvm::toString(std::move(error)));
  }
}

LlvmJitEngine::~LlvmJitEngine() = default;

void 
LlvmJitEngine::onBlockEvicted(isa::Addr startPc) {
  if (auto error = codeResources_->remove(startPc)) {
    throw std::runtime_error("Failed to remove JIT block at PC " +
                             std::to_string(startPc) + ": " +
                             llvm::toString(std::move(error)));
  }
}

JitFunction LlvmJitEngine::translate(const BBInfo &info) {
  if (info.insns.empty() ||
      !std::ranges::all_of(info.insns, [](const isa::Instruction &insn) {
        return findEmitter(insn.m_opc) != nullptr;
      })) {
    return nullptr;
  }

  const std::string functionName = "block_" + std::to_string(info.startPc);
  auto context = std::make_unique<llvm::LLVMContext>();
  auto module = std::make_unique<llvm::Module>(functionName, *context);

  module->setDataLayout(jit_->getDataLayout());
  module->setTargetTriple(jit_->getTargetTriple());

  llvm::IRBuilder<> builder(*context);

  auto *signature =
      llvm::FunctionType::get(builder.getVoidTy(), {builder.getPtrTy()}, false);
  auto *function = llvm::Function::Create(
      signature, llvm::Function::ExternalLinkage, functionName, module.get());
  function->setUWTableKind(llvm::UWTableKind::Async);

  auto *entry = llvm::BasicBlock::Create(*context, "entry", function);
  builder.SetInsertPoint(entry);

  EmitContext emitContext{*module, builder, function->getArg(0)};
  for (const auto &insn : info.insns) {
    emitContext.pc = emitContext.runtimeFunctions.loadPC();
    auto *length = llvm::ConstantInt::get(emitContext.pc->getType(), isa::getILen(insn.m_opc));
    emitContext.nextPc = builder.CreateAdd(emitContext.pc, length, "next_pc");

    findEmitter(insn.m_opc)(emitContext, insn);

    emitContext.runtimeFunctions.storePC(emitContext.nextPc);
    emitContext.runtimeFunctions.increaseICount();
  }
  builder.CreateRetVoid();

  if (llvm::verifyFunction(*function)) {
    throw std::runtime_error("Invalid LLVM IR for " + functionName);
  }

  optimizationPipeline_->run(*function);

  auto tracker = jit_->getMainJITDylib().createResourceTracker();
  if (!codeResources_->trackers.try_emplace(info.startPc, tracker).second) {
    throw std::logic_error("JIT block already exists: " + functionName);
  }

  if (auto error = jit_->addIRModule(
          tracker,
          llvm::orc::ThreadSafeModule(std::move(module), std::move(context)))) {
    auto cleanupError = codeResources_->remove(info.startPc);
    throw std::runtime_error("Failed to add LLVM module: " +
                             llvm::toString(llvm::joinErrors(
                                 std::move(error), std::move(cleanupError))));
  }

  auto symbol = jit_->lookup(functionName);
  if (!symbol) {
    auto cleanupError = codeResources_->remove(info.startPc);
    throw std::runtime_error("Failed to find JIT function: " +
                             llvm::toString(llvm::joinErrors(
                                 symbol.takeError(), std::move(cleanupError))));
  }

  return symbol->toPtr<JitFunction>();
}

} // namespace prot::engine
