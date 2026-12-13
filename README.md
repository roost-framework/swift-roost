<div align="center">
  <img src="assets/brand/roost-mark.png" alt="Roost falcon mark" width="156" height="156">
  <h1>roost<img src="assets/brand/orange-dot.svg" alt="." width="9" height="9"></h1>
  <p><strong>A good home for your Swift app.</strong></p>
  <p>A web framework inspired by Phoenix.<br>Built with Nexus, Spectro, and ESW.</p>
  <p>
    <a href="https://roost-framework.github.io/swift-roost/">Website</a> ·
    <a href="https://roost-framework.github.io/swift-roost/playground.html">Playground</a> ·
    <a href="Documentation/README.md">Documentation</a> ·
    <a href="#quickstart">Quickstart</a> ·
    <a href="examples/Roost">Try the reading-list example</a> ·
    <a href="Sources/Roost/Roost.docc/BuildATodoApp.md">Build a Todo app</a> ·
    <a href="#the-stack">The stack</a> ·
    <a href="Sources/Roost/Roost.docc/ProjectStatus.md">Project status</a>
  </p>
</div>

---

Roost brings the parts of a Swift web application together: routes, data,
templates, forms, authentication, and tests. Keep business operations in contexts,
render HTML and JSON from the same validated input, and let generators connect
the files around them.

**Less wiring. More building.**

Start with an application, its routes, and a controller:

```swift
import Roost

@main
struct Hello: RoostApp {
    @RouteBuilder var routes: [Route] {
        GET("/", PageController.self, .home)
        GET("/hello/:name", PageController.self, .hello)
    }
}

struct PageController: Controller {
    enum Action: String, ControllerAction { case home, hello }

    static func action(_ action: Action) -> Plug {
        switch action {
        case .home: home
        case .hello: hello
        }
    }

    static func home(_ conn: Connection) async throws -> Connection {
        conn.text("Hello, Roost.")
    }

    static func hello(_ conn: Connection) async throws -> Connection {
        try conn.json(value: ["hello": conn.params["name"] ?? "world"])
    }
}
```

**Roost 3.6.0** loads every live page's client from one path, `/_live/assets/esw-live.js`,
so one script registers the JavaScript hooks of every page, on top of 3.5's live page state kept in
its URL and title set from its state, routing to the most specific route, edit forms filled from their
record with `FormValues`, pending migrations applied before the first database test, and each route's
handler listed for `roost routes`, 3.4's file uploads, resource paths with `path(_:)`, email attachments, jobs with a priority
and a delay, and health checks at `/health`, 3.3's sessions in an encrypted cookie that survives restarts and an app that keeps running when its database goes away,
3.2's local mail relay without TLS and its advice when PostgreSQL
refuses a plain connection, 3.1's `DATABASE_URL`, TLS for PostgreSQL, jobs with the app's PubSub, mailer
and repository, and `withTestDatabase` for database tests, 3.0's move to Spectro 4.1 and ESW 1.9 and its
migration progress that `roost migrate` draws,
2.6's `@Resource` controllers, whose REST actions follow conventions, email
sent over SMTP, and live pages routed in one line,
2.5's channels that Phoenix's JavaScript client connects to, jobs kept in
PostgreSQL, PubSub between servers through Valkey, and HTTPS, 2.4's `roost db`
and `roost routes` commands, and 2.3's live pages, reusable form fields, typed
writes, migration registries, and
key-value stores. Routes name controller actions the compiler
checks; `resources` builds REST routes and controller plugs run before chosen
actions. `conn.permit` decodes only declared fields. Requests are logged and traced
by action with secrets filtered. It uses
published Nexus 2.x (from 2.1.0), Spectro 4.x (from 4.1.0), and ESW 1.x (from 1.14.0). Moving from
Peregrine? Follow the [upgrade guide](guides/renaming-to-roost.md).
[See what is implemented and what remains.](Sources/Roost/Roost.docc/ProjectStatus.md)

<details>
<summary>Contents</summary>

