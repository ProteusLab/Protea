#ifndef PROT_PLUGIN_HH_INCLUDED
#define PROT_PLUGIN_HH_INCLUDED

#include "events_impl.hh"

#include <dlfcn.h>
#include <stdexcept>
#include <string>
#include <string_view>


namespace prot::plugins {

struct PreInsn;
struct PostInsn;
struct MemRead;
struct MemWrite;

using InstEvents = prot::events::EventList<PreInsn, PostInsn, MemRead, MemWrite>;

class Plugin : public events::EventListener {
public:

  Plugin() = delete;
  Plugin(const std::string_view dll_path) : handle_(openLibrary(dll_path)) {}

  Plugin(const Plugin &) = delete;
  Plugin &operator=(const Plugin &) = delete;
  Plugin(Plugin &&) = delete;
  Plugin &operator=(Plugin &&) = delete;
  ~Plugin() {
    unsubscribeAll();
    dlclose(handle_);
  }

private:
  static constexpr auto openLibrary = [](const std::string_view dll_path) {
    const std::string path(dll_path);
    void *handle = dlopen(path.c_str(), RTLD_NOW | RTLD_LOCAL);

    if (!handle) {
      throw std::runtime_error(dlerror());
    }

    return handle;
  };

  using InitFunc = void (*)(void *);
  static constexpr std::string kInitFuncSym = "protea_plugin_init";
  void *handle_;
};
} // namespace prot::plug

#endif // PROT_EVENTS_IMPL_HH_INCLUDED
