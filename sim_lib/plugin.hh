#ifndef PROT_PLUGIN_HH_INCLUDED
#define PROT_PLUGIN_HH_INCLUDED

#include "events.hh"

#include <dlfcn.h>
#include <stdexcept>
#include <string>

namespace prot::plugins {

class Plugin : public events::HartListener {
public:
  Plugin() = delete;
  explicit Plugin(std::string dll_path, void* ctx)
      : handler_(initPlugin(dll_path, ctx)) {}

  Plugin(const Plugin &) = delete;
  Plugin &operator=(const Plugin &) = delete;
  Plugin(Plugin &&) = delete;
  Plugin &operator=(Plugin &&) = delete;
  ~Plugin() {
    unsubscribeAll();
    dlclose(handler_);
  }

  using InitFunc = void (*)(void *);
  static constexpr std::string kInitFuncSym = "protea_plugin_init";

private:

  static constexpr auto initPlugin = [](std::string dll_path, void* ctx) {
    void *handle = dlopen(dll_path.c_str(), RTLD_LAZY | RTLD_LOCAL);

    if (!handle) {
      throw std::runtime_error(dlerror());
    }

    InitFunc init = (InitFunc)dlsym(handle, kInitFuncSym.c_str());

    if (!init) {
      throw std::runtime_error(dlerror());
    }

    init(ctx);

    return handle;
  };

  void *handler_;
};
} // namespace prot::plugins

#endif // PROT_EVENTS_IMPL_HH_INCLUDED
