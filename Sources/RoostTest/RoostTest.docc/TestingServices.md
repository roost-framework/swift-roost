# Testing jobs, mail, channels, and streams

Sign requests in, and inspect the jobs, mail, store values, channel events, and
server-sent events an app produces.

## Overview

``TestApp`` replaces each external service with an in-process one that a test
can read: an in-memory job queue, a mailbox, and a memory key-value store, all
new for each test app. Channels and server-sent events run in process too.
None of them needs a server.

### Sign a request in

``TestSession/signedIn(token:)`` returns the session that `conn.loginUser(_:token:)`
leaves, so a request starts signed in without going through the login form.
Pass it as a request's `session`:

```swift
// `token` is a session token the app stored for the user.
let page = try await app.get("/bookmarks", session: TestSession.signedIn(token: token))
#expect(page.status == .ok)
```

``TestSession/signedIn(_:token:)`` also stores the user's `authID`, as
`conn.loginUser(user, token:)` does. A ``TestBrowser`` does the same for every
later request with `await browser.signIn(token: token)`. Either way the app's
own plug, such as a generated app's `fetchCurrentUser()`, looks the token up,
so the token must exist in the database the test app uses.

### Inspect jobs

`app.jobs` is an `InMemoryJobQueue`, whatever ``/Roost/RoostApp/jobs`` says,
so tests need no job tables. By default a pushed job runs inside `push`, in
the request that pushes it. Pass `runJobsInline: false` to keep jobs instead,
and read them by type:

```swift
let app = try await TestApp(ReadingRoom.self, runJobsInline: false)
_ = try await app.post("/users", form: ["email": "ada@example.com"])

let pending = app.jobs.pending(WelcomeEmailJob.self)
#expect(pending.map(\.parameters.email) == ["ada@example.com"])
```

- A job that throws when it runs inline is retried at once, without backoff,
  up to its retry strategy's attempts. `push` doesn't throw; read
  `app.jobs.failedAttempts(_:)` and `app.jobs.discarded(_:)` instead.
- Nothing runs the jobs `pending(_:)` returns. To run one, keep the default
  inline mode.
- `app.jobs.triggerScheduled(_:)` runs a job from
  ``/Roost/RoostApp/scheduledJobs`` at once, and `app.jobs.schedule` lists
  them.
- A job that runs in a test gets the app's database client in
  `context.spectro`, as it does in the running app. With
  `TestApp(_:repository:)`, as under `withTestRollback`, `TestApp` creates no
  client, so `context.spectro` is `nil`: a job can't write outside the test's
  transaction, and one that needs the database finds none.

### Read the mail

`app.mailbox` collects what requests send through `conn.mailer`, and what
jobs send through `context.mailer`, whatever ``/Roost/RoostApp/mailer`` says,
so tests send no mail:

```swift
let sent = await app.mailbox.sentEmails
#expect(sent.map(\.to) == ["ada@example.com"])
await app.mailbox.reset()
```

Mail sent with `Mailer.deliver(_:)` goes to `Mailer.delivery` instead, not to
the mailbox. See
<doc:/Roost/SendingEmail>.

### Read and seed the store

`app.store` is the store behind `conn.store`, a new `MemoryKeyValueStore`
unless you pass one with values already set:

```swift
let store = MemoryKeyValueStore()
try await store.set(.signups, to: 41)
let app = try await TestApp(ReadingRoom.self, store: store)
_ = try await app.post("/signup", json: form)
#expect(try await app.store.get(.signups) == 42)
```

See <doc:/Roost/KeyValueStores>.

### Join channels

`app.connectSocket(_:)` returns a ``TestChannelSocket``, an in-process client
that joins topics and pushes events without a WebSocket. Its socket carries
the `assigns` passed to `TestApp`, in place of
``/Roost/RoostApp/authenticateSocket(_:)``, and its path argument isn't used:

```swift
let app = try await TestApp(ChatApp.self, assigns: ["userID": userID, "userName": "Ada"])
let socket = try await app.connectSocket("/socket")
let reply = try await socket.join("room:lobby")
#expect(reply.status == "ok")

// The room channel broadcasts each new_msg to the topic, this socket included.
try await socket.push(event: "new_msg", payload: ["body": "Hello"])
let message = try await socket.receive(event: "new_msg")
#expect(message["body"] as? String == "Hello")

let online = await app.presence.list("room:lobby")
#expect(online.map(\.key) == [userID.uuidString])
```

- `join(_:payload:)` throws when the channel's `join` rejects the socket, or
  when no channel serves the topic.
- `push(event:payload:)` sends to the topic the socket joined last.
- `receive(event:timeout:)` waits until the event arrives. After five seconds,
  or the `timeout:` you pass, it throws ``ChannelReceiveTimeout``, which names
  the events that did arrive. `receivedEvents(named:)` returns what arrived so
  far without waiting.
- `connectSocket(_:)` doesn't check its path: an app has one socket.
- `app.channels.broadcast(topic:event:payload:)` pushes a server event to the
  topic's sockets, and `app.presence.list(_:)` returns who's present.
- Every `TestApp` of one app type shares a single channel registry, so sockets
  from two test apps exchange broadcasts. Tests of one app's channels that
  run in parallel see each other's sockets and presence: mark their suite
  `.serialized`, or give each test its own topics.

### Collect server-sent events

`app.collectSSE(_:count:timeout:then:)` requests an SSE route, runs the
closure once the route has subscribed, and returns up to `count` events, or
fewer when `timeout` passes first:

```swift
let events = try await app.collectSSE("/live/orders", count: 1) {
    await DashboardApp.broadcaster.publish(event)
}
#expect(events.first?.event == "order_confirmed")
```

For a `.stream` body, the action runs after the handler returns. A `.producer`
starts when the transport reads it. Send a comment such as `": ready\n\n"`
or an initial snapshot after subscribing. `collectSSE` waits for that first
write before running the action, ignores comments and handles events split
across writes. If a producer sends nothing, the timeout expires without
running the action. Producer failures propagate to the test.

The request carries the `assigns` passed to `TestApp`, and no cookies or
session.

### Check links

`app.unroutedLinks(in:)` reports the links, form targets, and redirect in a
response that no route serves. See <doc:TestingHTTP#Check-that-links-resolve>.