- [What you get](#what-you-get)
- [Try it in the browser](#try-it-in-the-browser)
- [Documentation](#documentation)
- [Quickstart](#quickstart)
- [The stack](#the-stack)
- [Application structure](#application-structure)
- [Configuration](#configuration)
- [CLI reference](#cli-reference)
- [Testing](#testing)
- [Deployment](#deployment)
- [Troubleshooting](#troubleshooting)
- [Current boundaries](#current-boundaries)
- [Contributing](#contributing)

</details>

## What you get

- **Swift throughout.** An application protocol, a route builder, composable
  middleware, typed models, and HTML templates compiled by SwiftPM.
- **Controllers with checked routes.** Routes name controller actions, and the
  compiler rejects a route to an undeclared action or an action without a
  function. `resources` routes REST actions with `only:` and `except:`, and
  controller plugs run before the actions you choose.
- **Model changesets (in development).** `conn.permit(RecipesContext.permitted)`
  decodes only the listed fields. Define model rules once in the context's
  `changeset` function. Live previews call `requireValid()`, and create and
  update call `repo.save`. HTML and JSON use the same field errors and status
  422. See [Data and migrations](Sources/Roost/Roost.docc/DataAndMigrations.md).
- **Logs and traces per action.** One log line per request names the action,
  route, and parameters, with passwords and tokens filtered. Tracing spans are
  named after routes, with a child span per action.
- **Connected generators.** Create models, contexts, migrations, controllers, views,
  and input tests together. Routes are registered in your app, existing files
  are protected, and migration filenames preserve dependency order.
- **A browser workflow.** Form decoding, method overrides, CSRF protection,
  server-side sessions, one-time flash messages, and 422 validation responses
  that retain submitted values.
- **Authentication and ownership.** Generate registration, login, and logout
  with salted password hashing and revocable session tokens. Scoped resources
  check the authenticated owner on reads, updates, and deletes, and a
  `ScopedRepo` applies that check to every query and write of a context.
- **Key-value stores.** `conn.store` keeps typed values, counters, caches, and
  sessions in memory during development, and on Valkey in production once
  `ROOST_STORE_URL` is set. Tests get a fresh memory store each.
- **Tests close to the application.** Run the application pipeline in-process,
  keep cookies across requests, submit forms, and inject a transaction-owned
  repository for database isolation.

## Try it in the browser

[Open the Roost Playground →](https://roost-framework.github.io/swift-roost/playground.html)

Start with Counter, Greeting, or Toggle. Jump to a supported value, edit the
Swift source, and run the example. The previous preview stays available if an
edit falls outside the lesson.

This is a **browser-only guided preview**: JavaScript simulates the examples;
the page does not compile Swift or upload your code. Copy or download a sample
to keep exploring.

The separate local Roost Playground uses the real Swift compiler and ESW Live.
It supports a one-file app, rebuilds on save, and keeps the working app available
when compilation fails. That companion project still requires development
checkouts and has not been published as a standalone release.

## Documentation

Roost includes native DocC guides and API references for **Roost** and
**RoostTest**, with the same searchable navigator used by ESW's documentation.
Browse the [documentation for the latest release](https://roost-framework.github.io/swift-roost/docs/latest/)
or [pick a release](https://roost-framework.github.io/swift-roost/docs/). In this checkout, start with [Getting started](Sources/Roost/Roost.docc/GettingStarted.md), then
follow the guides for controllers, routes, views and forms, authentication, Spectro migrations,
testing, and deployment.

See [building and browsing the documentation](Documentation/README.md) to generate
the complete reference locally or prepare it for static hosting.

## Quickstart

Install the CLI, generate an app with one route, then one with a database, and
finish with the complete reading-list example.

### 1. Install the CLI

You need Swift **6.3 or later** and macOS 15+ or Linux. For an app with a
database, install Apple's [container](https://github.com/apple/container) tool or
Docker: the CLI runs the app's development PostgreSQL in a container. The
reading-list example instead needs a local PostgreSQL server with its client
tools. On Debian/Ubuntu, install `zlib1g-dev` for Nexus. No Node.js toolchain is
needed for the default Pico CSS setup.

Install the CLI with [Mint](https://github.com/yonaskolb/Mint):

```sh
brew install mint
mint install roost-framework/roost-cli@3.6.0
roost --version
```

Mint builds the CLI from source and links `roost` into `~/.mint/bin`; add that
directory to your `PATH`. The CLI lives in its own small
[roost-cli](https://github.com/roost-framework/roost-cli) package, so it does
not resolve the framework's dependencies.

Without Mint, for example on Linux, build from a checkout:

```sh
git clone --branch 3.6.0 --depth 1 https://github.com/roost-framework/roost-cli.git
cd roost-cli
swift build -c release --product roost
```

Then copy `.build/release/roost` to a directory on your `PATH`.

Generated apps download Roost 3.6.0, Spectro 4.x (from 4.1.0), Nexus 2.x (from 2.1.0),
and ESW 1.x (from 1.14.0) through SwiftPM. No companion source checkouts or dependency overrides are needed.
Roost turns off Nexus's default `Vapor` trait, so SwiftPM skips Vapor and its dependencies.
Existing apps retain their resolved versions until you run `swift package update`.

From Roost 2.3, the `Valkey` trait lets the app's key-value store and sessions
live on a Valkey or Redis server: add `"Valkey"` to the traits and set
`ROOST_STORE_URL=valkey://…`. Without it, SwiftPM doesn't download the Valkey
client. See the Key-value stores guide (`Sources/Roost/Roost.docc/KeyValueStores.md`).

To try the new model changesets, use the CLI from a sibling checkout. Set
`ROOST_ECOSYSTEM_PATH` to the absolute path of the directory containing
`swift-roost`, `Spectro`, `Nexus` and `esw` before generating and building.
Use the lowercase name `esw` on case-sensitive filesystems. Leave the local
overrides unset when trying a published release.

### 2. Start with one route

For a first app that needs no database or templates:

```sh
roost new HelloApp --no-db --no-esw
cd HelloApp
roost server --port 8080
```

Open [localhost:8080](http://localhost:8080). Edit
`Sources/HelloApp/Controllers/PageController.swift` and save to rebuild. The generated test is ready
to run with `swift test`. Stop the server with Ctrl-C.

### 3. Generate an authenticated app

For an app with data, generate a separate project. From `HelloApp/`:

```sh
cd ..
roost new TodoApp
cd TodoApp

roost gen auth
roost gen resource Todo title:string done:bool --both --scope user_id
```

This creates HTML pages and a JSON API backed by one context. Ownership comes
from the authenticated user; clients cannot choose another user's `user_id`.

### 4. Start the database and run

```sh
roost db setup
roost server
```

`roost db setup` starts PostgreSQL 18 in a container named `roost-todoapp-db`,
with Apple's container tool or Docker, then creates the development database
and runs the migrations. It prints the address, a port on `127.0.0.1` that the
app's name picks and that stays the same between runs:

```text
[roost] Postgres: 127.0.0.1:16028 (roost-todoapp-db, docker)
```

`roost server` reuses the container and serves the app on port 8080, or the
next free port. `swift test` doesn't start the container: the generated tests
need no database, and for tests that do, create the test database once and
pass the printed port. `withTestDatabase` applies the migrations added since:

```sh
ROOST_ENV=test roost db setup
DB_HOST=127.0.0.1 DB_PORT=16028 swift test
```

To use a PostgreSQL server of your own, export `DB_HOST`, which turns the
container off, with `DB_PORT`, `DB_USER`, and `DB_PASSWORD`. `roost db reset`
starts the database over; removing the container (`docker rm -f
roost-todoapp-db`) discards all of its data. The
[CLI guide](Sources/Roost/Roost.docc/CLIAndGenerators.md) has the details.

Open [localhost:8080/auth/register](http://localhost:8080/auth/register), create an
account, then visit `/todos`. The JSON API lives at `/api/todos`. Mutating
cookie-authenticated JSON requests also require an `X-CSRF-Token` header.

The development server watches Swift and template files. After a successful
rebuild it restarts the app; a compiler error leaves the previous server running.

The [full tutorial](Sources/Roost/Roost.docc/BuildATodoApp.md) covers a second resource, contexts,
browser tests, and migrations in more detail.

Migration commands use **Spectro's migration manager**, through Roost's application
configuration. A new app lists its migrations in a `MigrationRegistry` in
App.swift: each is a Swift type in `Sources/<App>/Migrations/`, written with
Spectro's migration DSL, which the generators write and add to the registry.
An app created by roost-cli 3.4 or earlier keeps SQL files in
`Sources/Migrations/`, with `-- migrate:up` and `-- migrate:down` sections, and
the generators keep writing SQL for it. Spectro applies migrations
transactionally and records their versions in `schema_migrations`.

### 5. Run the reading-list example

The [Roost reading-list example](examples/Roost) is a complete app with
authentication, ESW pages, a live page, a JSON API, and database-backed tests.
Its helpers expect a local PostgreSQL server with `psql`, `createdb`, and
`dropdb` on your `PATH`, and the `roost` CLI. From this checkout:

```sh
cd examples/Roost
./dev     # serves the example on port 4000
./check   # runs its tests in a throwaway database
```

Its README walks through the generated code and the application-specific additions.

## The stack

| Layer                                             | Responsibility                                                                             |
| ------------------------------------------------- | ------------------------------------------------------------------------------------------ |
| [Nexus](https://github.com/roost-framework/Nexus)     | Connections, routing, middleware, and the Hummingbird HTTP adapter.                        |
| [Spectro](https://github.com/roost-framework/Spectro) | Typed PostgreSQL models, queries, repositories, transactions, and migrations.              |
| [ESW](https://github.com/roost-framework/ESW)         | HTML templates compiled into Swift render functions.                                       |
| Roost                                             | Application lifecycle, conventions, generators, browser integration, and the test harness. |

An HTTP request passes through service injection, session loading, application
middleware, and routing. The controller action calls a context through `conn.repo()`.
Session persistence is awaited before response hooks run. `TestApp` uses the same
pipeline and finalization path as the server.

## Application structure

The generated Todo app keeps domain operations separate from transport and views:

```text
TodoApp/
├── Package.swift
├── Sources/
│   └── TodoApp/
│       ├── App.swift             # Configuration, middleware, routes, and migrations
│       ├── Models/              # Spectro schemas
│       ├── Contexts/            # Repository-backed domain operations
│       ├── Controllers/         # HTML and JSON actions
│       ├── Migrations/          # Swift migrations, listed in App.swift
│       ├── Routes/              # Route tables split out of App.swift
│       ├── Plugs/               # Application middleware
│       └── Views/               # ESW layouts and resource templates
├── Public/                      # CSS and other static assets
└── Tests/TodoAppTests/
```

Contexts accept `any Repo`. Controllers use the application's repository and
tests can inject a transaction repository. HTML and JSON decode the same
`TodosContext.permitted` fields. With the sibling checkouts, put model rules
in `TodosContext.changeset(_:for:)`. Create and update pass the result to
`save`. Live forms preview the rules with `requireValid()` and check them again
on submit. Generators targeting Roost 3.6 keep `validate(_:)`.

## Views and forms

The HTML and auth generators create ordinary Swift view files beside headerless
ESW templates. Edit the view's typed data and presentation helpers; ESWBuildPlugin
generates rendering methods without overwriting your code.

```swift
// Views/auth/RegisterView.swift
import Roost

@ESWTemplate("register.esw")
struct RegisterView {
    var email: String = ""
    var error: String? = nil
}

// In a route:
// return try conn.render(RegisterView(), title: "Register")
```

```html
<.form action="/auth/register" method="post">
    <input type="email" name="email" value="<%= email %>">
    <button type="submit">Create account</button>
</.form>
```

`conn.render` supplies a request-scoped form context and applies `RoostApp.layout`.
New projects include a `LayoutView` and configure this property once. For an
existing app, configure the layout explicitly when adopting typed page views:

```swift
var layout: HTMLLayout? {
    { conn, title, content in
        LayoutView(conn: conn, title: title, content: content).render()
    }
}
```

A legacy layout can call `renderLayout(conn:title:content:)` from the same closure.
`title` defaults to an empty string, and `status` defaults to `.ok`; pass
`status: .unprocessableContent` when displaying validation errors. Without a layout,
`conn.render` returns the view's HTML alone.

The standard form component uses the browser middleware's session token. Page
structs and route calls need no `csrfToken` property. Same-origin POST/PUT/PATCH/
DELETE forms get a hidden CSRF field; GET and external forms do not. PUT/PATCH/
DELETE use POST with `_method`. Token validation remains in `browserPlugs()`.
Set a `sessionStore` on the app and use `browserPlugs()`, as new projects do.
A missing token/context or invalid form configuration makes `conn.render` throw;
the normal error handler returns an error response. Calling a form directly outside
this boundary emits an inert diagnostic comment instead of an unprotected form.
Plain `<form>` elements remain literal HTML and do not receive these features.

For dynamic actions use Swift expressions, such as
`<.form action={"/items/\(item.id)"} method="delete">`. Attributes are declared in
Swift parameter order: `action`, `method`, `id`, `class`, `multipart`, `attributes`.
Additional attributes can use `attributes={["novalidate": "", "data-kind": "editor"]}`.
Values are escaped; reserved structural attributes cannot be overridden by that map.
ESW stays independent of HTTP; request context and this component belong to Roost.

## Live pages

`LivePage` receives the current Roost connection in its mount and event handlers,
so interactive pages reuse the same authenticated scopes and contexts as controllers.
`live("/bookmarks", BookmarksLive())` serves a page with ESWLive's initial HTML,
SSE updates, and POST events, inside a `scope` like any route, and the app
closes its streams during shutdown. A context updates open pages with
`pubSub.broadcast(event, to: topic)`, without naming them.

The reading-list example updates rows and counts without navigation, retains
native form submissions without JavaScript, and exercises offline recovery,
lost replies, ownership, and logout in its browser suite. The integration uses
ESW 1.14.0 or later. Live state remains process-local.
See [Live pages](Sources/Roost/Roost.docc/LivePages.md) and the
[example's instructions](examples/Roost/README.md#live-page-and-browser-regression-tests).

## Configuration

Configuration is expressed in Swift through `RoostApp`. The generated app
also reads these environment variables; export them in your shell or set them in
your process/container environment. `.env` files are not loaded automatically.

| Variable               | Default / behavior                                                                                                                                |
| ---------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------- |
| `ROOST_ENV`            | `dev`; accepts `dev`, `test`, or `prod`.                                                                                                          |
| `ROOST_HOST`           | `127.0.0.1`; generated containers use `0.0.0.0`.                                                                                                  |
| `ROOST_PORT`           | `8080`.                                                                                                                                           |
| `ROOST_SECRET_KEY_BASE` | At least 32 random bytes (`openssl rand -base64 48`) for `CookieSessionStore`'s key. Required in production by an app that uses it; development generates one in `.build/`. |
| `DATABASE_URL`         | The whole connection: `postgres://user:password@host:port/database?sslmode=require`. Each part it contains takes precedence over the `DB_*` variable. Setting it turns roost's container off, as `DB_HOST` does. |
| `DB_HOST`              | `localhost`. `roost db`, `migrate`, and `server` point it at their container; setting it yourself turns the container off.                        |
| `DB_PORT`              | `5432`.                                                                                                                                           |
| `DB_USER`              | `postgres`; set it to your PostgreSQL role.                                                                                                       |
| `DB_PASSWORD`          | `postgres`; override for your environment.                                                                                                        |
| `DB_NAME`              | Overrides the database name. Otherwise a configured base gets `_dev` or `_test`; production uses the base name. Set it explicitly for deployment. |
| `ROOST_ECOSYSTEM_PATH` | Parent of the local checkouts. Set it for both code generation and SwiftPM resolution.                                                            |
| `ROOST_FRAMEWORK_PATH` | Explicit framework path. With an ecosystem root, new apps look for `swift-roost` then `Roost`. Otherwise they use the published package. |
| `ROOST_ESW_PATH`       | Optional ESW checkout path; overrides ESW alone and takes precedence over ecosystem mode.                                                         |

The generated `MemorySessionStore` lasts for one process. Provide a shared,
persistent `SessionStore` for sessions that must survive restarts or work across
multiple app instances. Read the [session guide](guides/server-side-sessions.md)
for lifecycle and storage semantics.

## CLI reference

Run `roost <command> --help` for options.

| Command                                                       | Purpose                                                                         |
| ------------------------------------------------------------- | ------------------------------------------------------------------------------- |
| `roost new MyApp`                                             | Create an app with PostgreSQL configuration, ESW, and Pico CSS.                 |
| `roost gen auth`                                              | Add and register browser authentication, with email confirmation, password reset and settings. |
| `roost gen resource Post title:string body:text`              | Generate a complete HTML resource.                                              |
| `roost gen resource Post title:string --json`                 | Generate a JSON resource.                                                       |
| `roost gen resource Post title:string --both --scope user_id` | Generate authenticated HTML and JSON controllers with ownership checks.         |
| `roost gen resource Post title:string --model-only`           | Generate model, context, migration, and input tests.                            |
| `roost gen live Post title:string`                            | Generate an HTML resource whose index is a live page, like `mix phx.gen.live`.  |
| `roost gen migration add_post_index`                          | Create an empty Swift migration and add it to App.swift's registry, or SQL without one. |
| `roost migrate up\|down\|status`                              | Apply, roll back, or inspect migrations using the app's database configuration. |
| `roost migrate down --step 2`                                 | Roll back the two newest migrations; `--all` rolls back every one.              |
| `roost db setup`                                              | Create the database, migrate it, and run `Seeds/<env>.sql` when it exists.      |
| `roost db create\|drop\|seed\|reset`                          | Create, drop, or seed the database; `reset` drops it and runs `setup`.          |
| `roost routes`                                                | List every route's method and path in matching order.                          |
| `roost server --port 8080`                                    | Build, serve, and watch for changes.                                            |
| `roost build`                                                 | Build the app and configured CSS assets.                                        |
| `roost gen dockerfile`                                        | Generate a multi-stage Linux Dockerfile.                                        |

## Testing

Run the framework tests from the Roost checkout:

```sh
swift test
```

Generated app tests use Swift Testing and `RoostTest`:

```swift
import Testing
import RoostTest
@testable import TodoApp

@Test("The app responds through its real middleware")
func welcome() async throws {
    let app = try await TestApp(TodoApp.self, database: .some(nil))
    let response = try await app.get("/")
    #expect(response.status.code == 200)
    #expect(response.text.contains("Welcome to TodoApp"))
}
```

`database: .some(nil)` opens no database client. A test that uses the app's
database awaits `app.shutdown()` when it finishes, as well as when it throws.

`app.browser()` adds a cookie jar and form submission helpers. For database
isolation, `withTestRollback` supplies a repository to inject into the app and
its contexts. A workflow that starts its own transaction, such as registration,
runs inside it too: its transaction is a savepoint of the test's.

### Test a generated application

From a sibling [roost-cli](https://github.com/roost-framework/roost-cli)
checkout with PostgreSQL running locally, exercise the new changesets with
the complete local stack.

```sh
unset ROOST_ESW_PATH
python3 scripts/check_generated_app.py --framework ../swift-roost --ecosystem .. --release
```

`--ecosystem ..` selects the local Spectro, Nexus and ESW checkouts and enables
the changeset templates. `--framework` alone selects the framework source and
leaves companion selection to SwiftPM and the environment. For a separate
check against published versions, run
`python3 scripts/check_generated_app.py --published-framework --release`.

The check generates a new app and runs its tests against a temporary database.
With `--release`, it serves the optimized executable from a separate directory
in production mode. HTTP checks include rejected edits, live validation,
two-user isolation and authentication. The check rolls back two migrations
and reapplies them. Pass `--work-dir` with a fresh directory to keep the app
and logs after success.

## Deployment

The compiled application includes its migration command. Build an optimized
executable, configure the target database, and run migrations explicitly:

```sh
swift build -c release
export ROOST_ENV=prod
export DB_NAME=todo_app
# Set DB_HOST, DB_PORT, DB_USER, and DB_PASSWORD for the target database.

.build/release/TodoApp migrate up
.build/release/TodoApp
```

Run from the application directory, or package the executable alongside `Public/`
and the `<Package>_<Target>.resources` directory (`.bundle` on macOS) from
`.build/release`, where a migration registry reads any SQL it bundles. An app
without a registry reads `Sources/Migrations/` instead. Starting the server
does not apply migrations.

`roost gen dockerfile` generates a Swift 6.3.3 build stage and matching slim
runtime, installs zlib, and includes public assets, the executable's resource
bundles, and `Sources/Migrations/` for an app without a registry. Supply the
`DB_*` variables to the container. Generated Dockerfiles resolve published
dependencies, including Roost 3.6.0; no framework source checkout is required
in the container build context.

## Troubleshooting

- **The compiler cannot find `Roost`.** Require `swift-roost` 2.0.0 or later
  and use the `Roost` product. The 1.x tags contain the earlier Peregrine names.
  Unset stale dependency overrides and run `swift package resolve`.
- **Templates collide or typed views are missing.** Require ESW 1.14.0 or later
  in the app's direct dependency, and run `swift package resolve`. Remove an
  outdated `ROOST_ESW_PATH` or `ROOST_ECOSYSTEM_PATH` override. File templates
  also need `ESWBuildPlugin` on the application target.
- **Linux prints `Internal Error: DecodingError.dataCorrupted` during compilation.**
  On Swift 6.3.3, a macro process can emit this diagnostic as it exits.
  See [Troubleshooting](Sources/Roost/Roost.docc/Troubleshooting.md#linux-prints-a-json-error-during-compilation)
  to distinguish it from a request decoding failure.
- **PostgreSQL refuses the connection.** With the CLI's container, check the
  address `roost` printed, and that `swift test` gets the same `DB_HOST` and
  `DB_PORT`. With your own server, confirm it is running and that the exported
  `DB_*` values match your role and database. Run migrations for both
  development and test databases.
- **An app called `Roost` is rejected.** That name belongs to the framework
  module. Choose `ReadingRoom`, `TodoApp`, or `RoostExample`.
- **The browser still shows the previous code.** Check the development
  server's build output. Compilation must succeed before the server restarts;
  refresh the browser afterward.

## Current boundaries

The main verified path is a PostgreSQL-backed application with authenticated
HTML and JSON resources. Additional APIs exist for SSE, channels, jobs, mail,
and PubSub, with different levels of implementation:

- PubSub has in-memory and Valkey implementations. Jobs run in the background
  from PostgreSQL, through swift-jobs, or inline in memory.
- Channels accept Phoenix's JavaScript client over WebSocket. Mail goes
  through an SMTP relay with `SMTPDelivery`, one connection per email.

The framework is now **Roost.** Existing apps should follow the
[rename guide](guides/renaming-to-roost.md) for imports, environment variables,
and session changes.

## Contributing

Keep changes grounded in a runnable workflow. Before pushing a framework or
generator change, commit it and run `python3 scripts/check_local.py`, which runs
CI's jobs on your machine: the tests on it and in a Linux container (Docker),
against PostgreSQL and Valkey, the example app with its browser tests, and the
generated-app acceptance check from a roost-cli checkout beside this one. Include
the relevant companion repository revisions when reporting integration results.

Start with the [Todo tutorial](Sources/Roost/Roost.docc/BuildATodoApp.md) or
[session lifecycle](guides/server-side-sessions.md). The [specs](specs/README.md)
describe design work; check the implementation and tests for current behavior.

The [Roost mark](assets/brand/README.md) is included in `assets/brand/`.
