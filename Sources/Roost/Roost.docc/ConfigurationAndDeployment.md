# Configuration and deployment

Configure the application explicitly and ship its runtime files with the executable.

## Overview

Application configuration lives in Swift through ``RoostApp``. Environment
variables select runtime values; Roost does not automatically load `.env` files.

### Select the runtime environment

``Roost/Roost/env`` defaults to `dev`. Set `ROOST_ENV` to `dev`, `test`, or `prod`.
The process value is read once; the test harness uses a task-local override
without mutating global process variables.

| Variable | Behavior |
| --- | --- |
| `ROOST_HOST` | Default `127.0.0.1`. Use `0.0.0.0` when a container must accept connections from outside itself. |
| `ROOST_PORT` | Default `8080`. |
| `ROOST_URL` | The app's public address, such as `https://example.com`, for ``Roost/Roost/url(_:)``. Unset, it's `http://ROOST_HOST:ROOST_PORT`, except in production, where building a link throws. |
| `DATABASE_URL` | The whole connection, in the form hosting platforms hand out: `postgres://user:password@host:port/database?sslmode=require`. Each part it contains takes precedence over the `DB_*` variable below. |
| `DB_HOST` | Default `localhost`. |
| `DB_PORT` | Default `5432`. |
| `DB_USER` | Default `postgres`. Set your actual database role. |
| `DB_PASSWORD` | Default `postgres`. Set your actual database password. |
| `DB_NAME` | Explicit database name for development and production. |
| `ROOST_TEST_DATABASE_URL`, `ROOST_TEST_DB_NAME` | URL or database name for tests, including `ROOST_ENV=test roost db setup`. The test URL takes precedence. |
| `ROOST_SECRET_KEY_BASE` | At least 32 random bytes, such as the output of `openssl rand -base64 48`, from which ``CookieSessionStore`` derives its key. Production requires it when the app uses that store; give every server the same value. |
| `ROOST_STORE_URL` | The key-value store, such as `valkey://cache.internal:6379`. Unset, the store is in memory. Needs the `Valkey` trait; see <doc:KeyValueStores>. |
| `ROOST_SMTP_URL` | The SMTP relay for the default ``RoostApp/mailer``: `smtps://user:password@host:465` or `smtp://user:password@host:587` (STARTTLS), or `smtp://localhost:1025?tls=none` for a local relay without TLS. Unset, emails are logged, with a warning in production. See <doc:SendingEmail>. |

Explicit host, port, username, password, and `tls` arguments to
`Database.postgres(...)` take precedence over `DATABASE_URL` and the
corresponding variables. A database name in `DATABASE_URL`, or else `DB_NAME`,
takes precedence over the supplied base database name in development and production.
Tests read only the dedicated test variables for these overrides. Without an override, a
supplied base receives `_dev` or `_test` in those environments and remains
unchanged in production. With no name at all, development and tests use
`roost_dev` and `roost_test`; production fails.

The connection is unencrypted unless `DATABASE_URL` carries an `sslmode`, or
the app passes `tls:` to `Database.postgres(...)`. libpq, and so `psql`, tries
TLS first when a URL has none; Roost doesn't. A URL that works in `psql` can
therefore be refused by a server that requires TLS, with an error that ends in
"no encryption": add `?sslmode=require` to it. The modes are libpq's:
`require` encrypts without checking the server's certificate, `verify-ca` also
requires a certificate signed by a trusted authority, and `verify-full` also
requires it to name the host. `disable` is the default. The app's connections,
its `migrate` and `db` commands, and ``PostgresJobQueue`` all use the same
setting. Roost doesn't fall back to an unencrypted connection, so `prefer` and
`allow` stop the app at launch, as does a URL it can't read.

### Budget PostgreSQL connections

A replica can cap its Spectro pool with ``Database/Pool``. With no override,
Spectro defaults to four connections per detected core and a ten-second wait.

```swift
var database: Database? {
    .postgres(pool: .init(maxConnections: 8, acquireTimeout: .milliseconds(500)))
}
```

