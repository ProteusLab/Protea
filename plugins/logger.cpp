#include "cpu_state.hh"
#include "plugin.hh"

#include <print>

namespace {
void logInstruction(prot::state::CPU *cpu) {
  std::print("pc=0x{:x}\n", cpu->getPC());
}
} // namespace

extern "C" void protea_plugin_init(const prot::plugins::PluginInitCtx *ctx) {
  ctx->event_manager->subscribe<prot::events::PreInst>(*ctx->plugin,
                                                       logInstruction);
}
