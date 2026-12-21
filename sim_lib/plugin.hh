#ifndef PROT_PLUGIN_HH_INCLUDED
#define PROT_PLUGIN_HH_INCLUDED

#include "events.hh"
#include "plugin_extern.hh"

#include <dlfcn.h>
#include <stdexcept>
#include <string>

namespace prot::plugins {

class Plugin : public events::HartListener {
public:
  Plugin() = delete;

  explicit Plugin(std::string dll_path)
      : plugin_dll_(openPlugin(dll_path)),
        init_handler_(getInitFunc(plugin_dll_)) {}

  void SubscribeTo(events::HartEventManager *mngr) {
    assert(mngr);
    const PluginInitCtx ctx{mngr, this};
    init_handler_(&ctx);
  }

  Plugin(const Plugin &) = delete;
  Plugin &operator=(const Plugin &) = delete;
  Plugin(Plugin &&) = delete;
  Plugin &operator=(Plugin &&) = delete;
  ~Plugin() {
    unsubscribeAll();
    dlclose(plugin_dll_);
  }

  using InitFunc = void (*)(const PluginInitCtx *);

private:
  static constexpr auto openPlugin = [](std::string dll_path) {
    void *plugin_dll = dlopen(dll_path.c_str(), RTLD_LAZY | RTLD_LOCAL);
    if (!plugin_dll) {
      throw std::runtime_error(dlerror());
    }
    return plugin_dll;
  };

  static constexpr auto getInitFunc = [](void *plugin_dll) {
    InitFunc init =
        reinterpret_cast<InitFunc>(dlsym(plugin_dll, getInitFuncSym().c_str()));
    if (!init) {
      throw std::runtime_error(dlerror());
    }

    return init;
  };

  void *plugin_dll_;
  InitFunc init_handler_;
};
} // namespace prot::plugins

#endif // PROT_EVENTS_IMPL_HH_INCLUDED
