# CLI and generators

Create connected application files, then make the domain code your own.

## Overview

Install the CLI as shown in <doc:GettingStarted>.

### Generate a reading room

From any directory:

```sh
roost new ReadingRoom
cd ReadingRoom
roost gen auth
roost gen resource Bookmark title:string url:string read:bool --both --scope user_id
```

Use an app name distinct from `Roost`, `RoostTest`, and `RoostCLI`. Those names
belong to framework modules.

The resource command creates a Spectro model, a context that conforms to
``ResourceContext``, a migration, ESW views, an HTML `BookmarkController`
marked ``Resource()`` and a JSON `BookmarkAPIController`, and input tests. The
migration is a Swift type in `Sources/<App>/Migrations/`, which the
`RoostMigrations` plugin lists in ``RoostApp/migrations``; an app that lists
them by hand gets it added there, and an app without a registry gets an SQL
file in `Sources/Migrations/`. It also registers the routes in the generated
application:

```swift
resources("/bookmarks", BookmarkController.self)
scope("/api") { resources("/bookmarks", BookmarkAPIController.self) }
```

The HTML controller's seven actions are written out as `@Resource`'s
conventions run them, so you can read and change them; `--bare` writes none
and leaves them to the conventions. See <doc:Controllers>.

With `--scope user_id`, the HTML controller runs `requireAuth()` before every
action, and the context reads the signed-in user from the request, so both
controllers reach only that user's records. The controllers decode input with
`conn.permit(BookmarksContext.permitted)`, the list of fields a request can
set. Authentication is generated
first so the ownership foreign key can reference the users table.

### Run the development database

`roost db`, `roost migrate`, and `roost server` start PostgreSQL in a container
of the app's own, so you don't install PostgreSQL to develop. The CLI uses
Apple's `container` tool when it's on your `PATH`, and Docker otherwise; set
`ROOST_CONTAINER_RUNTIME` to choose one. The first start downloads the
`postgres:18` image.

```sh
roost db setup
roost server
```

Each command prints the database it uses:

```text
[roost] Postgres: 127.0.0.1:15436 (roost-readingroom-db, docker)
```

The container is named `roost-<app>-db`. Its port, on `127.0.0.1` only, is
derived from the app's name: it lies between 15432 and 16431 and stays the same
from one run to the next. The CLI passes `DB_HOST`, `DB_PORT`, `DB_USER`, and
`DB_PASSWORD` (`postgres` and `postgres`) to the app it runs. The container
keeps running after the command ends, and the next command reuses it, starting
it again if it stopped. An app with neither a migration registry nor
`Sources/Migrations/`, such as one made with `--no-db`, gets no container, and
`roost routes` doesn't start one.
Without Apple's container or Docker, the CLI says so and the app connects to
`localhost:5432`.

`roost server` serves on port 8080, or the next free port when 8080 is taken,
and prints the address. Register at `/auth/register`, then visit `/bookmarks`.
The JSON resource is at `/api/bookmarks`. Its mutating requests use the session
cookie and CSRF token.

### Run the tests against it

`swift test` doesn't go through the CLI, so it reads the `DB_*` variables from
your shell, and without them connects to `localhost:5432`. The generated tests
open no database, so `swift test` passes without one. For tests that use the
app's database, create the test database in the container, then pass the port
the CLI printed:

```sh
ROOST_ENV=test roost db setup
DB_HOST=127.0.0.1 DB_PORT=15436 swift test
```

The container's user and password are `postgres`, which are also the defaults
for `DB_USER` and `DB_PASSWORD`. Set the two variables on the command, as here,
rather than exporting them: an exported `DB_HOST` also tells the CLI not to start
the container.

### Bring your own PostgreSQL

Set `DB_HOST`, whatever its value, and the CLI leaves the container alone and
prints `DB_HOST is set; using the Postgres at …`. Set the other variables to
match your server. For a local role matching your shell user, as Postgres.app
creates:

```sh
export DB_HOST=localhost
export DB_PORT=5432
export DB_USER="$USER"
export DB_PASSWORD=""
unset DB_NAME

roost db setup
ROOST_ENV=test roost db setup
swift test
roost server
```

`DB_NAME` stays unset so development and tests use distinct databases, the
generated base name with `_dev` or `_test`. See
<doc:ConfigurationAndDeployment> for every variable.

### Start over

`roost db reset` drops the database and sets it up again;
`ROOST_ENV=test roost db reset` does the same for the test database. The
container keeps its data inside it, with no volume, so removing it discards
every database it held, and the next `roost` command creates a fresh one:

```sh
docker rm -f roost-readingroom-db
# With Apple's container:
container stop roost-readingroom-db
container rm roost-readingroom-db
```

### Find the generated code

```text
ReadingRoom/
├── Package.swift
├── Sources/
│   ├── ReadingRoom/
│   │   ├── App.swift
│   │   ├── Models/
│   │   ├── Contexts/
│   │   ├── Controllers/
│   │   ├── Routes/
│   │   ├── Plugs/
│   │   └── Views/
│   └── Migrations/
├── Public/
└── Tests/ReadingRoomTests/
```

Put model rules in the context's `changeset` function. Create, update and live
preview all call it. See <doc:DataAndMigrations> for the write path and how to
migrate the `validate(_:)` generated for Roost 3.6 and earlier. Controllers
handle HTTP and routes list the endpoints. Change the typed view and template
together when their inputs change.
Generators refuse file overwrites; after generation, the files are yours to edit.

The local `examples/Roost` reading-list app demonstrates this structure with
validation, filtering, private reading queues, and PostgreSQL workflow tests.
It keeps the earlier validation API to build with released dependencies.
Its `./dev` and `./check` helpers own local setup and disposable test databases.

### Choose the output you need

| Command or option | Result |
| --- | --- |
| `new MyApp` | App with database configuration, ESW, and Pico CSS. |
| `new MyAPI --no-db --no-esw` | Starter without database setup or file templates. |
| `new MyApp --tailwind` | Tailwind configuration instead of Pico. |
| `gen resource Post title:string` | HTML CRUD resource. |
| `gen resource Post title:string --json` | JSON resource. |
| `gen resource Post title:string --both` | Both transports sharing one context. |
| `gen resource Post title:string --bare` | HTML CRUD resource whose controller leaves its actions to `@Resource`'s conventions. |
| `gen resource Post title:string --model-only` | Model, context, migration, and input tests. |
| `gen resource` or `gen schema`, without a model name | Asks in the terminal for the model, its fields, and the options above, then shows the one-line command that generates the same files. |
| `gen live Post title:string` | HTML resource whose index is a `LivePage`: list, validated create form, and delete without reloads. |
| `gen migration add_post_index` | Empty Swift migration, added to App.swift's registry; `roost migrate` fails until you fill it in. An app without a registry gets an SQL file. |
| `migrate up / down / status` | App-configured migration operations. |
| `migrate down --step 2` | Roll back the two newest migrations; `--all` rolls back every one. |
| `db setup` | Start the development database, create the app's database, migrate it, and run `Seeds/<env>.sql` when it exists. |
| `db create / drop / seed / reset` | Create, drop, or seed the database; `reset` drops it and runs `setup`. |
| `routes` | Every route's method and path, in the order the app declares them, with the controller action or live page that handles it on a terminal. |
| `server --port 8080` | Start the development database, then build, serve, and watch for edits. |
| `build` | Build the app and its configured CSS assets. |
| `gen dockerfile` | Generate the Linux container build and runtime recipe. |

Run `roost <command> --help` for the command's supported options.
