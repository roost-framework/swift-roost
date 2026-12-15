# Live pages

Render HTML on the server, then update it through ESW's SSE stream and POST events.

## Define a page and its route

A ``LivePage`` is an ESW `Interactive` page whose mount and event methods receive
the current ``Nexus/Connection``. The connection contains the same authenticated
scope and repository as a controller, including repositories injected by tests.

```swift
import Roost

struct Counter: LivePage {
    func mount(_ conn: Connection, context: LiveContext) async throws -> Int { 0 }

    func handleEvent(_ event: LiveEvent, state: Int, conn: Connection) async throws -> Int {
        guard event.name == "increment" else { throw LiveError.invalidEvent }
        return state + 1
    }

    func render(_ count: Int) -> ESWLiveRender {
        #live("<button esw-click=\"increment\">Count: {count}</button>")
    }
}

@main
struct CounterApp: RoostApp {
    let sessionStore: (any SessionStore)? = MemorySessionStore()
    var plugs: [Plug] { browserPlugs() }

    @RouteBuilder var routes: [Route] {
        live("/", Counter(), title: "Counter")
    }
}
```

`handleEvent(_:state:conn:)` is optional: a page the browser only displays
leaves it out, and an event it receives fails with `LiveError.invalidEvent`.
Use the overload with `conn` for browser events. The live route sends
broadcasts directly to `handleInfo(_:state:conn:)`, even when the page
implements ESW's shorter event handler. During the initial render,
`LiveError.unauthorized` produces HTTP 403 and `LiveError.notFound` produces
404. Check access in `mount` or `authorize` before returning private HTML.

``live(_:_:title:capacity:lifetime:authorize:)`` returns three routes: the page
at its path, and the page's stream and events under `path/_live/`. The page
applies the application's normal layout and creates a session-owned instance.
It builds the stream's and the events' URLs from the request's own path, so a
`scope` prefix applies to all three routes, and the scope's plugs run on every
request:

```swift
scope("/", through: [requireAuth()]) {
    live("/bookmarks", BookmarksLive(), title: "Your reading queue")
}
// `delete` redirects to the list, which the live page serves.
resources("/bookmarks", BookmarkController.self, except: [.index])
```

A ``Resource()`` controller would need an index view for its convention.
Declare it `@Resource(except: [.index])` instead: the controller then has no
`index` action, and `resources("/bookmarks", BookmarkController.self)` routes
the six others.

The page's `LiveContext` holds the request's query parameters and its path
parameters, which win over a query parameter of the same name. A path can't
hold a wildcard. `App routes` lists the four routes.

The app runs each page's host and stops it before the HTTP server drains
connections, closing open streams and pending live sessions. `TestApp` stops
them in `shutdown()`. Only the pages in ``RoostApp/routes`` are run this way:
a `live(...)` evaluated in a `Router` built by hand serves the page, but
nothing stops its host and no broadcast reaches it. Ordinary ESW `Interactive`
views also work when they don't need a connection, with ``LiveRoute``.

``LiveRoute`` remains available: create a stable instance, include its
`routes` at the router's top level and the instance in ``RoostApp/services``,
and render its page from a controller with `render(_:title:context:)`. Its
transport sits at its own `path`, which a `scope` doesn't change.

## Load secondary data after the page opens

With an ESW checkout that provides `AsyncResult`, a live page can render its
main content immediately and load an independent value in the background.
For example, a page can receive a service that reads a public score.

```swift
struct ScorePage: LivePage {
    struct State: Sendable { var score: AsyncResult<Int> = .loading }
    let fetch: @Sendable () async throws -> Int

    func mount(_ conn: Connection, context: LiveContext) async throws -> State {
        assignAsync(\.score, fetch)
        return State()
    }

    func render(_ state: State) -> ESWLiveRender {
        let label: String
        switch state.score {
        case .loading: label = "Loading…"
        case .success(let score): label = String(score)
        case .failure: label = "Score unavailable"
        }
        return #live("<p>{label}</p>")
    }
}
```

The initial HTTP render skips the load. The first stream connection starts it.
You can also call `assignAsync` from `handleParams`, `handleEvent` or `handleInfo`.
A refresh of the same field replaces the previous load. A stream reconnect
keeps the existing work. Closing the page's session cancels it.

