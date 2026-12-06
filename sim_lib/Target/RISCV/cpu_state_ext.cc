#include "cpu_state.hh"

#include <cstdio>
#include <cstdlib>

namespace prot::state {

void CPU::sysCall() {
  switch (const auto syscallNum = getXRegs<isa::Word>(17)) {
  case 93:
    doExit(getXRegs<isa::Word>(10));
    break;
  default:
    std::fprintf(stderr, "Unknown syscall w/ num %u\n", syscallNum);
    std::exit(EXIT_FAILURE);
  }
}

} // namespace prot::state
