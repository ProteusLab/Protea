#ifndef PROT_EVENTS_IMPL_HH_INCLUDED
#define PROT_EVENTS_IMPL_HH_INCLUDED

#include <cassert>
#include <list>
#include <memory>
#include <tuple>
#include <utility>

namespace prot::events::details {

template <typename Event> using HandlerType = typename Event::handler_type;

template <typename... Events> struct EventList;

template <typename EventList> class EventListener;

template <typename... Events> class EventListener<EventList<Events...>> {
public:
  EventListener() = default;

  template <typename Event>
  void subscribeTo(std::list<HandlerType<Event>> &handlers,
                   const HandlerType<Event> &handler) {
    std::get<Subscriptions<Event>>(subscriptions_)
        .push_back(std::make_unique<Subscription<Event>>(handlers, handler));
  }

  void unsubscribeAll() {
    (std::get<Subscriptions<Events>>(subscriptions_).clear(), ...);
  }

  EventListener(const EventListener &) = delete;
  EventListener &operator=(const EventListener &) = delete;
  EventListener(EventListener &&) = delete;
  EventListener &operator=(EventListener &&) = default;

  virtual ~EventListener() = default;

private:
  template <typename Event> struct Subscription {
    using Handler = HandlerType<Event>;

    Subscription(std::list<Handler> &handlers, const Handler &handler)
        : handlers_(&handlers), sub_(handlers.insert(handlers.end(), handler)) {
    }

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

  template <typename Event>
  using Subscriptions = std::list<std::unique_ptr<Subscription<Event>>>;

  std::tuple<Subscriptions<Events>...> subscriptions_;
};

template <typename EventList> class EventManager;

template <typename... Events> class EventManager<EventList<Events...>> {
public:
  using Listener = EventListener<EventList<Events...>>;

  EventManager() = default;
  EventManager(const EventManager &) = delete;
  EventManager &operator=(const EventManager &) = delete;
  EventManager(EventManager &&) = delete;
  EventManager &operator=(EventManager &&) = delete;
  ~EventManager() = default;

  template <typename Event, typename... Args> void emit(Args&... args) {
    const auto &listeners = std::get<EventCtx<Event>>(events_).events;
    if (listeners.empty())
      return;
    for (const auto &handler : listeners) {
      handler(args...);
    }
  }

  template <typename Event>
  void subscribe(Listener &listener, HandlerType<Event> handler) {
    auto &handlers = std::get<EventCtx<Event>>(events_).events;
    listener.template subscribeTo<Event>(handlers, std::move(handler));
  }

  void unsubscribe(Listener &listener) { listener.unsubscribeAll(); }

  template <typename Event> void setEnabled(bool enabled) {
    std::get<EventCtx<Event>>(events_).enabled = enabled;
  }

private:
  template <typename Event> struct EventCtx {
    std::list<HandlerType<Event>> events;
  };

  std::tuple<EventCtx<Events>...> events_;
};

} // namespace prot::events::details

#endif // PROT_EVENTS_IMPL_HH_INCLUDED