The task runs without the request's task-local values. Capture a scoped identifier
and a service that can check access when reading the data. Avoid capturing
`conn`, a transaction-bound repository, or the whole page state. Keep writes
and authorization of the page itself in the normal request flow. Roost keeps
the verified form token and origin for the later render.

Load only what the page displays. A deferred query still stores its result in
the page state. A chart should keep a bounded series of points, for example.

## Reuse domain actions

In the reading-list example, the event handler calls
`try await conn.bookmarks().setRead(id: id, read: read)`, exactly like the ordinary
POST controller. It then reloads the list and renders its new state. The reader
scope still constrains the database update; a browser-supplied ID grants no
access by itself.

The `authorize` closure runs on the page and on its client, stream and event
requests. Use it to require the appropriate authenticated scope. Handlers should
also apply domain authorization when they perform writes. The connection passed
to a handler belongs to that event's request, including after it waits behind
another event. Store page data in `State`; don't retain a connection, transaction,
or request-scoped repository in that state.

Mount runs for initial HTTP rendering and once more for the first connected
stream. `context.isConnected` distinguishes these calls. Keep mount read-only;
use event handlers for mutations. Validate the parameters in `context` as any
other input: `context.parameter("id", as: UUID.self)` returns nil for a missing
or malformed ID, and `event.value("id", as: UUID.self)` does the same for an
event's field. See ``ParameterValue``. Reconnection to an existing instance reuses
its state and sends a complete snapshot, without calling mount again.

Session changes and response headers belong in ordinary controller responses.
Live handlers return new page state, not a modified connection. A handler can
send the browser to another page with `try LiveNavigation.redirect(to:)`, which
accepts a path on this site.

## Update open pages from the server

A page can listen to topics and handle messages the server broadcasts to them,
like a Phoenix LiveView subscribed to PubSub. Declare the message type as `Info`,
the page's topics, and the state a message leads to. The message type belongs
to the domain, so a context can send it without knowing which pages listen:

```swift
enum BookmarkEvent: Codable, Sendable { case changed }

struct BookmarksLive: LivePage {
    typealias Info = BookmarkEvent

    func topics(_ conn: Connection, context: LiveContext) throws -> [String] {
        [try conn.bookmarks().topic]
    }

    func handleInfo(_ info: BookmarkEvent, state: State, conn: Connection) async throws -> State {
        var next = state
        next.bookmarks = try await conn.bookmarks().list()
        return next
    }

    // mount, handleEvent, and render as before
}
```

Broadcast after a write with ``RoostPubSub/broadcast(_:to:)``, from a context,
a controller, or another page's handler. `conn.pubSub` works in every app:
Roost uses an in-memory PubSub when ``RoostApp/pubSub`` is `nil`.

```swift
struct BookmarksContext {
    let pubSub: any RoostPubSub
    // ...

    private func changed() async {
        await pubSub.broadcast(BookmarkEvent.changed, to: topic)
    }
}
```

The synchronous method above still runs for the initial HTML request, so
a thrown error can prevent rendering. Roost selects subscriptions again
after the first connected mount, before `handleParams`. By default it
calls the synchronous method with the stream request.
For a topic chosen by an organization membership loaded in `mount`, store
its ID in `State` and implement this method instead.

```swift
func topics(_ conn: Connection, context: LiveContext, state: State) async throws -> [String] {
    ["organization:\(state.organizationID):bookmarks"]
}
```

This method can also await a repository query. Use an authorized ID from
the mounted state. Reconnecting to an existing session reuses its topics.
Invalidate the session if membership changes. `handleInfo` receives
the request of the page's open stream, with its repository and authenticated
scope, and the page's new render streams to its browser. A browser can't send a
message: the event that carries one is rejected when it comes from a browser.

Roost sends JSON on the PubSub topic `roost.live`. It matches each page's
`Info` by its full Swift type name by default. A private type, including one
nested inside a private page, can have a different reflected name in each
process. Give it a stable name with ``LiveBroadcastMessage`` when using
``ValkeyPubSub`` across replicas.

