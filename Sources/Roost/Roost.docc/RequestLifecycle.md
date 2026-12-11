# The request lifecycle

Follow a request from the server to the response, in the order Roost runs each step.

## Overview

A Phoenix request goes through the endpoint's plugs, then the router's
pipelines, then the controller. A Roost request takes the same path. Every
step is a Nexus `Plug`, a `(Connection) async throws -> Connection` function,
and the connection is a value each step returns changed.

`RoostApp.main()` and `RoostTest`'s `TestApp` build this pipeline with the same
function, so a test exercises the steps the server runs, apart from the HTTP
listener.

### The steps, in order

1. **Live reload**, in the `dev` environment only. A `GET /_roost/live-reload`
   gets its event stream here, before any plug runs: no session, no logging.
   See <doc:RoutingAndMiddleware#Reload-the-browser-during-development>.
2. **Services.** One plug assigns what the app configured: the database client
   (`conn.spectro` and `conn.repo()`), a repository a test injected, the
   key-value store (`conn.store`), the mailer (`conn.mailer`), the job queue
   (`conn.jobs`), the PubSub (`conn.pubSub`), the channel registry, the
   ``RoostApp/layout``, and the live pages. It also attaches the recorder
   that later holds the matched route.
3. **The session**, when ``RoostApp/sessionStore`` is set. The session plug
   loads the session named by the cookie, `_roost_session`, or starts a new
   one. An app that installs `session(store:cookieName:ttl:)` in its `plugs`
   instead loads it in the next step.
4. **The app's plugs**, ``RoostApp/plugs`` in order, such as
   `roost_requestLogger()`, `roost_staticFiles()`, `browserPlugs()`, and a
   generated app's `fetchCurrentUser()`. This is the endpoint's plug list,
   and the router's `:browser` pipeline when you list `browserPlugs()` here.
5. **The router.** It matches the method and path, records the route and
   controller action, then runs the matched route's plugs: those of its
   `scope`, then the controller's ``Controller/plugs`` for that action, then
   the action. No match is a 404, or a 405 when the path matches another
   method. When several routes match, the most specific wins, whatever the
   order of `routes`: a fixed segment beats a parameter, and a parameter beats
   a wildcard, so `/monitors/new` wins over `/monitors/:id`. Routes alike keep
   the order they're declared in. Phoenix tries routes in order instead.

Any step can halt the connection, as `requireAuth()` does when it redirects,
and the steps after it don't run.

### Errors keep what the completed steps did

Each step of 2 to 5 runs inside its own error rescue. When a step throws, the
error response starts from the connection the step received, so it keeps the
session, the assigns, and the response headers of the steps that completed.
The router is a single step: an error in a scope plug, a controller plug, or
an action keeps the connection as it was when routing began.

The rescue turns the error into a response:

- a `NexusHTTPError`, or an error that conforms to ``HTTPErrorConvertible``,
  gets its own status;
- an uncaught ``ValidationErrors`` gets a 422, with the field errors as JSON
  for a JSON request;
- Spectro's `SpectroError.notFound`, which `repo.getOrFail`, a query's
  `firstOrFail`, and a ``ScopedRepo`` throw for a record that isn't there,
  gets a 404;
- any other error is a 500, logged in full, with its detail in the response
  only in `dev`.

JSON clients get JSON and browsers an HTML page, which
``RoostApp/customErrorPage`` can replace. Because the request logger and
tracing run in step 4, before the router, they read the matched route from
the recorder even when an error replaced the connection, and log the action
that failed.

### The session is saved before the response hooks

After the last step, Roost writes the session to its store and waits for the
write to finish, on every response, including redirects, halted requests, and
error responses. Then the server runs the response hooks that plugs registered
with `registerBeforeSend`, last registered first, such as `compress()`, the
request logger's log line, and the session cookie.

A failed session write becomes an error response, without the session cookie,
so a browser never holds a cookie for a session that wasn't saved. A test reads
the session right after a request returns, with no delay.

### Channel sockets and live pages

A WebSocket upgrade to the app's channel socket doesn't reach the router. It
runs steps 2 to 4, so the app's plugs see it, then
``RoostApp/authenticateSocket(_:)``; a plug that halts refuses the socket.
See <doc:Channels>.

A live page's stream and event requests are ordinary routes under the page's
path, so they run every step, including the plugs of the page's scope. See
<doc:LivePages#Plugs-in-a-live-pages-scope>.

## See Also

- <doc:RoutingAndMiddleware>
- <doc:Controllers>
- <doc:AuthenticationAndSessions>