Budget for the maximum number of simultaneous processes during a rollout.
With eight connections per process, three regular replicas and one extra
replica during deployment can use 32 connections. Reserve additional slots
for workers with separate pools, migrations, monitoring and administration.

The timeout covers acquiring a connection. PostgreSQL statement and lock
timeouts govern work after checkout. When the acquisition deadline expires,
Roost maps `SpectroError.connectionPoolExhausted` to HTTP 503 for requests
and live events. Keep automatic retries limited to idempotent work.
Repeated saturation calls for checking transaction length, query latency
and the server's remaining connection budget before increasing the cap.

### Keep build overrides separate

| Variable | Build-time purpose |
| --- | --- |
| `ROOST_FRAMEWORK_PATH` | Explicit framework checkout. Takes precedence over the framework in `ROOST_ECOSYSTEM_PATH`. |
| `ROOST_ESW_PATH` | Optional ESW development checkout, taking precedence over ecosystem mode. |
| `ROOST_ECOSYSTEM_PATH` | Parent of `swift-roost` (or `Roost`), `Spectro`, `Nexus` and `esw`. Set it for both generation and compilation to work on the local packages. |

Leave all three overrides unset to resolve published Roost,
ESW, Spectro, and Nexus. These values affect SwiftPM resolution, not database
selection.

### Build and package a release

From an application root:

```sh
swift build -c release
export ROOST_ENV=prod
export ROOST_HOST=0.0.0.0
export ROOST_PORT=8080
export ROOST_URL=https://reading.example.com
export ROOST_SMTP_URL=smtps://apikey:secret@smtp.example.com:465
export DB_NAME=reading_room
# Export DB_HOST, DB_PORT, DB_USER, and DB_PASSWORD for the target database.

.build/release/ReadingRoom migrate up
.build/release/ReadingRoom
```

Run migrations explicitly before starting the app. Ship `Public/` with the
executable, and the `<Package>_<Target>.resources` directory (`.bundle` on
macOS) that SwiftPM builds next to it: a ``RoostApp/migrations`` registry reads
the SQL it bundles from there, and without it `App migrate` stops with "unable
to find bundle". An app without a registry reads `Sources/Migrations/` from
its working directory instead: ship it and run from the directory containing
it. Preserve any other SwiftPM resource bundles your application uses.

### Deploy with Docker

This walk-through takes an app generated by roost-cli to a container behind a
load balancer. Each step says what Roost does and what you add.

**Build the image.** `roost gen dockerfile` writes a `Dockerfile` and a
`.dockerignore`, and leaves existing ones alone. The build stage uses
`swift:6.3.3-noble`, installs `zlib1g-dev`, runs `swift package resolve`, and
builds the app with `swift build -c release`. The runtime stage uses
`swift:6.3.3-noble-slim` with `zlib1g`, and holds the executable as
`/app/app`, its resource bundles, `Public/`, and, for an app without a
migration registry, `Sources/Migrations/`. It sets `ROOST_ENV=prod`,
`ROOST_HOST=0.0.0.0`, and `ROOST_PORT=8080`, exposes port 8080, and runs the
executable as its entry point. Resolution builds the published Roost release
the app's `Package.swift` requires (`from: "4.1.0"` in an app roost-cli 3.11
creates), so the build context needs no framework checkout.

```sh
roost gen dockerfile
docker build -t reading_room .
```

The build doesn't run Tailwind, and `.dockerignore` leaves out `.build/`, where
roost-cli keeps the Tailwind binary: run `roost build` first so that
`Public/css/app.css` is current. Generated apps ignore `Package.resolved` in
git; commit it if every image should build the same dependency versions.

The release build needs more than 2 GB of memory. A builder limited to that
stops it with `signal 9` or "cannot allocate memory": give the builder more
memory, or build the image where it has some.

