#ifndef PROT_EVENTS_HH_INCLUDED
#define PROT_EVENTS_HH_INCLUDED

#include "events_impl.hh"
#include <functional>

namespace prot::events {

struct PreInst {
  using handler_type = std::function<void(void *)>;
};
struct PostInst {
  using handler_type = std::function<void(void *)>;
};
struct MemRead {
  using handler_type = std::function<void(void *)>;
};
struct MemWrite {
  using handler_type = std::function<void(void *)>;
};

using HartEventList = EventList<PreInst, PostInst, MemRead, MemWrite>;
using HartEvents = EventManager<HartEventList>;
using HartListener = HartEvents::EventListener;

} // namespace prot::events

#endif // PROT_EVENTS_HH_INCLUDED