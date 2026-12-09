# Spec: A live page in one line, and broadcasts from the domain

**Status:** Approved
**Date:** 2026-12-09
**Depends on:** nothing. Do part B first: part A's registry delivers its messages.

---

## 1. Goal

Phoenix serves a live page with `live "/path", Module`, and a context
broadcasts on PubSub without knowing who listens. In Roost 2.5 the example app
wires its live page in four places, and its domain context names the page.

## 2. What exists

- `examples/Roost/Sources/RoostExample/App.swift` declares
  `static let readingQueue = LiveRoute(...)`, lists it in `services`, and adds
  `Self.readingQueue.routes` at the router's top level. Login, logout and
  registration call `RoostExample.readingQueue.invalidate(conn)`.
- The page is served by `BookmarkController.index`, and its transport sits at
  another path, `/_live/bookmarks`. `LiveRoute` writes that fixed path into
  the HTML, which is why a `scope` prefix breaks it.
- `BookmarksContext.changed()` calls
  `RoostExample.readingQueue.broadcast(.changed, to: topic)`, and the message
  type, `BookmarksLive.Info`, is declared in the page.
- A Nexus `Route` holds a method, a path and a handler, and `scope` rebuilds
  it from those, so a route can't carry a service.
- `conn.pubSub` stops the process when the app has no PubSub.

## 3. Part B: broadcast from the domain

```swift
extension RoostPubSub {
    /// Sends `info` to the live pages that listen to `topic`, on every server
    /// that shares this PubSub. Skips the page whose handler is running.
    public func broadcast<Info: Codable & Sendable>(_ info: Info, to topic: String) async
}
```

- All live broadcasts travel on one PubSub topic, `roost.live`, as channels
  use one topic per router. The payload holds the topic, a tag for the type
  (`String(reflecting: Info.self)`), the JSON, and the sender.
- The live registry subscribes once and delivers to the pages whose `Info`
  type matches the tag. A page with another `Info` on the same topic ignores
  the message.
- `roost_applicationPipeline` uses an in-memory PubSub when the app has none
  and always assigns `PubSubKey`, so `conn.pubSub` works in every app.
  `TestApp.pubSub` returns it.
- A failed publish is logged, as `LiveRoute.broadcast` does.

The example moves the message to the domain:

```swift
enum BookmarkEvent: Codable, Sendable { case changed }   // in Contexts/

struct BookmarksContext: ResourceContext {
    let pubSub: any RoostPubSub
    // init(repo:reader:pubSub:), and init(_ conn:) passes conn.pubSub
    private func changed() async { await pubSub.broadcast(BookmarkEvent.changed, to: topic) }
}

struct BookmarksLive: LivePage { typealias Info = BookmarkEvent }
```

## 4. Part A: `live(...)`

```swift
public func live<Page: LivePage>(
    _ path: String, _ page: Page, title: String = "",
    capacity: Int = 1_000, lifetime: Duration = .seconds(3_600),
    authorize: @escaping @Sendable (Connection) async throws -> Void = { _ in }
) -> [Route] where Page.Info: Codable

extension Connection {
    /// Closes this session's live pages. Call it before login and logout.
    public func invalidateLivePages() async
}
```

- `live()` returns four routes: the page at `path`, and its assets, stream and
  events under `path/_live/`. The page handler builds the fragment's URLs from
  the request's own path, so a `scope` prefix applies to all four and the
  scope's plugs run on the transport requests.
- The page handler builds the `LiveContext`: its parameters are the query
  parameters merged with the path parameters, which win.
- Roost collects the pages through a task-local that
  `roost_applicationPipeline` binds while it evaluates `app.routes`. Nothing is
  global. An internal `Service` holds the hosts; `main()` runs it between the
  server and `app.services`, which keeps today's shutdown order, and
  `TestApp.shutdown()` stops it.
- The registry travels on the connection as an internal assign, which is how
  `invalidateLivePages()` reaches every page.
- A path with a wildcard is rejected with a precondition.
- `LiveRoute` and its `render` stay public and are not deprecated in this
  release. The release after it deprecates the static pattern.

The example's routes become:

```swift
scope("/", through: [requireAuth()]) {
    live("/bookmarks", BookmarksLive(), title: "Your reading queue")
}
resources("/bookmarks", BookmarkController.self, except: [.index])
```

`BookmarkController.index()` goes, and so do the `static let` and `services`.

## 5. A halted transport request

With the transport inside the scope, a plug such as `requireAuth()` may answer
a stream or an event request with a redirect to the login page. The page must
then end in the `expired` state, and an event must never look as if it ran.
Read `esw-live.js` in the ESW version Roost resolves, write a test for the
case, and pick the smallest change that guarantees it. If Roost can't
guarantee it, document which plugs a live page's scope may hold.

## 6. Files

- New `Sources/Roost/Live/LiveBroadcast.swift` and
  `Sources/Roost/Live/LiveRegistration.swift`.
- `Sources/Roost/Live/LiveRoute.swift`, `RequestPipeline.swift`,
  `RoostApp.swift`, `Sources/RoostTest/TestApp.swift`.
- The example: `App.swift`, `BookmarkController.swift`, `BookmarksContext.swift`,
  `BookmarksLive.swift`, `SessionController.swift`,
  `RegistrationController.swift`, and its tests.

## 7. Tests

- A context's broadcast reaches the page; the sender is skipped; another
  `Info` type on the same topic is ignored; two pipelines that share one
  in-memory PubSub behave as two servers; `conn.pubSub` works without a
  configured PubSub.
- `live()` inside `scope("/admin")`: the fragment's URLs carry the prefix and
  the router serves them; `App routes` lists the four routes; a path parameter
  and a query parameter reach `LiveContext`; a scope's plug halts a transport
  request; `authorize` runs on all four; `invalidateLivePages` closes an open
  stream; `TestApp.shutdown` closes the hosts.

## 8. Documentation

Rewrite "Define a page and its route" and "Update open pages from the server"
in `Sources/Roost/Roost.docc/LivePages.md`. Update `ProjectStatus.md`.
`CHANGELOG.md`, under Unreleased, with an optional **Upgrade** note that
replaces the static `LiveRoute`, its `services` entry, its routes and its
`invalidate` calls.

## 9. Risks

- `conn[PubSubKey.self]` is no longer nil in an app without a PubSub.
- A `live()` evaluated in a `Router` built by hand serves the page, but nothing
  stops its host and no broadcast reaches it. Say so in the documentation.
- A page without messages has `Info == Never`. Check that it compiles under
  the `Codable` constraint.

## 10. Out of scope

Live state shared between servers, and mounting a page again after a restart
(spec 28, section 5, documents the affinity that replaces them). Presence
across servers.

## 11. Done when

`swift build` prints no warnings, `swift test` passes, the example builds and
its tests pass (`examples/Roost/check`, which needs PostgreSQL), and
`python3 scripts/build_docs.py` passes.