**Configure it.** Pass the configuration as environment variables at run time,
not in the image: `DATABASE_URL`, or `DB_HOST`, `DB_PORT`, `DB_USER`,
`DB_PASSWORD`, and `DB_NAME`; production requires a database name unless the
app names its database; `ROOST_URL` for
links in emails; `ROOST_SMTP_URL` for mail; `ROOST_STORE_URL` for a Valkey
store; `ROOST_SECRET_KEY_BASE` for ``CookieSessionStore``. The table above lists each one. Roost doesn't read `.env` files.

```sh
docker run --env-file production.env -p 8080:8080 reading_room
```

**Migrate as a release step.** Starting the server never migrates. The
executable is the entry point, so arguments after the image name reach it, and
`migrate up` runs against the configured database and exits. Run it once per
release, before the new version takes traffic:

```sh
docker run --rm --env-file production.env reading_room migrate up
```

The image holds the executable's resource bundles, where an app with a
``RoostApp/migrations`` registry finds the SQL it bundles, and
`Sources/Migrations/`, where an app without a registry reads its SQL.

**Add a health check.** ``health(_:timeout:)`` adds a `GET /health` route.
It answers 200 when the app's database answers `SELECT 1` within three
seconds, and 503 otherwise, so a load balancer or a platform stops sending
traffic to an instance that lost its database. Put it outside any scope that
requires a signed-in user:

```swift
@RouteBuilder var routes: [Route] {
    health()
    // …
}
```

A plug in ``RoostApp/plugs``, such as `requireAuth()`, runs before every
route, so a health route can't skip it; keep such plugs in scopes. The runtime
stage installs only `zlib1g`, so install curl there before adding Docker's
`HEALTHCHECK`:

```dockerfile
RUN apt-get update && apt-get install -y --no-install-recommends curl && \
    rm -rf /var/lib/apt/lists/*
HEALTHCHECK --interval=10s --timeout=3s --start-period=10s \
    CMD curl -fsS http://127.0.0.1:8080/health || exit 1
```

**Know what the generated Dockerfile lacks.** Beyond the steps above:

- It runs the app as root. Add a user and a `USER` line.
- It has no `HEALTHCHECK`, and the runtime image has no tool to run one.
- It caches nothing across builds except dependency resolution, so each build
  compiles every dependency again.
- `.dockerignore` doesn't leave out `.env` files, which `COPY . .` sends to the
  build stage. Only the files the runtime stage copies reach the final image,
  but add them to `.dockerignore` all the same.

### Stop on SIGTERM

`docker stop`, Kubernetes, and most platforms send SIGTERM, then SIGKILL after
a grace period, ten seconds by default with Docker. ``RoostApp/main()`` runs
the app's services in a swift-service-lifecycle `ServiceGroup` that shuts down
gracefully on SIGTERM and SIGINT.

1. Roost refuses new channel upgrades and returns 503 for new HTTP requests,
   including health checks, while the listener is still open.
2. The app's own ``RoostApp/services`` stop in reverse order.
3. Live pages close their streams and pending sessions.
4. The HTTP server stops accepting connections and lets requests in progress
   finish. Channel sockets close, and phoenix.js reconnects elsewhere.
5. A ``PostgresJobQueue`` gives running jobs 30 seconds to finish, then the
   PubSub and store connections close.
6. The database client closes, and the process exits.

For a rolling deployment, start a replacement and wait for its readiness
checks. Remove the old replica from rotation and allow routing changes to
propagate before sending SIGTERM. Existing live sessions need affinity until
the old replica stops. A new process mounts a fresh page.

Roost sets no deadline of its own. Set the platform's grace period longer
than the combined service shutdown, request drain and job budget. Exercise
it with a real request and open streams. The generated Dockerfile's
`ENTRYPOINT` uses the exec form, so the signal reaches the app directly.

### End TLS

Either end TLS at a proxy or load balancer and keep the app on HTTP, or serve
HTTPS from the app.

Behind a proxy, the app speaks HTTP/1.1. Keep it unreachable except through the
proxy. The proxy must send `X-Forwarded-Proto`: it is how the app knows a
request is HTTPS. `httpsRedirect()` in ``RoostApp/plugs`` redirects requests
whose `X-Forwarded-Proto` isn't `https`, and the session cookie is `Secure`
only when it is `https`. An app
with channels needs a proxy that passes WebSocket upgrades on, with the
original `Host` header; see <doc:Channels>.

