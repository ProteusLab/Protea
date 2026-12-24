#ifndef PROT_PLUGIN_EXTERN_HH_INCLUDED
#define PROT_PLUGIN_EXTERN_HH_INCLUDED
/* This file should include every plugin in Protea. */

#include "events.hh"
#include <string>

namespace prot::plugins {
class Plugin;

struct PluginInitCtx {
  events::HartEventManager *event_manager;
  Plugin *plugin;
};

/* This function calls to initialize plugin in EventManager. */
const std::string& getInitFuncSym() {
    static const std::string kInitFuncSym = "protea_plugin_init";
    return kInitFuncSym;
}

} // namespace prot::plugins

#endif // PROT_PLUGIN_EXTERN_HH_INCLUDED
