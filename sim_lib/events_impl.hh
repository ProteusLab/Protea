#ifndef PROT_EVENTS_IMPL_HH_INCLUDED
#define PROT_EVENTS_IMPL_HH_INCLUDED

#include <cassert>
#include <list>
#include <tuple>
#include <utility>

namespace prot::events {

template <typename Event> using HandlerType = typename Event::handler_type;

template <typename... Events> struct EventList;

template <typename EventList> class EventListener;

template <typename... Events> class EventListener<EventList<Events...>> {
public:
  EventListener() = default;

  template <typename Event>
  void subscribeTo(std::list<HandlerType<Event>> &handlers,
                   HandlerType<Event> handler) {
    std::get<std::list<Subscription<Event>>>(subscriptions_)
        .emplace_back(handlers, std::move(handler));
  }

  void unsubscribeAll() {
    (std::get<std::list<Subscription<Events>>>(subscriptions_).clear(), ...);
  }

  EventListener(const EventListener &) = delete;
  EventListener &operator=(const EventListener &) = delete;
  EventListener(EventListener &&) = delete;
  EventListener &operator=(EventListener &&) = delete;

  virtual ~EventListener() = default;

private:
  template <typename Event> struct Subscription {
    using Handler = HandlerType<Event>;

    Subscription(std::list<Handler> &handlers, Handler &&handler)
        : handlers_(&handlers),
          sub_(handlers.insert(handlers.end(), std::move(handler))) {}

    Subscription(const Subscription &) = delete;
    Subscription &operator=(const Subscription &) = delete;
    Subscription(Subscription &&) = delete;
    Subscription &operator=(Subscription &&) = delete;

    ~Subscription() {
      if (auto *handlers = std::exchange(handlers_, nullptr)) {
        handlers->erase(sub_);
      }
    }

  private:
    std::list<Handler> *handlers_;
    std::list<Handler>::iterator sub_;
  };

  std::tuple<std::list<Subscription<Events>>...> subscriptions_;
};

template <typename EventList> class EventManager;

template <typename... Events> class EventManager<EventList<Events...>> {
public:
  using EventListener = prot::events::EventListener<EventList<Events...>>;

  EventManager() = default;
  EventManager(const EventManager &) = delete;
  EventManager &operator=(const EventManager &) = delete;
  EventManager(EventManager &&) = delete;
  EventManager &operator=(EventManager &&) = delete;
  ~EventManager() = default;

  template <typename Event, typename... Args> void emit(Args&... args) {
    if (std::get<EventCtx<Event>>(events_).enabled) {
      const auto &listeners = std::get<EventCtx<Event>>(events_).events;
      for (const auto &handler : listeners) {
        handler(args...);
      }
    }
  }

  template <typename Event>
  void subscribe(EventListener &listener, HandlerType<Event> handler) {
    auto &handlers = std::get<EventCtx<Event>>(events_).events;
    listener.template subscribeTo<Event>(handlers, std::move(handler));
  }

  void unsubscribe(EventListener &listener) { listener.unsubscribeAll(); }

  template <typename Event> void setEnabled(bool enabled) {
    std::get<EventCtx<Event>>(events_).enabled = enabled;
  }

private:
  template <typename Event> struct EventCtx {
    bool enabled = true;
    std::list<HandlerType<Event>> events;
  };

  std::tuple<EventCtx<Events>...> events_;
};

} // namespace prot::events

#endif // PROT_EVENTS_IMPL_HH_INCLUDED
