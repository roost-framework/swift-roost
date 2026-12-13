# Coming from Phoenix

Find the Roost name for each Phoenix concept, and see what Roost doesn't have.

## Overview

Roost follows Phoenix's shape: an application with plugs and a router,
controllers that call contexts, schemas and changesets, templates compiled
ahead of time, live pages, channels, and generators that write all of it. The
language is Swift and the build is SwiftPM, so some things that Phoenix gets
from the BEAM have no equivalent.

Each table gives a status:

- **Works**: implemented and documented, for the use Phoenix developers expect.
- **Partial**: exists, with limits the linked article states.
- **None**: Roost has nothing for it.

<doc:ProjectStatus> lists the boundaries of each service.

### HTTP

| Phoenix | Roost | Status |
| --- | --- | --- |
| `Endpoint` | ``RoostApp``: its `plugs`, `sessionStore`, ``ServerConfig``, and `main()`, which serves through Hummingbird. `roost_staticFiles()` serves `Public/` like `Plug.Static`. | Works |
| `Router`, `scope`, `pipeline` | `@RouteBuilder var routes`, `scope`, and `NamedPipeline` values with `scope(_:pipelines:)`; `resources` routes REST actions with `only:` and `except:`. See <doc:RoutingAndMiddleware>. | Works |
| `Plug`, `Plug.Conn` | Nexus's `Plug`, a `(Connection) async throws -> Connection` function, and its immutable `Connection`. `assign` takes typed keys. | Works |
| Controller | ``Controller`` with a `ControllerAction` enum, or the `@Controller` and `@Resource` macros. A route to an action that doesn't exist fails to compile. See <doc:Controllers>. | Works |
| HEEx templates and components | ESW templates compiled to Swift by SwiftPM, typed `@ESWTemplate` views, and Roost's `<.form>` and field components. See <doc:ViewsAndForms>. | Works |
| Verified routes (`~p`) | Nothing checks paths at compile time. A ``Resource()`` controller builds its pages' paths with typed `path(.show(id))`, under a path it declares when it isn't routed by convention. Routes name actions the compiler checks, `TestApp.unroutedLinks(in:)` reports links and redirects no route serves in the pages a test fetches, and ``Roost/Roost/url(_:)`` builds absolute links. | Partial |
| `Plug.Upload` | ``Nexus/Connection/upload(_:)`` returns an ``Upload`` held in memory, not a temporary file. `browserPlugs(maxBodySizes:)` sets a limit by path prefix, like `Plug.Parsers`' `length`. Live pages don't take files. See <doc:UploadingFiles>. | Works |
| `mix phx.routes` | `roost routes`, or `App routes` on a compiled app. | Works |

### Data

| Phoenix | Roost | Status |
| --- | --- | --- |
| Contexts | Plain structs that take `any Repo`; the generators write them. ``ScopedRepo`` applies an owner to every query and write. See <doc:DataAndMigrations>. | Works |
| Ecto schemas | Spectro's `@Schema` models, PostgreSQL only. | Works |
| Changesets | `conn.permit` decodes allowed fields. The context's `changeset` returns a ``ModelChangeset`` with key-path rules and named constraints. `repo.save` reports ``ValidationErrors``. See <doc:DataAndMigrations>. | Works |
| `Repo.transaction` | Spectro's `transaction { repo in … }`. A transaction opened inside another is a savepoint, so code that opens one runs inside `withTestDatabase`, like Ecto's sandbox. There's no `Ecto.Multi`. | Partial |
| Ecto migrations | Swift migrations in `Sources/<App>/Migrations/`, one per file named after its ID, like Ecto's `priv/repo/migrations`. The `RoostMigrations` plugin lists them as ``RoostApp/migrations``. An app without a registry keeps SQL files in `Sources/Migrations/` with `-- migrate:up` and `-- migrate:down`. | Works |

### Real time

