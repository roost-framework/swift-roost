# Spec: Documentation for a developer who knows Phoenix

**Status:** Approved
**Date:** 2026-12-09
**Depends on:** specs 28 to 32, whose features the new pages describe.

---

## 1. Goal

A developer who knows Phoenix can go from nothing to a deployed app with the
published documentation, and can tell at a glance what Roost has and lacks.

## 2. Changes, in order

### 2.1 The development database matches the CLI

roost-cli 3.0.1 starts PostgreSQL in a container by default, and an explicit
`DB_HOST` turns that off (`../roost-cli/Sources/RoostCLI/Utils/DevDatabase.swift`).
The documentation never mentions the container. It tells the reader to install
PostgreSQL and to `export DB_HOST=localhost`, which turns the container off
without saying so. The tutorial exports no `DB_HOST`, gets the container, and
then runs `swift test` against `localhost:5432`.

In `README.md` (steps 1 and 4), `Sources/Roost/Roost.docc/CLIAndGenerators.md`
and `guides/tutorial-todo-app.md`, make the container the default path:

- what `roost db setup` and `roost server` start, and the port they print;
- how `swift test` reaches that database;
- how to bring your own PostgreSQL with `DB_HOST` and the other `DB_*`
  variables;
- how to start over.

Read the CLI's sources for each statement.

### 2.2 `ComingFromPhoenix.md`

A new article in `Sources/Roost/Roost.docc/`, in the Topics of `Roost.md`. One
table per area, with three columns: the Phoenix concept, the Roost equivalent,
and its status (works, partial, none).

- HTTP: Endpoint, Router, Plug, Controller, verified routes.
- Data: contexts, Ecto schemas, changesets, `Repo.transaction`.
- Real time: LiveView, Channels, PubSub, Presence.
- Services: Oban, Swoosh.
- Tooling: each `mix phx.gen.*`, `mix ecto.*` and `mix phx.routes` beside its
  `roost` command.
- The development loop: a rebuild and a restart on save, not code reloading;
  the first build compiles the dependencies and takes minutes; there is no
  equivalent of IEx.

Take each status from `ProjectStatus.md` and the sources, and say plainly
where Roost has nothing.

### 2.3 A deployment walk-through

In `Sources/Roost/Roost.docc/ConfigurationAndDeployment.md`: build the image
with `roost gen dockerfile`; configure it; run `App migrate up` as a release
step; add a health check route and a Docker `HEALTHCHECK`; shut down on
SIGTERM, which `RoostApp.main()` already handles and nothing documents; end
TLS at a proxy or in `ServerConfig(tls:)`; scale out with sessions, PubSub and
the store on Valkey, and with affinity for live pages.

Document what the generated Dockerfile lacks. Changing the generator is not
part of this spec.

### 2.4 The testing guide

`Sources/Roost/Roost.docc/TestingYourApp.md` is a page of pointers, and no
article covers these parts of `RoostTest`: `app.jobs` and `runJobsInline`,
`app.store`, `app.presence`, `connectSocket` and `TestChannelSocket`,
`collectSSE`, `TestSession.signedIn`, `app.mailbox` (spec 31) and
`unroutedLinks` (spec 29). Cover them in the RoostTest catalog, and link to
them from `TestingYourApp.md`.

### 2.5 `RequestLifecycle.md`

A new article built from the pipeline AGENTS.md describes: services, session,
the app's plugs, the router, error rescue for each plug, and session
persistence before response hooks.

### 2.6 Smaller changes

- `README.md`: the Quickstart installs the CLI first and runs the example app
  last.
- `guides/tutorial-todo-app.md` becomes an article in the DocC catalog, so the
  published site has a tutorial.

## 3. Rules

- `python3 scripts/build_docs.py` runs with warnings as errors, so a broken
  symbol link fails it.
- A new article is added to the Topics of its module's landing page.
- Release version numbers are written in prose in several files; AGENTS.md
  lists them.
- A statement about the CLI or the framework is checked against the sources.

## 4. Out of scope

The website. roost-cli's own README and its Dockerfile template (spec 34).

## 5. Done when

`python3 scripts/build_docs.py` passes, and `python3 website/check.py` passes
if a file under `website/` changed.
