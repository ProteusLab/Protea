#ifndef PROT_EVENTS_HH_INCLUDED
#define PROT_EVENTS_HH_INCLUDED

#include "events_impl.hh"
#include "isa.hh"
#include <functional>

namespace prot::state {
class CPU;
} // namespace prot::state

namespace prot::events {

struct PreInst {
  using handler_type = std::function<void(state::CPU *)>;
};
struct PostInst {
  using handler_type = std::function<void(state::CPU *, isa::Addr)>;
};
struct Halt {
  using handler_type = std::function<void(state::CPU *)>;
};
struct CpuMemRead {
  using handler_type = std::function<void(void *)>;
};
struct CpuMemWrite {
  using handler_type = std::function<void(void *)>;
};
struct MemWrite {
  using handler_type = std::function<void(void *)>;
};
struct MemRead {
  using handler_type = std::function<void(void *)>;
};

using HartEventList = details::EventList<PreInst, PostInst, Halt, CpuMemRead,
                                         CpuMemWrite, MemWrite, MemRead>;
using HartEventManager = details::EventManager<HartEventList>;
using HartListener = HartEventManager::Listener;

} // namespace prot::events

#endif // PROT_EVENTS_HH_INCLUDED