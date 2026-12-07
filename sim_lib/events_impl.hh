#ifndef PROT_EVENTS_IMPL_HH_INCLUDED
#define PROT_EVENTS_IMPL_HH_INCLUDED

#include <cassert>
#include <functional>
#include <list>
#include <tuple>
#include <utility>

namespace prot::events {

template <typename... Events> struct EventList {};

using Handler = std::function<void()>;

class EventListener {
public:
  void subscribeTo(std::list<Handler> &handlers, Handler handler) {
    subscriptions_.emplace_back(handlers, std::move(handler));
  }

  void unsubscribeAll() noexcept { subscriptions_.clear(); }

  virtual ~EventListener() = default;

private:
  struct Subscription {
    Subscription(std::list<Handler> &handlers, Handler &&handler)
        : handlers_(&handlers),
          sub_(handlers.insert(handlers.end(), std::move(handler))) {}

    Subscription(const Subscription &) = delete;
    Subscription &operator=(const Subscription &) = delete;
    Subscription(Subscription &&) = delete;
    Subscription &operator=(Subscription &&) = delete;

    ~Subscription() noexcept(false) {
      if (auto *handlers = std::exchange(handlers_, nullptr)) {
        handlers->erase(sub_);
      }
    }

  private:
    std::list<Handler> *handlers_;
    std::list<Handler>::iterator sub_;
  };
  std::list<Subscription> subscriptions_;
};

template <typename EventList> class EventManager;

template <typename... Events> class EventManager<EventList<Events...>> {
public:
  EventManager() = default;
  EventManager(const EventManager &) = delete;
  EventManager &operator=(const EventManager &) = delete;
  EventManager(EventManager &&) = delete;
  EventManager &operator=(EventManager &&) = delete;
  ~EventManager() = default;

  template <typename Event> void emit() {
    if (std::get<EventCtx<Event>>(events_).enabled) {
      const auto &listeners = std::get<EventCtx<Event>>(events_).events;
      for (const auto &handler : listeners) {
        handler();
      }
    }
  }

  template <typename Event>
  void subscribe(EventListener &listener, Handler handler) {
    auto &handlers = std::get<EventCtx<Event>>(events_).events;
    listener.subscribeTo(handlers, std::move(handler));
  }

  void unsubscribe(EventListener &listener) noexcept {
    listener.unsubscribeAll();
  }

  template <typename Event> void setEnabled(bool enabled) {
    std::get<EventCtx<Event>>(events_).enabled = enabled;
  }

private:
  template <typename Event> struct EventCtx {
    bool enabled = true;
    std::list<Handler> events;
  };

  std::tuple<EventCtx<Events>...> events_;
};

} // namespace prot::events

#endif // PROT_EVENTS_IMPL_HH_INCLUDED