| Phoenix | Roost | Status |
| --- | --- | --- |
| LiveView | ``LivePage`` served by `live(path, page)`, over ESW's SSE stream and POST events, with keyed render diffs and `handleInfo` for broadcasts. Page state stays in the process that rendered it; `handleParams` and `esw-patch` keep state in the URL, but moving to another live page loads it; there are no live uploads and no Phoenix wire compatibility. See <doc:LivePages>. | Partial |
| Channels | ``Channel`` and ``ChannelRouter`` speak Phoenix's V2 protocol over WebSocket, so `phoenix.js` connects to them. See <doc:Channels>. | Works |
| `Phoenix.PubSub` | ``InMemoryPubSub`` within one process, ``ValkeyPubSub`` between servers. | Works |
| Presence | ``Presence`` sends `presence_state` and `presence_diff` in phoenix.js's format, but covers only each server's own sockets. | Partial |

### Services

| Phoenix | Roost | Status |
| --- | --- | --- |
| Oban | ``PostgresJobQueue``: jobs kept in PostgreSQL, retries with backoff, timeouts, and cron schedules. Priorities and delays with ``JobOptions``, but no queues with separate limits and no unique jobs. See <doc:BackgroundJobs>. | Partial |
| Swoosh | `conn.mailer` and ``RoostApp/mailer``: ``SMTPDelivery`` to any SMTP relay, a logger in development, and `TestApp.mailbox` in tests. Attachments, but no provider API adapters, though you can implement `MailDelivery`. See <doc:SendingEmail>. | Partial |

### Tooling

| Phoenix | Roost | Status |
| --- | --- | --- |
| `mix phx.new` | `roost new MyApp` (`--no-db`, `--no-esw`, `--tailwind`) | Works |
| `mix phx.server` | `roost server`, which also starts the development database. See <doc:CLIAndGenerators>. | Works |
| `mix phx.gen.html` | `roost gen resource Post title:string`, or `roost gen html` | Works |
| `mix phx.gen.json` | `roost gen resource Post title:string --json`, or `roost gen json`; `--both` writes both controllers | Works |
| `mix phx.gen.live` | `roost gen live Post title:string` | Works |
| `mix phx.gen.context` | `roost gen context` | Works |
| `mix phx.gen.schema` | `roost gen schema` | Works |
| `mix phx.gen.auth` | `roost gen auth`: registration, login, logout, email confirmation, password reset by email, and a settings page that changes the email or the password, with tests of the emailed flows. No "remember me" cookie or magic links. | Works |
| `mix phx.gen.release --docker` | `roost gen dockerfile`. See <doc:ConfigurationAndDeployment#Deploy-with-Docker> for what it lacks. | Partial |
| `mix phx.gen.channel`, `phx.gen.socket`, `phx.gen.presence`, `phx.gen.notifier`, `phx.gen.secret`, `phx.gen.cert`, `phx.gen.embedded` | None | None |
| `mix ecto.gen.migration` | `roost gen migration add_post_index` | Works |
| `mix ecto.create`, `ecto.drop` | `roost db create`, `roost db drop` | Works |
| `mix ecto.migrate`, `ecto.rollback` | `roost migrate`, `roost migrate down` (`--step N`, `--all`) | Works |
| `mix ecto.migrations` | `roost migrate status` | Works |
| `mix ecto.setup`, `ecto.reset` | `roost db setup`, `roost db reset`; seeds are `Seeds/<env>.sql`, run by `roost db seed` | Works |
| `mix ecto.dump`, `ecto.load` | None | None |
| `mix phx.routes` | `roost routes` | Works |
| `mix test` | `swift test` | Works |

### The development loop

| Phoenix | Roost | Status |
| --- | --- | --- |
| Code reloading | `roost server` rebuilds on save and restarts the app. Open HTML pages reload after the restart and stylesheets apply in place, but in-memory state, sessions in a memory store, and live page state are lost. Sessions in ``CookieSessionStore``, like Phoenix's cookie sessions, survive. A compiler error leaves the previous server running. | Partial |
| A fast first run | The first build compiles every dependency, including SwiftNIO and PostgreSQL's client, and takes minutes. Later builds compile only what changed. | None |
| IEx, `iex -S mix` | No interactive shell runs inside the app. Write a test with `TestApp`, or a context call in a test, to try code against the app. | None |
| Dev database | `roost db`, `roost migrate`, and `roost server` run PostgreSQL in a container; `DB_HOST` turns that off. | Works |
| LiveDashboard | None | None |

## See Also

- <doc:GettingStarted>
- <doc:CLIAndGenerators>
- <doc:ProjectStatus>