To serve HTTPS directly, pass a PEM certificate chain and key to
``ServerConfig``; the server then negotiates HTTP/2 with clients that support
it and falls back to HTTP/1.1:

```swift
var server: ServerConfig {
    ServerConfig(host: "0.0.0.0", port: 443, tls: .init(
        certificatePath: "/etc/ssl/app/fullchain.pem",
        keyPath: "/etc/ssl/app/privkey.pem"
    ))
}
```

A missing certificate or key file, or HTTP/2 requested without TLS, stops the
app at startup with ``ServerConfigError`` before it opens the database. The
certificate is read once at startup, so restart the app after renewing it. An
app with channels serves HTTPS over HTTP/1.1 only. Every request the app
receives over its own TLS is HTTPS: `httpsRedirect()` lets it through, and the
session cookie is `Secure`. The app listens only for TLS, so it never serves a
plain-HTTP request to redirect.

### Run several servers

Each server keeps its own memory, so a second server needs these to move out
of it:

- **Sessions.** A generated app uses ``MemorySessionStore``, which loses
  sessions on restart and doesn't share them. Switch to ``CookieSessionStore``,
  which keeps each session in its encrypted cookie and needs the same
  `ROOST_SECRET_KEY_BASE` on every server, or to ``KeyValueSessionStore``,
  which keeps them in the app's store.
- **The store.** Enable Roost's `Valkey` trait and set `ROOST_STORE_URL`, so
  the store, the sessions in it, and `rateLimit` counts are shared. In
  production, a store that fell back to memory logs a warning the first time
  it's used. See <doc:KeyValueStores>.
- **PubSub.** Return a ``ValkeyPubSub`` from ``RoostApp/pubSub``, so channel
  broadcasts and `pubSub.broadcast(_:to:)` reach every server; see the next
  section.
- **Live pages.** Their state stays in the server that rendered them, so the
  load balancer must send a browser's page and live requests to one server,
  keyed on a cookie it sets itself. See <doc:LivePages#Run-several-servers>.
- **Jobs.** Every server that shares the database runs ``PostgresJobQueue``
  jobs, and one at a time pushes the scheduled ones. The queue creates its
  tables at startup, so read <doc:BackgroundJobs> before deploying new job types.
- **Presence.** It covers each server's own sockets only; see <doc:Channels>.

### Share PubSub between servers

``InMemoryPubSub`` delivers messages within one process. ``ValkeyPubSub``
delivers them between the servers that share a Valkey or Redis server. Like a
Valkey store, it needs Roost's `Valkey` trait. Keep one instance in a static
property, so live routes can share it, and return it from ``RoostApp/pubSub``,
so it runs with the server:

```swift
// Valkey when PUBSUB_URL is set, such as in production; memory otherwise.
static let pubSub: any RoostPubSub = ProcessInfo.processInfo.environment["PUBSUB_URL"]
    .map { PubSub.valkey(url: $0) } ?? PubSub.inMemory()

var pubSub: (any RoostPubSub)? { Self.pubSub }
```

Servers share messages through one Valkey channel, named after the executable
and environment by default, such as `ReadingRoom:prod:pubsub`. Payload values
must be JSON: strings, numbers, booleans, arrays, and dictionaries. A server
disconnected from Valkey misses the messages published meanwhile, and
subscribes again once it reconnects.

If receiving live broadcasts is essential, also check
``ValkeyPubSub/isSubscribed`` before routing traffic. It becomes true after
the subscription opens and false when the client observes a disconnect.
It reports local subscription state. The standard `health()` route checks the
database separately. Keep dependency checks out of the process liveness probe.

### Run startup work deliberately

`RoostApp.configure(for:)` runs during bootstrap. `willStart(spectro:)` runs
after the configured database client is created and before serving requests;
it is skipped when there is no configured client. Keep migrations in the
explicit migration command rather than adding them to every server startup.
