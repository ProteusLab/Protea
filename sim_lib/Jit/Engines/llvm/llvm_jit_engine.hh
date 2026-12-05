#pragma once

#include "base_jit.hh"

namespace prot::engine {

class LlvmJitEngine final : public JitEngine {
private:
  JitFunction translate(const BBInfo &) override;
};

} // namespace prot::engine
