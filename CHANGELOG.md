# Changelog

## Unreleased

- Live pages support ESW's `assignAsync` when the resolved ESW provides
  `AsyncResult`. Deferred renders preserve subscriptions and form tokens
  without holding the request.
- `conn.sendDownload` sends data, a stream or a file for the browser to save,
  as Phoenix's `send_download` does. It sets `Content-Type` from the
  filename and writes `Content-Disposition` with an ASCII fallback and the
  UTF-8 name for filenames outside ASCII.
- `TestApp` reads a body sent with `sendChunked`, `sendFile` or
  `sendDownload` to its end, instead of throwing or returning an empty body.
  An event stream throws an error that points to `collectSSE`.
- `TestApp(_:environment:)` builds and serves the app in another
  environment, such as `.prod`, so a test can check a route production
  doesn't declare.
- `conn.jobs` without a queue no longer stops the process: `push` throws
  `JobQueueNotConfigured`.
- `Email.headers` sends headers such as `Reply-To` and `List-Unsubscribe`.
  `SMTPDelivery` rejects a header it writes itself and a value with a CR or LF.
- `<.input type="checkbox">` puts a hidden `false` input before the box, as
  Phoenix does, so an unchecked box is sent. `FormValues(event)` and the typed
  `value(_:as:)` of `LiveEvent` and `LiveLocation` keep a field's last value,
  as form parsing does, so a live event reads a checkbox's state.
- `browserPlugs(except:)` leaves path prefixes such as `"/api"` out of the
  CSRF check, for routes that authenticate with a bearer token.
- `acceptsJSON(under:)` marks an API's requests, as Phoenix's
  `plug :accepts, ["json"]` does: their errors, and the 404 of a path no
  route covers, are JSON whatever `Accept` says.
- `ClientError` carries a message written for the client, which the JSON
  body and the error page show in every environment.
- `JSONEncoder.api` and `JSONDecoder.api` use snake_case keys split before
  digits (`uptime_24h`) and ISO 8601 dates. `@Nullable` writes `null` for an
  optional with no value instead of leaving its key out.

### Upgrade

- An app that reads a checkbox from `event.values` with `compactMapValues(\.first)`
  now gets the hidden `false`: use `FormValues(event)` instead.

## 4.2.1 — 2026-12-17

Roost is released under the MIT license. No code changes since 4.2.0.

## 4.2.0 — 2026-12-15

Roost 4.2 reads typed values from the text a request carries, so a UUID path
parameter, a live page's query or an event's field no longer needs
`.flatMap(UUID.init(uuidString:))`. In development, live reload reconnects
100 ms after a rebuild. Apps need no change.

- With ESW's `cachesServerEventReplies` option, live pages stop holding
  broadcast patches and errors in the browser retry cache. Apps using an
  earlier ESW keep the previous behavior.
- `ParameterValue` reads a typed value from the text a request carries:
  `conn.param("id", as: UUID.self)`, `conn.sessionValue(_:as:)`,
  `conn.authenticatedUserID(as:)`, a live page's `context.parameter(_:as:)`, and
  `value(_:as:)` on `LiveLocation` and `LiveEvent`. `requireParam(_:as:)` reads any
  of these types and still throws a 400 for a missing or invalid value;
  `requireParam(_:)` still reads a UUID. `String`, `Int`, `Int64`, `Double`, `Bool`
  and `UUID` conform, and so does an enum with raw values that declares it. This
  replaces `params["id"].flatMap(UUID.init(uuidString:))`.
- The reading-list example's `./dev` automatically uses the containing
  framework checkout. With the development CLI it builds once to migrate
  and serve, then reuses Swift Build between edits on supported toolchains.
  Use `./dev --published` to skip checkout detection.
- In development, live reload reconnects 100 ms after the server disconnects
  and backs off to three seconds if it stays offline. A new boot ID still
  triggers one page reload.

## 4.1.0 — 2026-12-13

Roost 4.1 lists an app's migrations from its `Migrations/` directory, caps
each replica's PostgreSQL connections, and drains requests on shutdown.
roost-cli 3.11.0 generates apps on this release.

- The `RoostMigrations` build plugin lists an app's migrations from its
  `Migrations/` directory, as Rails does. Each file is named after its
  migration's ID, and `var migrations: MigrationRegistry? { .discovered }`
  replaces the list in App.swift. SQL bundled from `Migrations/SQL` comes
  first. A misnamed file, or an ID that differs from its file's name, fails
  the build on that file's line. A registry written by hand keeps working.
- Set a replica's PostgreSQL connection cap and acquisition deadline with
  `Database.Pool`. An exhausted pool now returns HTTP 503.
- Live subscriptions are indexed by topic and released with their instance.
  `MemorySessionStore` sweeps expired entries on writes at its cleanup interval.
- `LiveBroadcastMessage.broadcastName` gives private message types a stable
  Valkey tag across replicas. `ValkeyPubSub.isSubscribed` exposes readiness.
- During graceful shutdown, new requests get 503 and new channel upgrades
  are refused before app services stop. Existing HTTP requests can finish.
- Initial live rendering maps authorization failures to 403 and missing pages
  to 404. Routes keep broadcasts separate from the browser's event handler.
- Live pages can select topics asynchronously from the connected mount's state.
  Subscription selection now runs at connection time. Check access to the
  initial HTML in `mount` or the route's `authorize` closure.
- Complete forms and JSON can omit fields with declared Swift defaults.
  An unchecked nonoptional checkbox on a complete form still means false.
- A resource controller can build a `ResourceOperations` context from a scope.
  Existing `ResourceContext` types continue to work. Use `HTTPError` in web
  code and `RoostChannel` and `RoostChannelError` alongside SwiftNIO.
- RoostTest collects SSE from producers and streams, including split frames.

### Upgrade

- Change the `swift-roost` dependency in `Package.swift` to `from: "4.1.0"`
  and run `swift package update`.
- To let the directory list the migrations, rename each file in
  `Sources/<App>/Migrations/` after its migration's `id`, add
  `.plugin(name: "RoostMigrations", package: "swift-roost")` to the app
  target's `plugins`, and replace the registry with
  `var migrations: MigrationRegistry? { .discovered }`. The build names any
  file left to rename.
- A live page now selects its topics when the browser connects. Check access
  to the initial HTML in `mount` or in the route's `authorize` closure.

## 4.0.0 — 2026-12-13

Roost 4 re-exports Nexus 3 and requires Spectro 4.2.0 and ESW 1.16.0.
roost-cli 3.10.0 generates apps on this release.

- Use one `ModelChangeset` for live previews and writes. `requireValid()`
  reports the same local field errors as `repo.save`. With Spectro 4.2,
  `ScopedRepo.save` also enforces ownership in the SQL write.
- Filtered path parameters such as `/ping/:token` now appear as route patterns
  in request logs and traces. Logs, traces, and dev metrics omit raw paths for
  unmatched requests.
- `<.select>` renders a single choice in ESW and live templates. It shares
  field values, labels, hints, and validation errors with the other controls.
- Generated resources return validation errors as JSON with status 422 for
  requests that send or prefer JSON. HTML forms keep their submitted values.
- Decode partial HTML or JSON edits with `conn.permit(Bookmark.editable.partial)`.
  Omitted fields keep their values. Send `false` explicitly to uncheck a Boolean
  in a partial edit.
- Convert typed request edits into a native Spectro changeset with
  `changes.changeset(for:)`. Use `repo.save` to report validation and named
  database constraints through the same form errors. `InputValidation` names
  the validator for a standalone input struct. Its original name `Changeset`
  is also available.
- Distinct background jobs sharing a persisted name now fail registration.
  Implement `static var name: String` for one of the types and keep that name
  stable while jobs are queued. Existing default names are unchanged.
- Form edits preserve fractional seconds and accept mapped JSON column names.
  Migration redo replays only the last applied file, migration generation
  preserves an existing file, and schema comparisons read unquoted dump columns.
  `TestApp` builds the full request pipeline in its test environment.
- Browser and live forms use masked CSRF tokens from Nexus 3.

### Upgrade

- Change the `swift-roost` dependency in `Package.swift` to `from: "4.0.0"`.
  Update any direct Nexus 2 dependency to `from: "3.5.1"` and enable its default
  Hummingbird trait when using the adapter. Run `swift package update`.
- Apps using Nexus session middleware directly must use a secret of at least
  32 bytes. Nexus 2 cookies are rejected, so those users sign in again.
  Roost's own `CookieSessionStore` uses a separate cookie format.