```swift
enum BookmarkEvent: LiveBroadcastMessage {
    static let broadcastName = "bookmarks.changed.v1"
    case changed
}
```

Use the same name only for compatible payloads. Treat adding or changing the
name as a wire change. During a rolling upgrade, replicas with different tags
ignore each other's messages. Receivers also drop payloads they cannot decode.
A page without messages keeps the default `Info`, `Never`.

`broadcast` returns once the PubSub has published the message, without waiting
for the pages; a failed publish is logged. The page whose handler broadcasts
doesn't receive the message, because its handler already returns its new state.
Each other page handles the message in turn with its own events. An event its
browser sent before the new render arrived is rejected as stale: the client
shows an error and resynchronizes, and the reader repeats the action.

Delivery reaches only pages with an open stream. A disconnected page misses the
message and keeps its previous state when it reconnects, because reconnection
doesn't mount the page again.

A ``LiveRoute`` created by hand doesn't receive these broadcasts. Its own
``LiveRoute/broadcast(_:to:)`` delivers within this process, or to every
server when the route was created with a `pubSub`.

## Keep state in the URL

A page can keep part of its state in the URL, such as a filter or a page
number, so that a reload, a bookmark, or back and forward restore it, like
Phoenix's `handle_params`. Read the URL in
``LivePage/handleParams(_:state:conn:)``:

```swift
func handleParams(_ location: LiveLocation, state: State, conn: Connection) async throws -> State {
    var next = state
    next.page = max(1, location.value("page", as: Int.self) ?? 1)
    return next
}
```

It runs after each mount, with the request's URL; when a link with `esw-patch`
changes the URL without loading a page; when the reader goes back or forward;
and after a handler calls `try LiveNavigation.patch(to:)`, or
`patch(to:replace: true)` to replace the history entry:

```html
<a href="/bookmarks?page={page + 1}" esw-patch>Next</a>
```

`conn` is the request that brought the URL: the page's, its stream's, or the
event's. The address bar already shows the URL when the method runs, so fall
back to a default for a value you can't use rather than throwing. A page that
leaves the method out keeps its state, and reads its initial query from
`context.parameters` in mount.

## Set the page title

The `title:` of `live(_:_:title:)` names every page of the route. A page whose
title depends on its state, such as the record it shows, returns it from
`title(_:)`, like a LiveView that assigns `page_title`:

```swift
func title(_ state: State) -> String? { state.monitor.name }
```

The first response's `<title>` uses it, and every update carries the title of
its state, so the browser tab follows a rename, a broadcast, or a patch to
another record. A page that returns `nil`, the default, keeps the route's
title.

## Templates and browser behavior

A `.live.hesw` template returns `ESWLiveRender`. It supports typed views,
components, and keyed lists:

```html
<li :for={bookmark in bookmarks} :key={bookmark.id} id={"bookmark-\(bookmark.id)"}>
    {bookmark.title}
</li>
```

Use both a stable `:key` for render diffs and a stable HTML `id` for DOM identity.
`<.form>` and field components receive Roost's rendering context during mount and
all event renders. For native form fallback, give the form a normal action and
add `attributes={["esw-submit": "save"]}`. ESW intercepts it when connected;
without JavaScript it submits through the normal controller. Include any IDs the
handler needs as hidden fields. `esw-click`, `esw-value-*`, `esw-change`, key,
focus and window bindings, `esw-throttle`, `esw-disable-with` and JavaScript
hooks are also available; see ESW's browser integration guide. Live file
uploads are not implemented, and moving to another live page loads it.

For live forms, `roost gen live` sets `esw-debounce="300"` on the form.
During `validate`, show a field error only if `event.isUsed(field)` is true.
Keep the full changeset for validation. On `save`, run validation again and
show every error, including the fields the user skipped.

Every live page loads ESW's client, from the app's bundled copy, at one path:
`/_live/assets/esw-live.js`. The app serves it once it declares a live page,
to every visitor, as Phoenix serves `phoenix_live_view.js`: no scope plug or
`authorize` runs for it. All pages share one instance of the module, so one
script registers the hooks of every page, like the `hooks` a Phoenix app passes
to `LiveSocket`:

```javascript
// A module the layout loads: <script type="module" src="/js/hooks.js"></script>
import { registerHooks } from "/_live/assets/esw-live.js";

registerHooks({
  Chart: {
    mounted() { /* this.el is the element with esw-hook="Chart" */ },
  },
});
```

### Load Chart.js in a hook

To try a pinned ES module in `Public/js/hooks.js`, add
`import Chart from "https://cdn.jsdelivr.net/npm/chart.js@4.5.0/auto/+esm"`.
To serve the chart without a network request to the CDN, copy the complete
browser bundle, including its dependencies, into the app's public directory.

```sh
npm install --prefix assets --save-exact chart.js@4.5.0
mkdir -p Public/vendor
cp assets/node_modules/chart.js/dist/chart.umd.js Public/vendor/chart.js
```

Commit the lockfile. Either commit the vendor file too or recreate it using
`npm ci --prefix assets` and the copy step before packaging `Public/`. Load
the local bundle before the module in `layout.esw`.

```html
<script src="/vendor/chart.js"></script>
<script type="module" src="/js/hooks.js"></script>
```

The local build exposes `window.Chart`. Put a `<canvas esw-ignore></canvas>`
inside a stable element with `id="latency"`, `esw-hook="Chart"` and a
`data-points` attribute containing a JSON array of numbers. Use the same
shared ESW client as the rest of the app.

```javascript
import { registerHooks } from "/_live/assets/esw-live.js"
const Chart = window.Chart
function series(el) {
  const values = JSON.parse(el.dataset.points)
  return { labels: values.map((_, i) => i + 1), datasets: [{ label: "ms", data: values }] }
}
registerHooks({
  Chart: {
    mounted() {
      this.chart = new Chart(this.el.querySelector("canvas"), { type: "line", data: series(this.el) })
    },
    updated() {
      this.chart.data = series(this.el)
      this.chart.update()
    },
    destroyed() { this.chart.destroy() }
  }
})
```

### Diagnose a reconnecting stream

Check the Network panel for one open `/_live/…/stream` per instance. A series
of 200 responses with the same instance and `Last-Event-ID` indicates
reconnection. A short time to headers says little about the lifetime of a
stream. Compare a clean browser profile with the affected profile and check
extensions and content blockers individually. Compare the direct server with
the proxy. A RoostTest producer test can isolate delivery inside the app,
but it cannot reproduce a browser closing a network connection.

The client exposes `data-esw-state` and `aria-busy` on the live root. Listen on
that root for `esw:status`, `esw:update`, and `esw:error` to present loading,
reconnection, and failure states. These events don't bubble. The example keeps
an error visible through a reconnect and clears it after a successful event.

## Sessions, failures, and deployment

A real Roost session store is required. Instances belong to a random owner token
in that session, bound additionally to its authentication token. Event endpoints
validate CSRF themselves, even if outer middleware skips JSON validation. Other
sessions cannot subscribe or send events to an instance. Responses are private
and not cacheable.

Call `await conn.invalidateLivePages()` **before** login, logout, or session
identity changes. This closes the session's pages, including their open streams,
and cancels pending work. A ``LiveRoute`` created by hand needs its own
`await route.invalidate(conn)`. Revoking a database permission should similarly
invalidate affected owners when open views must close immediately; middleware
is not rerun for every update on an already-open stream.

ESW serializes events and remembers up to 128 retryable outcomes per instance.
A browser retry with the same ID and payload gets the original result. With
ESW's `cachesServerEventReplies` option, Roost reserves these slots for the
browser. Each PubSub delivery has a fresh ID, so retaining its patch or error
would waste memory and evict browser replies. Earlier ESW versions share the
slots between both kinds of events. Retry protection ends with the instance.
Use domain transactions and idempotency for external effects.
Application errors are returned as a generic `eventFailed` code, never exception
text. Invalid events do not run handlers. Expired or removed streams return 204,
which stops EventSource; the ESW client then reloads the page, with the
exceptions listed under "Run several servers" below.

### Reuse an expensive fragment

With an ESW checkout that provides `CachedInteractive`, a ``LivePage`` can
skip evaluating part of its template. In this example the chart depends on
`samples`. Updating the counter reuses the chart and still renders the new count.

