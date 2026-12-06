#pragma once

#include "base_jit.hh"

#include <memory>

namespace llvm::orc {
class LLJIT;
}

namespace prot::engine {

class LlvmJitEngine final : public JitEngine {
public:
  LlvmJitEngine();
  ~LlvmJitEngine() override;

  LlvmJitEngine(const LlvmJitEngine &) = delete;
  LlvmJitEngine &operator=(const LlvmJitEngine &) = delete;
  LlvmJitEngine(LlvmJitEngine &&) = delete;
  LlvmJitEngine &operator=(LlvmJitEngine &&) = delete;

private:
  struct CodeResources;
  struct OptimizationPipeline;

  std::unique_ptr<llvm::orc::LLJIT> jit_;
  std::unique_ptr<CodeResources> codeResources_;
  std::unique_ptr<OptimizationPipeline> optimizationPipeline_;

  JitFunction translate(const BBInfo &info) override;
  void onBlockEvicted(isa::Addr startPc) override;
};

} // namespace prot::engine
