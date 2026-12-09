# Spec: Fixes before 2.6

**Status:** Approved
**Date:** 2026-12-09
**Depends on:** nothing

---

## 1. Goal

Four corrections found while comparing Roost with Phoenix. Each is small, and
none waits on another spec.

## 2. `@Resource` redirects to routes the app doesn't serve

`ResourceController._create` and `_update` redirect to the record's page, and
`_delete` redirects to the list
(`Sources/Roost/Controllers/ResourceController.swift`, lines 230, 257, 268).
`resources("/comments", CommentController.self, only: [.create, .delete])`,
which is the example in `resources`' own documentation, routes neither target.
The browser follows the redirect to a 404 or a 405. The code is unreleased.

**Fix (revised).** A first version stopped the app at startup when
`resources(...)` routed a conventional `create` or `update` without `show`, or
a conventional `delete` without `index`, reading a list of conventional actions
that `@Resource` generated. It was dropped: `resources` sees only its own
routes, so it stopped a correct app whose redirect target another declaration
serves, such as `live("/bookmarks", BookmarksLive())` beside
`resources("/bookmarks", BookmarkController.self, except: [.index])` in spec 32.
Stopping a correct app is worse than the 405 it prevented.

Instead, `resources`' documentation and `Controllers.md` state the
requirement: a conventional `create` and `update` redirect to the record's
page and `delete` to the list, so some route must serve those paths. An app
checks it in a test with `unroutedLinks(in:)` (spec 29) on the response of the
write.

**Tests.** A `@Resource` routed with `only: [.create, .delete]`: a POST that
creates a record, and `unroutedLinks(in:)` on its response reporting the
`Location`.

## 3. `pluralize("Bus")` returns `Bi`

In `Sources/RoostMacros/ControllerMacros.swift`, a word that ends in `us`
loses it for `i`. Such words take `es` instead: `Bus` gives `Buses` and
`Campus` gives `Campuses`. A plural stays as it is: `Buses` gives `Buses`.

Add one word list to `Tests/RoostMacrosTests/ControllerMacroTests.swift` that
covers regular and irregular words, words in `us`, `is`, `y` and `f`, words
that are already plural, and multi-word names such as `BlogPost`. roost-cli's
copy of `pluralize` changes the same way under spec 34 and tests the same
list, so update the comment above the function to say the list is shared.

## 4. Statements the sources contradict

Check each against the sources before changing it.

- `Sources/Roost/Roost.docc/ConfigurationAndDeployment.md`, line 73, says the
  generated Dockerfile resolves Roost 2.0.1. roost-cli pins the version in
  `RoostCLI.frameworkVersion`, which is 2.5.0.
- `Sources/Roost/Roost.docc/TestingYourApp.md`, lines 26 to 28, calls
  `scripts/check_generated_app.py` a local script. It is in roost-cli; AGENTS.md
  has the command.
- `Sources/Roost/Roost.docc/GettingStarted.md`, lines 93 to 105, replaces
  `App.swift` with a version that drops the `// roost:plugs` and
  `// roost:routes` markers. The generators the article suggests next then fail
  with `MissingMarker`. Show an edit that keeps the markers.
- `README.md`, lines 451 to 456, shows a test without `await app.shutdown()`
  whose assertion differs from the test roost-cli generates
  (`../roost-cli/Sources/RoostCLI/Templates/ProjectTemplates.swift`).

## 5. Live pages behind several servers

`LivePages.md` says a deployment with several processes needs affinity for
live requests, but not what to key it on, and `ConfigurationAndDeployment.md`
doesn't mention live pages.

What happens today, from the code: a live page's instance lives only in the
process that rendered it. A stream request that reaches another server, or a
restarted one, gets a 204, and an event gets a 404. The page enters the
`expired` state and the event does not run. Without affinity, the first stream
request of a page misses on every server but one.

**Change.** Replace the paragraph around line 183 of `LivePages.md` with a
section, "Run several servers", that says:

- State and retry history stay in the process that rendered the page. Sharing
  sessions through Valkey does not share live state.
- The load balancer must send a browser's page request and its live requests
  under the route's `path` to one server. Use a cookie the load balancer sets
  itself. Don't hash `_roost_session`: a new visitor's first page sets it in
  that same response, and `renewSessionID()` changes it. Hashing the client
  address breaks behind NAT and mobile networks.
- A deploy or a restart expires every open page. Show how to offer a reload by
  listening for `esw:status` with the `expired` state.

Give a vendor's configuration only if it is checked against that vendor's
documentation; otherwise state the requirement alone.

Add one sentence to the scaling part of `ConfigurationAndDeployment.md` that
links to the section.

**Test.** In `Tests/RoostTests/LiveRouteTests.swift`, render on one
`LiveRoute`, then send the same session's stream and event requests to a
second `LiveRoute` that stands in for another server. Expect 204 and 404, and
the handler never runs.

## 6. Out of scope

The development database's documentation and new articles (spec 33).
roost-cli (spec 34). Mounting a page again after a restart, which needs a
signed context token and an instance epoch in ESW's protocol.

## 7. Done when

`swift build` prints no warnings, `swift test` passes,
`python3 scripts/build_docs.py` passes, and `CHANGELOG.md` lists the changes
under Unreleased.