- Access typed assigns through their key types. Nexus now qualifies their
  names. Code catching errors directly around a Nexus pipeline should call
  `PipelineError.unwrap(_:fallback:)`. Responses preserve earlier headers.
  See the [Nexus 3 migration notes](https://github.com/roost-framework/Nexus/releases/tag/3.0.0).
- Existing contexts can keep `validate(_:)`. To adopt the generated pattern,
  put rules in `changeset(_:for:)`, use `requireValid()` for previews and
  `save` for inserts and updates. If you call Spectro directly, use
  `SpectroError.fieldErrors` for failed changeset writes.

- Apps using `Database.postgres` and a custom database for tests must set
  `ROOST_TEST_DATABASE_URL` or `ROOST_TEST_DB_NAME`. These variables also apply
  to `ROOST_ENV=test roost db setup`. The default remains the app's test
  database. Development and production continue to use `DATABASE_URL` and `DB_NAME`.

## 3.6.0 — 2026-12-12

Every live page loads ESW's client from one path, so one script registers the
hooks of every page. roost-cli 3.9.0 generates apps on it.

- Every live page loads ESW's client from one path for the whole app,
  `/_live/assets/esw-live.js`, instead of from `<page>/_live/assets/`. Pages
  then share one instance of the module, so an app's script can
  `import { registerHooks } from "/_live/assets/esw-live.js"`, as ESW's guide
  shows, and register the hooks of every page. Each page loaded its own copy, and
  a hook registered in one copy never ran on a page that had loaded another. The
  app serves the client once it declares a live page; like any public script, no
  scope plug or `authorize` runs for it. `App routes` lists
  `GET /_live/assets/:live_asset` once, last, with no page, instead of an
  assets route under each page. A `LiveRoute` built by hand keeps serving its
  client under its own path.

### Upgrade

A script that imports the client from its page's own path, such as
`import('/bookmarks/_live/assets/esw-live.js')`, must import
`/_live/assets/esw-live.js` instead: the old path answers 404. Importing the
path the page loads returns the module the page runs, so `connectLiveViews()`
and `registerHooks` reach its live roots. A script that found the client
through the page's `<script>` element, such as `import(script.src)`, keeps
working. A tool that reads
`App routes --format json` finds the client's route, with `"endpoint":"assets"`,
`"internal":true` and no `page`, once at the end.

## 3.5.0 — 2026-12-11

Live pages that keep their state in the URL and set their title from it,
routing to the most specific route, edit forms filled from their record, and
each route's handler for `roost routes`. roost-cli 3.8.0 generates apps that
use them.

- When several routes match a request, the most specific wins, whatever the
  order of `routes`: a fixed segment beats a parameter and a parameter beats a
  wildcard, as in Hummingbird's and Vapor's routers. A live page at
  `/monitors/:id` declared above `resources("/monitors", …)` received
  `/monitors/new`, read "new" as an id, and answered 404. Routes alike keep
  their declaration order.
- When `RoostApp.jobs` is a `PostgresJobQueue`, `TestApp`'s queue accepts only
  the job types it lists or `scheduledJobs` schedules, and throws the server's
  "runs only the jobs it lists" error for another. A job left out of
  `JobQueue.postgres(…)` passed every test and failed only on the server. A job
  running inline that pushes an unlisted type fails the push that ran it,
  without a retry. `InMemoryJobQueue.acceptedJobs` holds the list.
- `RetryStrategy.maxAttempts` is public, so a test can compare
  `failedAttempts(_:)` with `Job.retryStrategy.maxAttempts`.
- Key path rules other than `required` skip a blank string, as Ecto casts `""`
  to `nil` before `validate_format` runs. A field left empty with
  `.required(\.url)` and `.url(\.url)` showed both "can't be blank" and "is not
  a valid URL"; it now shows only the first. A rule that must reject a blank
  value is `required`.
- `withTestDatabase` applies the app's pending migrations to the test database
  the first time a test process calls it, as `App migrate up` would, like the
  `ecto.migrate` Phoenix's `test` alias runs before `mix test`. After a new
  migration, `swift test` failed with `relation "incidents" does not exist`
  until `ROOST_ENV=test roost migrate` ran, which nothing said. Migrations
  that can't be applied, as when the database doesn't exist, fail each test
  with PostgreSQL's message and `ROOST_ENV=test roost db setup`.
- `FormValues(record, permitted)` fills a form from a record's permitted
  fields, like Phoenix's `to_form` on a changeset, for an edit page's first
  render. Each value is written as the form decodes it back. An edit view that
  listed its values by hand showed a field it forgot as empty, and saving the
  page cleared that field without an error.
- Live pages can keep state in the URL, like Phoenix's `handle_params`:
  `LivePage.handleParams(_:state:conn:)` receives the page's `LiveLocation`
  after each mount, when a link with `esw-patch` changes the URL without
  loading a page, on back and forward, and after a handler calls
  `LiveNavigation.patch(to:)`. A handler can also send the browser to another
  page with `LiveNavigation.redirect(to:)`. The page's `LiveContext` now
  carries the request's URL. A page that leaves the method out behaves as
  before.
- A live page whose title depends on its state, such as the record it shows,
  returns it from `title(_:)`, like a LiveView's `page_title`. The first
  response and every update use it, and the browser tab follows. `live(_:_:title:)`
  took one title for every page of the route, so a monitor's page was called
  "Monitor" instead of its name. A page that leaves the method out keeps the
  route's title.
- Roost requires ESW 1.14.0, which sends a live page's title with its updates.
  Its live client, since 1.13.0, also brings key, focus and window bindings,
  `esw-throttle`, loading classes, `esw-disable-with`, and JavaScript hooks
  (`registerHooks`, `esw-hook`).
- `App routes --format json` lists the app's routes as JSON Lines, for
  tools such as `roost routes`: a `begin` line with `"protocol":1`, one
  `route` line per route in the order the app declares them, then a
  `summary` line with their count. A route line holds the `method` and `path`, and its
  `handler`: `controller`, with the `controller` type and its `action`,
  for `GET("/", PageController.self, .home)` and `resources`; `live`, with
  the `page` type, for `live(_:_:title:)`, whose `_live/` client, stream
  and event endpoints are marked `"internal":true` with their `endpoint`;
  or `closure` for a route built from a closure, such as `health()`.
  `App routes` and `--format text` print the same table as before, byte
  for byte. The helpers record a route's handler only while this command
  builds the routes, so the server builds and matches routes as before.
  Scope plugs are not listed: neither plugs nor `NamedPipeline` values
  carry a name.

### Upgrade

Run `swift package update` in an app to get ESW 1.14.0. Then check three
changes of behaviour:

- A request that several routes match now goes to the most specific of them,
  not to the first declared: an app that declared `/posts/:slug` above
  `/posts/new` on purpose, to catch every path, now sees `/posts/new` reach its
  own route. `App routes` still lists the routes in declaration order.
- Key path rules other than `required` skip a blank string: an app that relied
  on `.email`, `.url`, `.format` or `.length(min:)` alone to reject an empty
  field needs `.required` for it.
- When `App.jobs` is a `PostgresJobQueue`, `TestApp` refuses the jobs it
  doesn't list, as the server does: a test that pushes one now fails, and the
  job belongs in `JobQueue.postgres(…)`.

## 3.4.0 — 2026-12-11

- `@Resource` writes `path(_:)`, which builds the path of each page the
  controller serves: `BookmarkController.path(.show(bookmark.id))`, with
  the context's own type of key, percent-encoded. `Path` has a case only
  for the pages the controller's actions serve, so a link to an action it
  leaves out fails to compile. Paths are built under `resourcePath`,
  `/bookmarks` by convention, which a controller routed elsewhere, such as
  under a scope, declares.
- File uploads: `conn.upload("avatar")` returns the form field's `Upload`,
  with its filename stripped of folders, its content type and its data, or
  `nil` when the user chose no file. `<.form>` sends `multipart/form-data`
  when its content holds a file input, and `<.input type="file">` renders
  without a value. `browserPlugs(maxBodySizes:)` gives routes a larger body
  limit by path prefix, and `RoostApp.maxRequestBodySize`, 4 MiB by default
  as before, sets how much the server reads before routing; `TestApp`
  applies it too. `TestApp` and `TestBrowser` post files with
  `post(_:form:files:headers:)`. See the new "Uploading files" guide.
- A multipart form, such as one with a file input, failed CSRF protection
  with a 403, and its `_method` was ignored: Nexus reads a form's fields from
  a URL-encoded body only. `roost_csrfProtection()` and the new
  `roost_methodOverride()`, which `browserPlugs()` now uses in place of
  Nexus's `methodOverride()`, read the multipart form's fields too.
- `LivePage.handleEvent(_:state:conn:)` is optional: a page the browser only
  displays leaves it out, and an event it receives fails with
  `LiveError.invalidEvent`. A page had to write one, and writing ESW's
  `handleEvent(_:state:)` instead compiled but replaced Roost's dispatch, so
  the page stopped receiving broadcasts; the protocol's documentation and the
  live pages guide now warn against it.
- An `Email` takes `attachments`, `EmailAttachment` values with a filename,
  a media type and their data. `SMTPDelivery` sends them after the body as a
  multipart message, with a filename in any script; the development logger
  names them; `TestApp`'s mailbox keeps them. A filename with a control
  character, or a content type that isn't a media type, is refused before
  anything is sent, like a header that would add headers of its own.
- `push(_:parameters:options:)` takes `JobOptions`: a priority, from
  `.lowest` to `.highest`, and a delay before the job may run, like Oban's
  `priority` and `scheduled_at`. `PostgresJobQueue` stores both, and a
  worker takes the waiting jobs of the highest priority first.
  `InMemoryJobQueue` keeps them in `pending(_:)`. A custom `RoostJobQueue`
  gets a default that ignores them.
- `health()` adds a `GET /health` route for a load balancer's or a
  platform's health check. It answers 200 when the app's database answers
  `SELECT 1` within three seconds, 503 otherwise, and 200 for an app without
  a database, as JSON that names the database's state, never cached.
- `Mailer.environmentDelivery()` is public: an app's own `mailer` can return
  it outside development, so a local relay such as Mailpit is configured in
  App.swift, versioned with the app, while production keeps the default:
  `ROOST_SMTP_URL`, the warning when no mail leaves the server, and the stop
  at launch on an unreadable URL. Overriding `mailer` lost all three.

## 3.3.1 — 2026-12-11

- A database that failed for a minute stopped the whole app. The connection
  pool's circuit breaker tripped, the job scheduler failed to take its lock,
  and the error went up to the app's service group, which shut the server
  down, routes that never touch the database included. `PostgresJobQueue`
  now logs a failed run and starts its workers again after a delay that
  doubles from one second up to thirty, until the database is back or the
  app stops.

## 3.3.0 — 2026-12-11

Sessions in an encrypted cookie, which survive restarts. roost-cli 3.6.0
generates apps that use them. Apps on 3.2.0 need no change.

- `CookieSessionStore` keeps each session in its cookie, encrypted and
  authenticated with AES-256-GCM, like Phoenix's cookie store, so sessions
  survive restarts without a store on the server. `roost server` restarted the
  app after each change and signed the developer out with `MemorySessionStore`.
  The key derives from `ROOST_SECRET_KEY_BASE`, at least 32 bytes, which
  production requires: an app without it stops at launch. In development a key
  is generated once in `.build/roost-session-key`, and tests use one for the
  process. A session that doesn't fit in a cookie, about 4 KB, fails its
  request with an error that says so.
- The guides describe the Swift migrations that roost-cli 3.5.0 and later
  write for new apps, with SQL migrations as the case of an app without a
  migration registry.

### Upgrade

Nothing to change. To keep an app's sessions across restarts, set
`let sessionStore: (any SessionStore)? = CookieSessionStore()` in App.swift,
and `ROOST_SECRET_KEY_BASE` in production. Signing out then can't reach a
cookie the browser already has: an app that trusts the user ID in the session
alone, as `fetchSessionUser` does, should check a token kept on the server, as
the apps `roost gen auth` writes do.

## 3.2.0 — 2026-12-10

A local mail relay without TLS through `ROOST_SMTP_URL`, and an error that
says how to turn TLS on when PostgreSQL refuses a plain connection. roost-cli
3.4.0 generates apps for this release. Apps on 3.1.0 need no change.

- `ROOST_SMTP_URL` accepts `smtp://localhost:1025?tls=none`, for a local relay
  without TLS such as Mailpit. An app had to override `RoostApp.mailer` for
  that, and lost the default mailer's behaviour in every other environment.
- When PostgreSQL refuses a connection because it isn't encrypted, the error
  the app logs, and the one `migrate` and `db` print, says what to change:
  add `?sslmode=require` to `DATABASE_URL`, or pass `tls: .require`. The
  server's own message, "pg_hba.conf rejects connection … no encryption",
  came alone. The deployment article says that a `DATABASE_URL` without
  `sslmode` is unencrypted, where libpq would try TLS first.

## 3.1.0 — 2026-12-10

`DATABASE_URL` and TLS for the database, jobs that reach the app's PubSub,
mailer and repository, and database tests in one line. roost-cli 3.3.0
generates apps for this release.

- `Database.postgres()` reads `DATABASE_URL`, the form hosting platforms hand
  out: `postgres://user:password@host:port/database?sslmode=require`. Each
  part the URL contains takes precedence over the `DB_*` variable, and its
  database name is used unchanged in every environment. An argument to
  `Database.postgres(...)` other than `database` still takes precedence over
  both. A URL Roost can't read stops the app at launch.
- `Database` has a `tls` setting, which the URL's `sslmode` or
  `Database.postgres(tls:)` sets. Until now a Roost app couldn't connect to a
  database that requires TLS. The modes are libpq's: `.require` encrypts
  without checking the server's certificate, `.verifyCA` and `.verifyFull`
  check it, and `.disable` is the default. The app's connections, its
  `migrate` and `db` commands, `PostgresJobQueue`, and `TestApp` all use the
  setting. Roost doesn't fall back to an unencrypted connection, so an
  `sslmode` of `prefer` or `allow` stops the app at launch.
- `JobContext` carries the app's `pubSub` and `mailer`, the ones requests get
  as `conn.pubSub` and `conn.mailer`. A job can broadcast to live pages and
  channels, which it couldn't reach when the app left `RoostApp.pubSub` unset,
  and in a `TestApp` the mail a job sends through `context.mailer` arrives in
  `app.mailbox`. `InMemoryJobQueue` has `pubSub` and `mailer` properties,
  which `main()` and `TestApp` set.
- `JobContext.repo()` returns the repository a job reads and writes through,
  as `conn.repo()` does in a request. In a `TestApp` created with a
  repository, it is that repository: a job run by the test sees the rows of
  the test's transaction, where `context.spectro` was `nil`.
- RoostTest has `withTestDatabase(App.self) { repo in ... }`: it opens a
  client from the app's database configuration, runs the test in a transaction
  it rolls back, and closes the client, which took about fifteen lines in each
  test. It reads the configuration as in the test environment, like `TestApp`,
  so `swift test` without `ROOST_ENV=test` opens the `_test` database, not the
  development one. The transaction is Spectro's sandbox: a statement the
  database refuses doesn't end it.
- `@Resource(except: [.index])` writes no convention for the actions it names.
  A resource whose list is a live page has no index view, and needed a
  placeholder view or an `index()` of its own to compile. The controller's
  `Action` has no case for an action left out, so `resources` routes the
  others without `except:`.

### Upgrade

No code needs to change. An app deployed where `DATABASE_URL` is already set,
as some hosting platforms do, now connects to that URL in place of its `DB_*`
variables: check that it names the database the app used, or unset it.

## 3.0.0 — 2026-12-10

Spectro 4.1 and ESW 1.9, migration progress that `roost migrate` draws, and
the removal of the APIs deprecated in 2.x. roost-cli 3.2.0 generates apps for
this release.

- Removed, as their deprecation warnings announced: `AuthAssign`, the stubs
  `JobQueue.postgres(spectro:)`, `JobWorker`, and `PostgresJobStore` with its
  `JobRecord`, `pipeline(_:_:)` and `scope(_:pipelines:)` with pipeline names,
  `channel(_:)` routes, and `ServerConfig.init(host:port:http2:)`. The upgrade
  notes below say what replaces each.
- `conn.loginUser(_:remember:token:)` returns the signed-in connection, where
  it returned a tuple of the connection and the token.
  `conn.redirectAfterLogin()` then sends the reader to the page
  `requireAuth()` kept them from, or to the new `RoostApp.signedInPath`, `/`
  by default. `requireAuth()` saves that page for a GET request only: it saved
  the path of any request, and nothing read it.
- `ScopedRepo`'s `get`, `update`, and `delete` throw `SpectroError.notFound`
  for a missing record or another owner's, where they threw
  `NexusHTTPError(.notFound)`: a context no longer throws an HTTP error.
  Roost answers 404 for `SpectroError.notFound` in a request and in a live
  page's event, so `repo.getOrFail` and a query's `firstOrFail` on a record
  that isn't there are a 404 too, where they were a 500.
- Roost requires Spectro 4.1, from 2.3.1. The upgrade notes below list what
  apps that use Spectro directly must check.
- Roost requires ESW 1.9.0, from 1.7.0. Its live client reloads a page whose
  live instance expired, after a deploy, a restart, or a logout in another tab,
  instead of leaving it `expired`: a page behind `requireAuth()` then lands on
  the login page. The client still leaves the page `expired` over an edit the
  server hasn't acknowledged, in a hidden tab, and within 10 seconds of the
  last such reload. A listener that calls `preventDefault()` on `esw:reload`
  keeps expired pages open.
- `App migrate up` and `down` without a migration registry print each SQL
  migration as it commits, with its duration, then a total, or say that there
  was nothing to do, and `status` prints an aligned `ID  STATUS` table, as with
  a registry. `up` no longer prints "Applying N migration(s) to <database>".
  With `SPECTRO_MIGRATION_FORMAT=json`, `up`, `down`, and `status` write
  Spectro's JSON Lines (protocol 1) instead, with or without a registry, so
  `roost migrate` can draw their progress.
- `withTestRollback` runs code that starts its own transaction, such as
  registration: that transaction is a savepoint of the test's and rolls back
  with it. It threw "Transaction already started", so such tests needed a
  database of their own.
- `App db` and `App migrate` say why PostgreSQL can't be reached, such as
  `database "app_dev" does not exist`, about a second after they start. They
  failed at once on Spectro 2.
- `TestChannelSocket.receive(event:timeout:)` throws `ChannelReceiveTimeout`
  when the event doesn't arrive within `timeout`, five seconds by default,
  instead of suspending the test for good. The error names the events that did
  arrive. A test that waits longer than five seconds for an event passes a
  longer `timeout:`.
- Documentation: `TestApp.connectSocket(_:)` says that it doesn't check its
  path, because an app has one socket.

### Upgrade

Code that used an API removed or changed in this release fails to compile
until changed:

- `AuthAssign`: read `conn.currentUser(User.self)`, `conn.authenticatedUserID`,
  `conn.authContext`, and `conn.currentScope(_:)`. Roost reads these assigns
  through typed keys only, so a value of another type stored under one of the
  former string keys, such as a `UUID` under `"_roost_current_user_id"`, no
  longer authenticates the request. `setCurrentUser`, `loginUser`, and
  `setBearerUser` store them as before.
- `conn.loginUser(user, token: token).0`: drop the `.0`. Where the token came
  from the tuple, as in `let (conn, token) = conn.loginUser(user)`, read
  `conn.authSessionToken` on the returned connection. To send readers back to
  the page they asked for, end the login and registration actions with
  `.redirectAfterLogin()` in place of `.redirect(to: "/")`.
- `pipeline("browser") { ... }` with `scope("/", pipelines: ["browser"])`:
  declare `let browser = NamedPipeline { ... }` and pass
  `scope("/", pipelines: [browser])`.
- `channel("/socket")`: delete the route. The server upgrades channel sockets
  at `ChannelRouter`'s path before routing.
- `JobQueue.postgres(spectro:)`, `JobWorker`, `PostgresJobStore`, and
  `JobRecord`: `JobQueue.postgres(MyJob.self, OtherJob.self)` returns the
  `PostgresJobQueue` that stores and runs jobs.
- `ServerConfig(host:port:http2:)`: pass `tls:` to serve HTTPS with HTTP/2, or
  drop `http2:` behind a proxy that terminates TLS.

A test or a `catch` that expects `NexusHTTPError` from a `ScopedRepo`, or from
a context built on one, still compiles but no longer matches. Expect
`SpectroError`, as in `#expect(throws: SpectroError.self)`. The response stays
a 404.

Spectro 4.1 crosses two major versions. Code that uses Spectro directly
follows its [3.0](https://github.com/roost-framework/Spectro/blob/4.1.0/docs/UPGRADING-3.0.md)
and [4.0](https://github.com/roost-framework/Spectro/blob/4.1.0/docs/UPGRADING-4.0.md)
upgrade guides. These fail to compile until changed:

- A `@Column` property's type conforms to `DatabaseValue`. Add the conformance
  to a raw-value enum (`enum Status: String, Codable, DatabaseValue`), or
  `JSONBValue` to a `Codable` struct stored in a `jsonb` column. 2.x silently
  neither wrote nor read such properties.
- `sum`, `min`, and `max` return the column's type:
  `let total: Double? = try await query.sum { $0.quantity }` on an `Int`
  column becomes `let total: Int? = ...`.
- `import PostgresKit` becomes `import PostgresNIO`; Spectro no longer brings
  postgres-kit, sql-kit, or async-kit.
- Exhaustive switches over `SpectroError`, `FieldType`, and
  `MigrationColumnType` need the new cases, and `SchemaMapper.extractData`
  needs `try`.

These change behaviour without a compiler error:

- Inside `repo.transaction { ... }`, statements through any repository of the
  same client, including `conn.spectro.repository()`, join the transaction, and
  a nested `transaction` is a savepoint. To write something that must survive
  a rollback, such as an audit record, use `Task.detached`.
- `@BelongsTo` without `foreignKey:` finds its key by the property's name plus
  `Id`: next to `@ForeignKey var userId`, write
  `@BelongsTo(foreignKey: "userId") var owner: User?`, or a preload throws.
- `$0.deletedAt == nil` matches rows where the column is NULL; it matched none.
- Inserting a Spectro `Changeset` writes the defaults written in Swift, such as
  `= "draft"`, and sets `insertedAt`, `createdAt`, and `updatedAt`. `Data`,
  `Decimal`, array, and dictionary columns are now written and read: on 2.x an
  insert left them to the database default, or failed on a `NOT NULL` column.
- A column value that a field can't decode throws
  `SpectroError.resultDecodingFailed` instead of keeping the field's default.
- Waiting for a pooled connection ends after 10 seconds with
  `SpectroError.connectionPoolExhausted`; `DatabaseConfiguration`'s
  `connectionAcquireTimeout` changes the limit. When PostgreSQL can't be
  reached, the wait ends with `SpectroError.connectionFailed` and the reason,
  after one second if the pool has no connection yet.
- A `.sql` file in a migration directory not named
  `<unix_epoch_seconds>_<name>.sql` stops `migrate` with an error naming it
  instead of being skipped. Without a registry, `migrate up` reads every file,
  not only pending ones, and `migrate down` stops with an error when an
  applied migration's file is gone, where it rolled back an older migration
  instead.
- A script that reads `App migrate` output reads the new lines, or sets
  `SPECTRO_MIGRATION_FORMAT=json` and reads the JSON Lines.

## 2.6.0 — 2026-12-10

Controllers whose REST actions follow conventions with `@Resource`, email sent
over SMTP, live pages routed in one line with `live(...)`, and PubSub
broadcasts by topic. roost-cli 3.1.0 generates apps for this release.

- Fixed: the session cookie, and the cookie that deletes a session, carry
  `Secure` over HTTPS: when the app serves TLS itself with
  `ServerConfig(tls:)`, or when a proxy sends `X-Forwarded-Proto: https`. Over
  plain HTTP the cookie is unchanged, in every environment.
- Fixed: `httpsRedirect()` no longer redirects every request to itself when the
  app serves TLS with `ServerConfig(tls:)` and no proxy: a request the app
  received over its own TLS is HTTPS.
- Fixed: a job run through `TestApp` gets the app's database client in
  `context.spectro`, as it does in the running app. With
  `TestApp(_:repository:)`, as under `withTestRollback`, it stays `nil`.
- Fixed: `tracing()` no longer records the value of a query parameter that the
  request log hides, such as `token` or `api_key`: the span's `http.url` and
  `http.target` show it as `[FILTERED]`. A password reset link's token stayed
  out of the logs but went to the tracing backend.
- `@Controller` makes a struct's methods its actions: each instance method that
  takes nothing and returns a `Connection` is an action, and reads the request
  from `conn`. The macro writes the `Action` enum and the dispatch `switch`
  that a hand-written `Controller` declares.
- `@Resource` gives a controller the seven REST actions by convention, so a
  resource's controller can be empty: `@Resource struct BookmarkController {}`
  reads and writes through `BookmarksContext`, which conforms to the new
  `ResourceContext` protocol, and renders the views roost-cli generates.
  `create` and `update` render the form again with the submitted values and
  errors as a 422 when validation fails, and otherwise redirect with a flash
  set by `ResourceController.flash`. A method replaces a convention or adds an
  action, and reads `id` and `context`. Records have `UUID`, `Int`, or `String`
  keys. roost-cli 3.1 generates contexts that conform to `ResourceContext`;
  a context generated by an earlier release needs rewriting to that shape
  before a `@Resource` controller can use it.
- The macros report a controller they can't serve at compile time: stored
  properties, an initializer, a mutating action, an action inside `#if` or
  declared twice, and a method named after a REST action that doesn't replace
  it. In a module whose code is isolated to the main actor by default, the
  actions run on the main actor, and a `nonisolated` app routes to them.
- A view that conforms to `TitledView` names its page: `conn.render(view)`
  without a `title:` uses it. `render`'s `title` is now optional; passing a
  string works as before.
- The bookmarks example's `BookmarkController` is a `@Resource`, which writes
  only the reading queue and the "mark as read" action. `BookmarksContext`
  conforms to `ResourceContext`, so its methods are now `list()`, `get(_:)`,
  `create(_:)`, `update(_:with:)`, and `delete(_:)`.
- `resources(...)` documents that a `@Resource` controller's conventional
  `create` and `update` redirect to the record's page and `delete` to the
  list, so some route must serve them; a test checks it with
  `unroutedLinks(in:)` on the write's response. `resources` doesn't stop the
  app over it, because it can't see a route declared elsewhere, such as a live
  page at the list's path.
- `TestApp.unroutedLinks(in:)` returns the local links, form targets, and
  redirect in a response that no route serves for their method, as
  `"METHOD /path"`, so a test checks a page's links in one line:
  `#expect(try await app.unroutedLinks(in: page) == [])`. A GET no route
  matches counts as routed only when the app answers it with a 2xx status, so
  a file `roost_staticFiles()` serves counts and a plug's redirect doesn't.
- `FormValues` names a field by key path, as `Permitted` does:
  `<.input field={form[\Bookmark.title]} ... />` has the name, value, and
  errors of `form["title"]`, and a renamed property fails to compile. The
  bookmarks example's form uses it.
- The live pages guide says what several servers need: a load balancer that
  sends a page's live requests to the server that rendered it, keyed on a
  cookie the load balancer sets, and a reload offered when a deploy expires
  open pages.
- Documentation: the Dockerfile `roost gen dockerfile` writes resolves the
  Roost release the app requires, not 2.0.1; the acceptance runner lives in
  roost-cli; the getting-started guide adds a route without removing the
  generator markers; and the README's test matches the one roost-cli
  generates.
- Documentation: the tutorial, the CLI guide, the authentication guide, and
  the README describe what roost-cli 3.1 generates: `@Resource` controllers,
  `ResourceContext` contexts, and password reset by email. The email guide's
  example carries its reset token in the query string, which the request log
  hides, instead of the path, which it writes as it is.
- `@Resource` pluralizes a name that ends in `us` with `es`, so
  `BusController` reads `BusesContext` instead of `BiContext`, and leaves a
  plural it knows as it is, such as `People`.

- `SMTPDelivery` sends mail. It speaks SMTP over swift-nio, with implicit TLS
  (`.implicitTLS`), STARTTLS (`.startTLS`, the default, which refuses to send
  if the server doesn't offer it), or neither (`.none`, for a local relay such
  as Mailpit), and authenticates with AUTH PLAIN or LOGIN. It opens one
  connection per email. `SMTPDelivery(url:)` reads
  `smtps://user:password@host:465` or `smtp://user:password@host:587`. It's no
  longer deprecated.
- `RoostApp.mailer` chooses where mail goes. Its default is an `SMTPDelivery`
  from `ROOST_SMTP_URL` when it's set, and otherwise a `LoggerDelivery`, which
  warns on the first email in production. A `ROOST_SMTP_URL` that isn't an SMTP
  URL stops the app at startup. Requests send through `conn.mailer`
  (`MailerKey`), and `main()` sets `Mailer.delivery` to the same mailer.
  Reading and setting `Mailer.delivery` is now safe from any task.
- `TestApp.mailbox` collects the mail a test app's requests send. Each test app
  has its own, so tests don't send mail or see each other's.
- `SMTPDelivery` throws `MailError.invalidHeader` before connecting when the
  recipient, the sender, or the subject contains CR or LF. A subject outside
  ASCII is encoded.
- `LoggerDelivery` logs the body, so a developer can follow a link in a mail.
  The default mailer in production without `ROOST_SMTP_URL` leaves the body
  out, because a body can hold a credential such as a password reset link.
- `SMTPDelivery` also throws `MailError.invalidHeader` when an address is
  empty, isn't ASCII, or contains `<`, `>`, whitespace or a control character,
  which could add a parameter to `MAIL FROM` or `RCPT TO`. A display name
  outside ASCII in `from` or `to` is encoded.
- `MailError.invalidURL` says what an SMTP URL needs and never holds the URL,
  so a `ROOST_SMTP_URL` that can't be read doesn't print its password.
- `Roost.url(_:)` builds an absolute link from `ROOST_URL`, never from the
  request's `Host` header. Outside production, an unset `ROOST_URL` falls back
  to `http://ROOST_HOST:ROOST_PORT`; in production, it throws.
- `live("/bookmarks", BookmarksLive(), title: ...)` serves a live page in one
  line, like Phoenix's `live`: the page, and its client, stream and events
  under `/bookmarks/_live/`. The page builds those URLs from the request's
  path, so a `scope` prefix and the scope's plugs apply to all four routes.
  The page's `LiveContext` holds the query and path parameters. The app runs
  and stops the page's host without a `services` entry, `TestApp.shutdown()`
  stops it, and `conn.invalidateLivePages()` closes a session's pages before
  login and logout. `LiveRoute` stays, for a page rendered from a controller.
- `pubSub.broadcast(info, to: topic)` sends a `Codable` message to the live
  pages that listen to `topic`, on every server that shares the PubSub, so a
  context broadcasts without naming the page. Only pages whose `Info` is the
  message's type receive it, and the page whose handler broadcasts is skipped.
- `conn.pubSub` works in every app: the pipeline uses an in-memory PubSub when
  `RoostApp.pubSub` is `nil`, and `TestApp.pubSub` returns it, so
  `conn[PubSubKey.self]` is no longer `nil` in such an app.
- Documentation for developers who know Phoenix: "Coming from Phoenix" maps
  each Phoenix concept and `mix` task to Roost with its status, "The request
  lifecycle" lists the pipeline's steps, and the Todo tutorial moves into the
  DocC catalog. The README, the CLI guide, and the tutorial now start the
  development database in roost-cli's container and explain how `swift test`
  reaches it. "Configuration and deployment" walks through a Docker deploy:
  migrations as a release step, a health check, shutdown on SIGTERM, TLS, and
  several servers, with what the generated Dockerfile lacks. A RoostTest
  article covers `app.jobs`, `app.mailbox`, `app.store`, `connectSocket`,
  `app.presence`, `collectSSE`, and `TestSession.signedIn`.

### Upgrade

`SMTPDelivery` now sends mail: an app that still configures it starts sending
real email. Set `ROOST_SMTP_URL` to send through your provider's relay, and
`ROOST_URL` to the app's public address for links in emails.

An app whose `RoostApp` type already has a property named `mailer` must check
that it still compiles: of type `any MailDelivery`, it now chooses the app's
mailer.

Optionally, replace a static `LiveRoute` with `live(...)`: delete the `static
let`, its `services` entry and its `routes`, and the controller action that
rendered it, then add `live("/path", Page(), title: ...)` to `routes`. Replace
`Route.invalidate(conn)` with `conn.invalidateLivePages()`, and
`Route.broadcast(info, to:)` with `await conn.pubSub.broadcast(info, to:)`,
which needs a `Codable` `Info`. The transport moves under the page's path, so
update a script that imports the client from the old path, and a load
balancer's affinity rule.

## 2.5.0 — 2026-10-22

Channels in Phoenix's protocol, jobs kept in PostgreSQL, live pages the server
updates, PubSub between servers through Valkey, and HTTPS. Roost now requires
macOS 15 on macOS.

- `ServerConfig(tls:)` serves HTTPS from a PEM certificate chain and key, and
  negotiates HTTP/2 with clients that support it, falling back to HTTP/1.1.
  `tls`, `http2`, `TLSConfig`, and `validate()` are no longer deprecated.
- A missing certificate or key file, or HTTP/2 without TLS, stops the app at
  startup with `ServerConfigError`, before it opens the database.
  `ServerConfig(host:port:http2:)` stays deprecated: HTTP/2 needs TLS.
- Live pages update from the server, like a LiveView's `handle_info`. A `LivePage`
  names its `topics`, and `handleInfo(_:state:conn:)` turns a typed `Info` message
  into new state, with the request of the page's open stream.
  `LiveRoute.broadcast(_:to:)` sends a message to the open pages of a topic in this
  process, skipping the page whose handler broadcasts. Existing pages compile
  unchanged.
- The bookmarks example broadcasts after every write, so a reader's other tabs
  update without reloading.
- `ValkeyPubSub` delivers PubSub messages between servers through a Valkey or
  Redis server, with the `Valkey` trait. Return it from `RoostApp.pubSub`, which
  now runs an adapter that conforms to `Service` with the server. Payloads
  travel as JSON. Without the trait, `ValkeyPubSub` and `PubSub.valkey(url:)` are
  no longer deprecated stubs that stop the process: the app stops at startup
  with an error instead.
- `LiveRoute(_:pubSub:)` sends broadcasts through a PubSub, so they update the
  pages open on every server. The page's `Info` must be `Codable`.
- `JobQueue.postgres(_:)` returns a `PostgresJobQueue`, which keeps jobs in the
  app's PostgreSQL database through swift-jobs. Return it from `RoostApp.jobs`
  with the app's job types, and the app runs its workers: jobs survive restarts,
  run on every server, retry with backoff under their `retryStrategy`, and log
  their failures. `RoostApp.scheduledJobs` with cron expressions run from one
  server at a time. The queue creates its tables in a `swift_jobs` schema at
  startup. `JobQueue.postgres(spectro:)` stays a deprecated stub.
- Jobs of a `JobQueue.inMemory()` queue receive the app's database client in
  `JobContext.spectro`, which was `nil` outside tests.
- Roost requires macOS 15 or later on macOS, as swift-jobs does. Linux is
  unaffected.
- Channels accept WebSockets at `ChannelRouter.path`, `/socket` by default, in
  Phoenix's V2 protocol, so Phoenix's JavaScript client connects unchanged. An
  upgrade runs the app's plugs, then `authenticateSocket(_:)`; a refused socket,
  or one from a page on another site, gets a 400 response. Every client message
  gets a reply, and a closed socket leaves its topics. A server with channels
  serves HTTPS over HTTP/1.1 only.
- Channel broadcasts and pushes throw `EncodingError` for a payload JSON can't
  hold. PubSub and channel payloads can hold `nil` optionals, which arrive as
  missing keys.
- `channel(_:)` stays deprecated: the server upgrades channel sockets before
  routing, so apps remove it from their routes.
- Presence events follow Phoenix's format, so phoenix.js's `Presence` reads
  them. `Presence.track` pushes `presence_state` with everyone present to the
  tracked socket, and each meta gets a `phx_ref`. A `presence_diff`'s `joins`
  and `leaves` map each key to `{"metas": [...]}`, instead of to a name. A
  socket's presence ends when it leaves the topic or closes, with a
  `presence_diff`, so channels no longer need `Presence.untrack` in `leave`.
- With `RoostApp.pubSub`, channel broadcasts go through it, including
  `ChannelRegistry.broadcast`, so a `ValkeyPubSub` delivers them to the sockets
  of every server. Presence stays with each server's own sockets.
- A channel's `intercept` runs once for each socket that receives an event,
  with that socket, as Phoenix's `handle_out`, and for server broadcasts too.
  `ChannelError.halt` skips that socket instead of failing the broadcast.

### Upgrade

On macOS, raise the app's platform to `.macOS(.v15)` in `Package.swift`.
SwiftPM rejects a package that supports an older macOS than one of its
dependencies.

A test that reads a `presence_diff`'s `joins` or `leaves` as `[String: String]`
reads each key's `["metas": [...]]` instead. A channel's `intercept` receives
the socket an event goes to, instead of the sender's.

## 2.4.0 — 2026-10-21

The app commands that roost-cli 3.0's `roost db` and `roost routes` run, and SQL
rollbacks of more than one migration. Apps no longer build Spectro's CLI.

- `App db create|drop|seed|setup|reset` manages the database with the server's
  configuration, like `mix ecto.create` and friends. `setup` creates the
  database, runs pending migrations, and runs `Seeds/<env>.sql` when it exists;
  `reset` drops the database first. `drop` and `reset` refuse `ROOST_ENV=prod`.
  The `roost db` command in roost-cli runs them.
- `App routes` lists each route's method and path in matching order, like
  `mix phx.routes`. The `roost routes` command in roost-cli runs it.
- `App migrate down` takes `--step N` and `--all` for SQL migrations too, as it
  already did for a migration registry. A usage error prints the usage and
  exits with status 64, and a database error prints PostgreSQL's message and
  exits with status 1, instead of crashing with "Error raised at top level".
- Roost no longer enables Spectro's `CLI` trait, so apps don't build the
  `spectro` executable or fetch Noora. roost-cli no longer runs it: `roost db`
  and `roost migrate` use the app's own configuration. The `RichTerminal` trait
  has no effect and stays declared, so apps that enable it still resolve.

## 2.3.0 — 2026-10-19

Live pages and reusable form fields join typed data operations, migration registries,
and key-value stores in this release. This includes all changes since 2.1.3.

- `Input` and `Textarea` render escaped values, constraints, labels, hints, and field
  errors from `FormFieldRepresentable`; `FormValues["name"]` supplies ordinary form
  fields. Sensitive values stay empty and controls have accessible error references.
- `LivePage` supplies the current request to mount and event handlers. `LiveRoute`
  serves initial HTML, SSE updates, local JavaScript, and CSRF-protected events,
  binding each instance to its session and authentication identity.
- `RoostApp.services` registers services that shut down before HTTP connections drain.
  Register live routes here and invalidate their instances before login/logout changes
  identity. Live state is process-local and expires; it is not shared by Valkey.
- The bookmarks example updates rows and counts without navigation, with native
  forms as a fallback. Browser regression tests cover offline recovery, lost replies,
  focus, ownership, CSRF, logout, and graceful shutdown.
- ESW's minimum version is now 1.7.0. Swift 6.3+, macOS 14+ or Linux remain supported;
  the optional Valkey backend requires macOS 15+.
- CSS changes refresh stylesheets during development without reloading the page.

### Key-value stores

Apps have a key-value store, `conn.store`, kept in memory during development
and on Valkey in production. One environment variable chooses between them.

- `conn.store` reads and writes typed values through `StoreKey`s, each with
  its own expiry: `get`, `set`, `remove`, `fetch` for caching, and an atomic
  `increment` for counters.
- `RoostApp.store` defaults to `.environment`. `ROOST_STORE_URL=valkey://…`
  selects a Valkey or Redis server; without it the store is in memory, and in
  production it logs a warning the first time it's used. `.memory`,
  `.valkey(url:)`, `.persist(_:)` for a Hummingbird `PersistDriver`, and
  `.custom(_:)` choose in code. Keys are prefixed with the app and
  environment, such as `ReadingRoom:prod:`; `.namespaced(_:)` changes that.
- The `Valkey` trait adds valkey-swift, the only new package an app
  downloads; without the trait, nothing is fetched. Roost connects when the
  server starts and closes the connections after it stops accepting requests.
  While Valkey is unreachable or stops answering, requests that use the store
  fail within a few seconds, then at once, and recover when it's back. Redis
  works from 6.2.
  Error messages hide the URL's credentials, also in a URL that can't be
  parsed.
- `conn.store` throws for a connection that has no store, such as one a
  plug's unit test builds, instead of stopping the process.
- `KeyValueSessionStore()` keeps sessions in the store, whether it's the
  app's `sessionStore` or installed with `session(store:cookieName:ttl:)`.
  Its values must be strings, numbers, booleans, or arrays and dictionaries of
  those. Each session is stored under a hash of its ID, the cookie's value, so
  listing the store's keys doesn't reveal sessions to sign in with.
- `MemoryKeyValueStore` encodes, expires, and increments values the way Valkey
  does. `TestApp` gives each test app a fresh one, readable as `app.store`,
  or takes one with `store:`.
- `rateLimit(max:windowSeconds:)` counts requests in `conn.store`, so with
  Valkey a limit applies to the whole app instead of each instance. Its
  window slides, instead of starting at each client's first request, so a
  client can't send twice the limit around the end of a window. If the store
  fails, requests are allowed and the error is logged at most once a minute;
  a store without atomic counters falls back to each process's memory, and
  isn't asked again. Counters are named by a hash of the client, so an API key
  read with `by: .header(_:)` isn't stored in the clear.
- The JSON body of a 429 escapes the message, so a message with quotes is
  valid JSON.
- `rateLimit(by: .ip)` uses the socket address when a request has neither
  `X-Forwarded-For` nor `X-Real-IP`. Before, such requests weren't limited.

### Upgrade: key-value stores

Nothing changes until an app uses `conn.store` or `KeyValueSessionStore`;
without `ROOST_STORE_URL`, rate limits count in each process's memory, as
before, and don't log the production memory warning. To
keep sessions across restarts and servers, enable the `Valkey` trait, set
`ROOST_STORE_URL`, and replace `MemorySessionStore()` with
`KeyValueSessionStore()`. On macOS, the Valkey client needs macOS 15 or later.

Rate limits change in two ways:

- Limits created at the same place in the code with the same `max` and
  window share counters, such as two limits made by one helper function for
  different routes. Before, each plug counted on its own. Pass `name:` to keep
  them apart.
- An app that receives requests directly, without a proxy, is now limited
  by each client's socket address.

### Typed data, migrations, and request errors

Your own errors can choose their response, and code outside a controller can
read request bodies the way `conn.permit` does. Invalid input is a 422 wherever
it's thrown, a unique violation is recognized inside a transaction too, and
tests can sign a browser in without Roost's session keys.

- An error that conforms to `HTTPErrorConvertible` gives the `NexusHTTPError`
  to respond with, and Roost responds as if the handler had thrown that: with
  its status, and its message in development. A domain error such as "sold out"
  becomes a 409 instead of a 500, without a `catch` in every handler.

  ```swift
  enum OrderError: HTTPErrorConvertible {
      case soldOut

      var httpError: NexusHTTPError {
          NexusHTTPError(.conflict, message: "This item is sold out")
      }
  }
  ```

- `conn.isJSONRequest` is public. It's `true` for a content type of
  `application/json` or a `+json` type such as `application/vnd.api+json`, the
  check `conn.permit` makes to choose between the body and the form fields.
- `ValidationErrors(decodingError)` is public. It turns a `DecodingError` into
  the field error `conn.permit` reports, such as `title: can't be blank`, and
  throws a 400 when the error isn't about a field, such as a body that isn't
  JSON.
- An uncaught `ValidationErrors` responds 422, not 500. A request that sends or
  asks for JSON gets the field errors as its body, the same body
  `conn.json(status: .unprocessableContent, value: errors)` writes. Any other
  request gets the error page, with 422, which lists the errors in development.
  A handler only needs a `catch` to re-render its form.
- `isUniqueConstraintViolation` recognizes PostgresNIO's `PostgresError`, which
  Spectro's queries throw inside a transaction, also when it's wrapped in
  Spectro's `queryExecutionFailed` and `transactionFailed`. It used to recognize
  only `PSQLError`, so a registration racing another one with the same email
  was a 500 instead of "Email is already taken".
- RoostTest signs requests in with a session token:
  - `browser.signIn(token:)`, or `browser.signIn(user, token:)`, stores the
    token in the browser's session with its next request, as
    `conn.loginUser(user, token:)` does, and keeps it for every later one;
  - `TestSession.signedIn(token:)` is the session for a single request:
    `app.get("/bookmarks", session: TestSession.signedIn(token: token))`.

  Tests no longer need Roost's private `_roost_auth_token` key.

Contexts write typed changes and stay inside their owner's records. A model
field is declared in its schema and in one permitted list, instead of in an
input type, its normalization, an insert, and an update dictionary.

- `Changes<Model>` holds the values to write to a model, each named by a key
  path, so the compiler checks the property and the value's type.
  `repo.update(_:id:_:)` writes them. Writes through `Changes` set an
  `updatedAt` timestamp unless the changes set it; empty changes write nothing.
- `Permitted<Model>(\.title, \.url)` lists the fields a request may set.
  `conn.permit(_:)` decodes them from forms and JSON into `Changes` and reports
  every invalid field, not just the first. `FormValues.decode(_:)` does the
  same outside a request. A JSON body may use the snake_case names `@Schema`
  encodes, such as `read_at`, and an optional field it leaves out stays
  unchanged, so a partial update doesn't clear it.
- `ValidatorRule` has key path rules for `Changes`, such as `.required(\.title)`
  and `.length(\.note, max: 2000)`. They name each field after the schema
  property instead of a repeated string.
- `repo.scoped(\Bookmark.userId, to: owner)` returns a `ScopedRepo`, which
  limits `query()`, `get`, `insert`, `update`, and `delete` to one owner's
  records. Updates and deletes are single statements that match the primary key
  and the owner, so a context doesn't read a record before changing it, and
  they work inside `withTestRollback`. Another owner's record is a 404.
- `AuthScope` has a `ScopeID` associated type, so `scopeId` can be a `UUID`.
  Swift infers it from `scopeId`; existing `String` scopes are unchanged.
- `conn.requireScope(_:)` returns the current scope or throws a 401.
  `conn.authContext` reports whether the user signed in with a session or a
  bearer token.
- Roost stores authentication and the scope under typed assign keys. The
  `AuthAssign` string keys still reach the same values, and as in 2.1, any
  value under `AuthAssign.currentUserID` authenticates the request.
- The example app uses all of the above. `BookmarksContext` holds a
  `ScopedRepo`, `ReaderScope` carries the reader's `UUID`, and
  `Bookmark.editable` lists the editable fields once.
- `RoostApp.migrations` takes a `MigrationRegistry` of Swift migrations and
  bundled SQL history, from Spectro's `SpectroMigrations`, which `import Roost`
  now includes. `App migrate` and `roost migrate` then run it through Spectro's
  migration command, and `App migrate plan` prints the SQL without a database.
  `down` still rolls back one migration unless given `--step`, and
  `down --all` rolls back every one. Apps without a registry keep running
  `Sources/Migrations/`.
- The example app bundles its generated SQL and adds three Swift migrations:
  a `read_at` column the database keeps in step with `read`, an index that
  matches the reading queue's query, and a check that links are http or https.
  The details page shows when a link was finished.
- `DriftDetector`'s documentation and output no longer name `roost
  db:schema:dump` or `roost db:drift`, which the CLI doesn't have.

### Upgrade: typed data and migrations

Most apps compile unchanged, with deprecation warnings for:

- `AuthAssign`. Read the state with `currentUser(_:)`, `authenticatedUserID`,
  `authContext`, and `currentScope(_:)`. Roost 3.0 removes the string keys.
- Features that aren't implemented: `ValkeyPubSub` and `PubSub.valkey(url:)`,
  `JobQueue.postgres(spectro:)`, `PostgresJobStore`, `JobWorker`,
  `SMTPDelivery`, `channel(_:)`, and `ServerConfig`'s `tls`, `http2`,
  `TLSConfig`, and `validate()`. Each warning says what the feature does
  instead: stop the process, do nothing, or go unused. Roost 3.0 removes them
  from the stable API until they are implemented.

`AuthScope` has an associated type, which changes code that works with any
scope rather than a concrete one:

- Reading `scopeId` from an `any AuthScope` value gets
  `(any Hashable & Sendable)?` instead of `String?`. Read it from the concrete
  scope type instead.
- Generic code gets `S.ScopeID?`, so `func id<S: AuthScope>(_ scope: S) -> String? { scope.scopeId }`
  no longer compiles. Add `where S.ScopeID == String`, or return `S.ScopeID?`.
- `AuthScope` used as a type is an existential, which Swift 6's `ExistentialAny`
  setting reports. Write `any AuthScope`.

Roost now requires Spectro 2.3.1 or later. Spectro 2.3.0 joined `where`
clauses without parentheses, so an `||` condition on `ScopedRepo.query()`
could return another owner's records. `swift package update` picks it up.

`import Roost` now includes SpectroMigrations, whose public names include
`Migration`, `SQL`, `CreateTable`, `AlterTable`, `DropTable`, `CreateIndex`,
`Reversible`, and `Irreversible`. A type the app declares in its own module
takes precedence and needs no change. A file that imports Roost and another
module, such as a package of the app's or a dependency, that declares one of
these names reports "ambiguous use"; qualify the name with its module, such as
`AppCore.Migration`.

## 2.1.3

`roost spectro` can show Spectro's colors, spinners, and styled tables again.

- Roost has a `RichTerminal` trait that turns on Spectro's. Apps opt in on their
  swift-roost dependency:

  ```swift
  .package(url: "https://github.com/roost-framework/swift-roost", from: "2.1.3",
           traits: [.defaults, "RichTerminal"])
  ```

  Apps created by roost-cli 2.1.1 or later include it. Without it, an app
  downloads no Noora and `roost spectro` prints plain text, as in 2.1.2.
- The trait is off by default because SwiftPM 6.4 can't resolve a dependency
  trait that a non-root package turns on through its own default traits: every
  app depending on Roost would fail with "exhausted attempts to resolve the
  dependencies graph".
- An app that added Spectro as a direct dependency to get the richer output can
  drop that dependency and use the trait.

### Upgrade

Update swift-roost before adding the trait to an existing app. SwiftPM checks
traits against the version an app already resolved, and releases before 2.1.3
declare none, so adding the trait first fails with "enables traits
[RichTerminal, default] on package 'swift-roost' that declares no traits":

```sh
swift package update swift-roost   # with the old dependency line
# then add traits: [.defaults, "RichTerminal"] and run:
swift package resolve
```

## 2.1.2

Roost apps no longer download Noora: an app built on Roost resolves 39 packages
and 448 MB of sources, down from 42 and 536 MB with 2.1.1.

- Roost depends on Spectro 2.3.0 or later with only its `CLI` trait. `roost
  spectro` still builds and runs the app's own `spectro` command, now without
  Noora: it prints plain text instead of colors, spinners, and styled tables.
  An app that depends on Spectro directly keeps its default traits and the
  richer output.

## 2.1.1

Roost apps download about 75 MB less.

- Roost depends on Nexus 2.1.0 or later with its default `Vapor` trait turned
  off. SwiftPM no longer fetches Vapor, routing-kit, multipart-kit,
  console-kit, or websocket-kit for an app built on Roost. An app that depends
  on Nexus directly keeps the trait, so `NexusVapor` keeps working there.
- Spectro keeps its default traits, because `roost spectro` builds and runs the
  app's own `spectro` command.

## 2.1.0

Roost adds Phoenix-style controllers. Routes name a controller action the
compiler checks, actions decode only the parameters they permit, and every
request is logged and traced by action.

### Upgrade

- Closure routes keep working; adopting controllers is optional. See the
  Controllers guide (`Sources/Roost/Roost.docc/Controllers.md`).
- The `roost` CLI moved to [roost-cli](https://github.com/roost-framework/roost-cli)
  and swift-roost no longer has a `roost` executable product. Install it with
  `mint install roost-framework/roost-cli@2.1.0`.
- `pipeline(_:_:)` and `scope(_:pipelines:)` with string names are deprecated.
  An undeclared name now stops the app at startup. Previously it was ignored, so
  its routes were served without the pipeline's plugs, which could include CSRF
  protection or authentication. Declare `NamedPipeline` values and pass them to
  `scope(_:pipelines:)` instead.
- The default `plugs` use `roost_requestLogger()` instead of Nexus's
  `requestLogger()`. It logs through swift-log with the `roost.request` label
  instead of printing. Apps that override `plugs` keep the loggers they list.
- `tracing()` names spans after the matched route (`GET /recipes/:id`) instead of
  the raw path, and reuses the ID from `requestId()` when that plug runs first.
  Update dashboards or alerts that match the old span names.
- Roost requires swift-distributed-tracing 1.3.0 or later.

### Controllers

- `Controller` groups actions. Its `Action` enum names them, and an exhaustive
  `switch` in `action(_:)` maps each one to its function, so a missing function
  or a route to an undeclared action is a compile error.
- `GET`, `POST`, `PUT`, `PATCH`, and `DELETE` take a controller and an action.
- `resources(_:_:only:except:)` routes the REST actions a controller declares:
  `index`, `new`, `create`, `show`, `edit`, `update` (PATCH and PUT), and
  `delete`.
- Controller `plugs` run after routing and before the action, each optionally
  limited with `only:` or `except:`.
- `conn.matchedRoute` reports the route pattern, controller, and action, and is
  kept on error responses.

### Parameters

- `conn.permit(T.self)` decodes a request into a `Decodable` type: the JSON body,
  or query, form, and path parameters with path parameters taking precedence.
  Undeclared fields are dropped. A missing or invalid field throws
  `ValidationErrors` naming it; a malformed JSON body is a 400 response.
- `FormValues.decode(as:)` decodes a whole form into a type with the same rules.

### Logging, tracing, and metrics

- `roost_requestLogger(filterParameters:logger:)` writes one line per request when
  the response is ready, with the action, route, status, duration, request ID,
  and parameters as metadata. Parameters such as passwords, tokens, and keys are
  logged as `[FILTERED]`, including inside JSON bodies. Failed requests are
  logged with their action too.
- `tracing(tracer:)` continues an incoming trace when the tracer understands its
  headers, records `http.route`, `roost.controller`, and `roost.action`, wraps
  each action in a child span named `Controller.action`, and marks server
  errors. Spans started inside an action nest under it.
- The development metrics endpoint groups durations by route pattern.

### Routing

- `scope(_:pipelines:)` accepts `NamedPipeline` values, and a pipeline builder
  accepts a list of plugs such as `browserPlugs()`.

## 2.0.1

Roost, ESW, Spectro, Nexus, and the Roost Playground moved to the
[roost-framework](https://github.com/roost-framework) organization.

### Upgrade

- Point package URLs at `https://github.com/roost-framework/`. The former
  `Maartz/swift-roost` and `Spectro-ORM/*` URLs redirect, but SwiftPM warns when
  one dependency graph reaches a package through both. Apps generated by Roost
  2.0.0 also declare ESW at its former URL; update it together with Roost's.
- The website moved to https://roost-framework.github.io/swift-roost/.

### Changes

- Roost resolves ESW, Spectro, and Nexus from `roost-framework`, and `roost new`
  generates apps that do the same.

## 2.0.0

Roost is the new name for Peregrine. This release connects the generated-app
workflow from authentication and database migrations through HTML, JSON, and tests.

### Upgrade

- Replace the `Peregrine` and `PeregrineTest` products and imports with `Roost`
  and `RoostTest`. Use the `roost` executable and `ROOST_*` environment variables.
- Update application types and functions to their `Roost` / `roost_` names.
  See [Moving to Roost](guides/renaming-to-roost.md) for the complete name mapping.
- Existing browser sessions expire across the rename because the default cookie
  and internal session keys changed. Application records and migration history
  are preserved.
- Use Swift 6.3 or later, macOS 14+ or Linux. The package accepts
  Spectro 2.x starting at 2.0.0, alongside Nexus 2.0.0 and ESW 1.5.0. Linux builds also require zlib development headers.
- Roost's generators retain Spectro's SQL migration workflow. Spectro 2.1
  adds optional Swift migration declarations, which use a separate migration executable;
  they are not generated by `roost gen migration` in this release.

### Application workflow

- New apps resolve published Roost 2.0.0 by default; `roost --version` reports
  the CLI version. Local framework and companion overrides remain optional.
- Resource generators connect models, contexts, input validation, migrations,
  typed ESW views, HTML and JSON routes, and tests. They register routes, refuse
  overwrites, and order dependent migrations even when generated in one second.
- Generated authentication and scoped resources enforce ownership through the
  application context. Browser workflows include CSRF protection, form decoding,
  method overrides, retained invalid input, and one-time flash messages.
- Sessions make changes visible within the request and persist before the
  response is sent. Error handling preserves earlier middleware state.
- Internal tracing header names coexist with current HTTPTypes releases.
- Migration commands use the application's configuration and Spectro's migration
  manager, including the compiled executable's `migrate up`, `down`, and `status`.
- The development server retains the previous running app when a rebuild fails.
- `RoostTest` includes cookie-preserving browser helpers and transaction-scoped
  database tests. A generated-app acceptance script exercises real PostgreSQL
  and HTTP workflows, including isolated users and migration rollback/reapply.

### Try it

- Follow the [quickstart](README.md#quickstart), or run the complete
  [reading-list example](examples/Roost).
- Browse the [website and guided playground](https://roost-framework.github.io/swift-roost/).
- Build the native [DocC guides and API reference](Documentation/README.md).

Channels, SMTP delivery, and persistent PubSub/job adapters remain unfinished.
TLS and HTTP/2 configuration is not yet connected to application bootstrap.
See the [implementation status](Sources/Roost/Roost.docc/ProjectStatus.md).
