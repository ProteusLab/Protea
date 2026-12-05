#pragma once

#include "base_jit.hh"

namespace prot::engine {

class CachedInterpreter final : public JitEngine {
private:
  JitFunction translate(const BBInfo & /* unused */) override {
    return nullptr;
  }
};

} // namespace prot::engine
