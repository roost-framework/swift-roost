# Routes and middleware

Describe HTTP behavior in Swift and keep request processing explicit.

## Overview

``RoostApp`` uses the route builder and connection types from Nexus. Routes
name a controller action, which accepts a connection and returns the connection
containing its response. Asynchronous actions can call a context, and throwing
actions can report an HTTP error. <doc:Controllers> covers controllers,
`resources`, and permitted parameters in full.

### Return a response

```swift
import Roost

struct GreetingController: Controller {
    enum Action: String, ControllerAction { case show }

    static func action(_ action: Action) -> Plug {
        switch action {
        case .show: show
        }
    }

    static func show(_ conn: Connection) async throws -> Connection {
        let name = conn.params["name"] ?? "world"
        return try conn.json(value: ["greeting": "Hello, \(name)!"])
    }
}

@RouteBuilder
func greetingRoutes() -> [Route] {
    GET("/greeting/:name", GreetingController.self, .show)

    GET("/health") { conn in
        conn.text("ok")
    }
}
```

Include `greetingRoutes()` in your application's `routes` builder. Route
parameters come from `conn.params`; query parameters come from
`conn.queryParams`. `conn.text` and `conn.html` return text responses, while
`conn.json(value:)` encodes an `Encodable & Sendable` value. A closure route,
like `/health` here, suits a small endpoint; application endpoints use
controllers so requests are logged and traced by action.

For a UUID path parameter, use `try conn.requireParam("id")`. An invalid
identifier becomes a 400 response before you query the repository. Name another
type to read it instead:

```swift
let id: UUID = try conn.requireParam("id")
let page = try conn.requireParam("page", as: Int.self)
let tab = conn.param("tab", as: Tab.self) ?? .open  // nil when absent or invalid
```

The same reading works wherever Roost hands you text: `conn.sessionValue(_:as:)`,
`conn.authenticatedUserID(as:)`, a live page's `context.parameter(_:as:)`, and
`value(_:as:)` on a `LiveLocation` or a `LiveEvent`. `String`, `Int`, `Int64`,
`Double`, `Bool` and `UUID` conform to ``ParameterValue``. A `Bool` reads
`true`, `on` and `1`, or `false`, `off` and `0`, as forms decode a checkbox. An
enum with raw values conforms by declaring it:

```swift
enum Tab: String, ParameterValue {
    case open, closed
}
```

### Install middleware

Override `plugs` on the application to choose middleware and its order:

```swift
var plugs: [Plug] {
    [requestId(), roost_requestLogger(), roost_staticFiles()] + browserPlugs()
}
```

This replaces the default request-ID and logging list, so include those helpers
when you still want them. `roost_requestLogger()` logs each request once, with
its controller action and parameters, hiding secrets such as passwords and
tokens. Add `tracing()` for distributed tracing spans. See
<doc:Controllers#Log-and-trace-each-action>. Configure a session store as shown in
<doc:AuthenticationAndSessions> before using the browser pipeline.

``browserPlugs(maxBodySize:maxBodySizes:except:)`` installs:

1. Body parsing with a 1 MiB limit.
2. Method override for HTML forms.
3. Flash loading.
4. CSRF protection, including cookie-authenticated JSON requests.

### Serve browser forms and a webhook in the same app

When only some routes use cookies for authentication, split the four plugs
above. The router needs the parsed form and its `_method` before it can match
a POST to a PUT route. Flash and CSRF can run after matching, inside a scope.

```swift
var plugs: [Plug] { [bodyParser(), roost_methodOverride()] }

let browser = NamedPipeline {
    flashPlug()
    roost_csrfProtection()
}

@RouteBuilder var routes: [Route] {
    scope("/", pipelines: [browser]) {
        GET("/settings", SettingsController.self, .edit)
        PUT("/settings", SettingsController.self, .update)
    }
    POST("/hooks/:id", WebhookController.self, .create)
}
```

Keep the session store configured. Browser routes still check CSRF on JSON
writes. The webhook controller must verify its own credentials, such as a
signature, and ignore session cookies for authentication. The route parameter
identifies the webhook.

### Serve a JSON API beside the pages

An API whose clients send a bearer token has no cookie and no CSRF token.
Leave its prefix out of the CSRF check, and mark it as JSON, as Phoenix's
`:api` pipeline does with `plug :accepts, ["json"]`:

```swift
var plugs: [Plug] {
    [requestId(), roost_requestLogger(), acceptsJSON(under: ["/api"])] + browserPlugs(except: ["/api"])
}
```

Under `/api`, errors are JSON whatever `Accept` says, including `curl`'s
`*/*`, and so is the 404 of a path no route covers. Outside development the
body names only the status, as a message may describe the server. Throw a
``ClientError`` for a message written for the client, which every environment
shows:

```swift
guard let monitor = try await context.find(id) else {
    throw ClientError(.notFound, "No monitor here")
}
// {"error": "Not Found", "message": "No monitor here", "status": "404"}
```

`JSONEncoder.api` writes snake_case keys, split before digits as well
(`uptime24h` becomes `uptime_24h`), and ISO 8601 dates.
`JSONDecoder.api` reads them back. A property wrapped in ``Nullable`` writes
`null` when it has no value, where a synthesized `Encodable` leaves its key out:

```swift
struct MonitorJSON: Encodable {
    var name: String
    var uptime24h: Double
    @Nullable var openIncidentID: UUID?
}

return try conn.json(value: MonitorJSON(monitor), encoder: .api)
```

### Group related routes

```swift
@RouteBuilder
func applicationRoutes() -> [Route] {
    scope("/api") {
        resources("/recipes", RecipeAPIController.self, only: [.index, .show])
    }
}
```

The endpoints are `/api/recipes` and `/api/recipes/:id`. A scope can also carry
middleware. Declare a reusable pipeline as a `NamedPipeline` value, so routers in
different files share it and a misspelled name is a compile error:

```swift
let authenticated = NamedPipeline { requireAuth() }

@RouteBuilder
func privateRoutes() -> [Route] {
    scope("/account", pipelines: [authenticated]) {
        GET("/", AccountController.self, .show)
    }
}
```

`requireAuth()` runs after the application has loaded the current user. For a
plug that applies to some of one controller's actions, use the controller's
``Controller/plugs`` instead.

### Follow the request lifecycle

Roost injects application services, installs the configured session store,
runs application middleware, and dispatches the router. The server and
`RoostTest.TestApp` use this same composition.

Each middleware step is wrapped in error handling. If a step throws, the error
response retains the connection returned by the last completed step. Session
writes finish before response hooks run, including on redirects and halted
responses. A failed session write produces an error without advertising an
unsaved session cookie.
See <doc:RequestLifecycle> for each step in order.

Business operations belong in contexts that accept a repository. An action
should permit its input, obtain trusted identity, call the context, and render
or redirect.
See <doc:DataAndMigrations> and <doc:AuthenticationAndSessions>.

### Reload the browser during development

In the `dev` environment, Roost keeps open pages in step with the development
server. It adds a small script to HTML responses, which listens for events at
`/_roost/live-reload`:

- When a `.css` file under `Public/` changes, such as the `Public/css/app.css`
  that Tailwind rewrites while `roost server` runs, the page loads the new
  stylesheet before removing the old one. It keeps its state and scroll position.
- When the server restarts, the page reloads once.

The script is added to buffered HTML before response hooks such as `compress()`
encode it. JSON, files from `Public/`, streams, and HEAD responses are
unchanged. In `test` and `prod`, including `RoostTest.TestApp`, Roost serves
neither the endpoint nor the script, so applications need no configuration.
