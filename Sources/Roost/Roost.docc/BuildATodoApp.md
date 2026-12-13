# Build an authenticated Todo app

Generate an app with sign-in, an ownership-scoped resource, and a second resource, then test it and prepare a release.

## Overview

roost-cli's acceptance check, `scripts/check_generated_app.py`, runs these
commands: it creates an app with the same resources, applies its migrations to
an isolated PostgreSQL database, runs its generated tests, and checks two users
over HTTP.

Use Swift 6.3 or later, the `roost` CLI, and Apple's container tool or Docker
for the development database (or a PostgreSQL server of your own). The app
resolves Nexus 2.x (from 2.1.0), Spectro 4.x (from 4.1.0), and ESW 1.x (from 1.14.0) from
their releases; no companion source checkouts are needed. On Debian/Ubuntu,
install `zlib1g-dev` before building. The generated Dockerfile installs the
build headers and runtime zlib package.

### Install the CLI

Install the Roost CLI with [Mint](https://github.com/yonaskolb/Mint) and add
`~/.mint/bin` to your `PATH`:

```sh
brew install mint
mint install roost-framework/roost-cli@3.6.0
```

Without Mint, build from a checkout as described in <doc:GettingStarted>.

The generated application resolves Roost and its companions from their releases.
Framework contributors can opt into local sources with `ROOST_FRAMEWORK_PATH`,
`ROOST_ECOSYSTEM_PATH`, or `ROOST_ESW_PATH`.

### Generate and start

```sh
roost new TodoApp
cd TodoApp
roost gen auth
roost gen resource Todo title:string done:bool --both --scope user_id
roost gen resource Note body:text
```

The generators register their routes and middleware in `App.swift`:

```swift
@RouteBuilder var routes: [Route] {
    scope("/auth") { authRoutes() }
    resources("/todos", TodoController.self)
    scope("/api") { resources("/todos", TodoAPIController.self) }
    resources("/notes", NoteController.self)
    // roost:routes
    GET("/", PageController.self, .home)
}
```

Each route names a controller action in `Controllers/`. `authRoutes()` lives in
`Routes/AuthRoutes.swift`, routing to `RegistrationController`,
`SessionController`, and `ResetPasswordController`. The generators refuse to
overwrite existing files. `TodoController` is a `@Resource` controller with its
seven actions written out, so you can read and change them; see
<doc:Controllers>.
`--scope user_id` takes ownership from the identity loaded by authentication
middleware: `TodoController` runs `requireAuth()` before every action, and
`TodosContext` reads the signed-in user from the request, so its queries reach
only that user's Todos. Actions decode input with
`conn.permit(TodosContext.permitted)`, the fields a request may set, so
submitted `user_id` values are ignored.
For other scope types, generate `--model-only` and write the scope resolution for
your domain explicitly.

Start the database, then the server:

```sh
roost db setup
roost server
```

`roost db setup` starts PostgreSQL 18 in a container named `roost-todoapp-db`,
with Apple's container tool or Docker, creates the `todo_app_dev` database, and
runs the migrations. It prints the database's address, a port on `127.0.0.1`
derived from the app's name:

```text
[roost] Postgres: 127.0.0.1:16028 (roost-todoapp-db, docker)
```

`roost server` reuses the container and serves on port 8080, or the next free
port, which it prints.

`swift test` doesn't go through the CLI, so it connects to `localhost:5432`
unless your shell says otherwise. The password reset tests that `roost gen
auth` writes use the test database, and fail with a message that names the
command below until it exists. Create the test database in the container and
give the tests the printed port:

```sh
ROOST_ENV=test roost db setup
DB_HOST=127.0.0.1 DB_PORT=16028 swift test
```

To run your own PostgreSQL instead, export `DB_HOST`, which turns the
container off, and `DB_PORT`, `DB_USER`, and `DB_PASSWORD`. For Postgres.app's
local user:

```sh
export DB_HOST=localhost DB_PORT=5432 DB_USER="$USER" DB_PASSWORD=""
```

`roost db reset` drops the database and sets it up again. Removing the
container, with `docker rm -f roost-todoapp-db`, discards every database in it.

Visit `/auth/register`, then `/todos`. Register a second user in another browser
profile. Each user should see and modify only their own Todos. `/notes` is the
second, unscoped resource. The shared layout displays one-time flash messages.

The standard browser pipeline parses forms, applies `_method` overrides, loads
flash and checks CSRF. Unchecked Boolean inputs become `false`. Failed validation
returns HTTP 422 with the submitted values and field errors. Cookie-authenticated
JSON routes require an `X-CSRF-Token` header, including `/api/todos`. A bearer-only
API can use a separate pipeline; JSON content type alone does not disable CSRF.

### Where to put application logic

`TodosContext` accepts `any Repo` and the owner's ID, so the same operations
work from controller actions, a script, or a transaction-owned test repository:

```swift
let todos = TodosContext(repo: conn.repo(), userID: user.id)
let records = try await todos.list()
let updated = try await todos.update(
    id,
    with: Changes<Todo>().setting(\.title, to: "Ship the app").setting(\.done, to: true)
)
```

A controller action writes `TodosContext(conn)` instead, which reads the
signed-in user from the request and answers 401 without one.

The generated ownership column cannot be changed through these operations.
Every read, update and delete checks ownership; missing and foreign-owned IDs
return 404. The fields a request may set are declared once, in the context's
`permitted`, and decoded by both the HTML and JSON controllers. The context's
`changeset` runs inside `create` and `update`, so callers outside HTTP get the
same checks. Generators targeting Roost 3.6 and earlier call `validate(_:)` here.

The server logs one line per request with the action that handled it, such as
`POST /todos → TodoController.create → 303 in 4.2ms`. Its parameters are
attached as metadata, with `password` and `_csrf_token` shown as `[FILTERED]`.

`AccountsContext` uses Roost's salted password hashing. Registration creates
both user and token in one transaction. Only a hash of the login token is kept
in `user_tokens`; the browser session keeps the original token. Authentication
uses a filtered lookup and enforces the token lifetime. Logout revokes the token
and rotates the browser's session ID. `/auth/reset` emails a link that sets a
new password once, within an hour, and ends the user's open sessions; in
development the link is in the server's log. See
<doc:AuthenticationAndSessions>.

The generated `MemorySessionStore` keeps sessions in one running process, which
loses them when it restarts, as `roost server` does after each change.
``CookieSessionStore`` keeps each session in its encrypted cookie instead, so
sessions survive restarts and every instance reads them. It needs
`ROOST_SECRET_KEY_BASE` in production.

### Test a request with rollback

Use `TestApp` for the same middleware and request finalizer as the server.
`app.browser()` creates a cookie jar; create two to test user isolation. Form
posts use `browser.post(path, form: values)` and redirects are returned so tests
can assert them before following them.

For database tests, inject the transaction repository into both the context and
`TestApp`:

```swift
let config = Database.postgres()
let client = try SpectroClient(hostname: config.hostname, port: config.port,
    username: config.username, password: config.password, database: config.database)
try await withTestRollback(repository: client.repository()) { transaction in
    let app = try await TestApp(TodoApp.self, repository: transaction)
    var fixture = User()
    fixture.email = "ada@example.test"
    fixture.hashedPassword = try Auth.hashPassword("a long password")
    let user = try await transaction.insert(fixture)
    let todos = TodosContext(repo: transaction, userID: user.id)
    // Make requests, and assert persisted behavior here.
}
await client.shutdown()
```

`withTestRollback` rolls the test's transaction back even on success and propagates
unexpected failures. A workflow that opens its own transaction, such as
registration, runs inside it as a savepoint of the test's transaction.
`TestApp` uses a task-local `.test` environment. If it creates its
own database client, close it with `await app.shutdown()`; injected repositories
remain owned by their caller.

### Migrations and release

`roost migrate up|down|status` executes the app's migration entry point. The
server and migrations therefore use the same `Database` configuration, including
`DB_HOST`, `DB_PORT`, `DB_USER`, `DB_PASSWORD`, and `DB_NAME`. Migrations are explicit;
starting the server does not migrate a database automatically.

```sh
roost gen dockerfile
# After building a release, the compiled executable also supports:
.build/release/TodoApp migrate status
```

The Dockerfile uses matching Swift 6.3.3 build and runtime images, includes public
assets and the executable's resource bundles, where the migration registry
finds any SQL it bundles, and sets the runtime working directory. See the official
[Swift container images](https://hub.docker.com/_/swift/) for the image variants.
<doc:ConfigurationAndDeployment#Deploy-with-Docker> takes the image to production.

### Verify the generated release

From a sibling roost-cli checkout, run the acceptance check with a local
PostgreSQL server and the PostgreSQL client tools on your path.

```sh
unset ROOST_ESW_PATH
python3 scripts/check_generated_app.py --framework ../swift-roost --ecosystem .. --release
```

This command expects `swift-roost`, `Spectro`, `Nexus` and `esw` beside
`roost-cli`. The ecosystem option enables the context changesets described
in <doc:DataAndMigrations>. To check the published packages separately, use
`--published-framework --release` without either checkout option.

The script creates a fresh TodoWorkshop and runs the generated tests in debug.
It then builds an optimized executable and starts it with `ROOST_ENV=prod`
in a separate directory with its public assets and any file-based migrations.
An invalid JSON update must report the same field errors as an invalid
creation and leave the stored row unchanged. A live submission must still
reject a blank title after a valid preview.

The check rolls back two migrations, verifies both are pending and reapplies
them before dropping its database. By default a successful run removes its
workspace. Pass `--work-dir` with an empty directory to retain the app and logs.