```swift
struct Dashboard: LivePage, CachedInteractive {
    struct State: Sendable {
        var count = 0
        var samples = [4, 8, 15]
    }

    func mount(_ conn: Connection, context: LiveContext) async throws -> State { State() }

    func handleEvent(_ event: LiveEvent, state: State, conn: Connection) async throws -> State {
        var next = state
        next.count += 1
        return next
    }

    func render(_ state: State, cache: inout LiveRenderCache) -> ESWLiveRender {
        let chart = cache.fragment("chart", input: state.samples) { samples in
            let points = samples.map(String.init).joined(separator: ", ")
            return #live("<p>{points}</p>")
        }
        return #live(#"<section>{chart}<button esw-click="increment">{state.count}</button></section>"#)
    }
}
```

A fragment ID identifies one computation within the page. Put every input that
affects its HTML in the equatable value, including locale or permissions if
they shape its output. Render request-dependent elements such as a CSRF-bearing
form outside the fragment unless their context is part of that input. Each
connected mount starts fresh. A fragment that disappears is computed again
when it returns. The browser receives the usual ESW patches.

### Plugs in a live page's scope

The scope's plugs run on the stream and event requests too. A plug such as
`requireAuth()` that halts one with a redirect keeps the handler from running,
and the ESW client ends in the `expired` state: its EventSource follows the
redirect to a page that isn't an event stream and closes, and its event
request follows it to an answer that isn't a live update, so the client
doesn't apply it, resynchronizes, and expires when the stream fails. A 401,
403 or 404 expires the page at once. The client reloads an expired page, and
the reload follows the plug's redirect: after a logout in another tab, a page
behind `requireAuth()` ends on the login page. So a plug in that scope may halt with a
redirect or an error status. It must not halt with a successful JSON body or
an event stream, which the client could take for the page's own answer.

State and retry history live in memory, with a default fixed lifetime of one
hour and capacity of 1,000 instances per route. This integration uses ESW's
protocol, with bounded queues and heartbeat writes, and does not implement
Phoenix wire compatibility. Broadcasts reach other servers only through a
PubSub.

An idle instance expires 30 seconds after ESW observes its last stream close.
Network failure detection can take longer. A reconnect before expiry starts
with a full snapshot of that instance, including its latest revision.
Valkey does not replay missed broadcasts. Load authoritative data on mount
and use broadcasts to signal that the page should refresh it.

Size `capacity` using a representative page, including its state, render and
event history. Measure the server process at rest, with open streams and after
a broadcast. Close the clients, wait for idle expiry, then open a second wave
to check that the slots are reusable. The Linux probe in
`scripts/production` exercises this sequence with a minimal counter.

## Run several servers

A live page's state and retry history stay in the process that rendered the
page. Sharing sessions through Valkey shares the session, not live state. A
stream request that reaches another server, or the same server after a
restart, gets a 204, and an event gets a 404: the page enters the `expired`
state and the event doesn't run.

So the load balancer must send a browser's page request and its live requests,
the page's path and everything under it such as `/bookmarks/_live/`, to the
same server. Key that affinity on a cookie the load balancer sets itself:

- Don't hash `_roost_session`. A new visitor's first page sets it in the same
  response that renders the page, so that request has none, and
  `renewSessionID()` changes it at login.
- Don't hash the client's address. Visitors behind one NAT share it, and a
  mobile network can change it between two requests.

A deploy or a restart still expires every open page. The ESW client reloads an
expired page, which renders a new one. It leaves the page `expired` when a
field on it holds an edit the server hasn't acknowledged, while the tab is
hidden, and when it reloaded the page for this reason less than 10 seconds
ago. Offer a reload for those cases. `esw:status` doesn't bubble, so listen on
each live root:

```js
for (const root of document.querySelectorAll("[data-esw-live]")) {
  root.addEventListener("esw:status", event => {
    if (event.detail.state === "expired") {
      document.querySelector("#reload-banner").hidden = false;
    }
  });
}
```

To keep expired pages open instead, call `preventDefault()` on the `esw:reload`
event that the client dispatches on each expired root before it reloads.
