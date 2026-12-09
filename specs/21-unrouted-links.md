# Spec: Links a test can verify

**Status:** Approved
**Date:** 2026-12-09
**Depends on:** nothing

---

## 1. Goal

A route to an action that doesn't exist fails to compile, but a link or a
redirect to a path no route serves is a string nobody checks. Phoenix checks
them with `~p`. This spec gives a Roost app a check it can add to a test in one
line.

## 2. Why not at compile time

The route table exists only once `routes` has been evaluated, at run time.
A macro sees only its own syntax, and a build plugin can't run the target it
builds. A Nexus `Route` holds a method, a path and an opaque handler, and
`scope` rebuilds each route from those three, so a route can't carry its
controller and action either. Most links in a template are also plain text,
such as `href="/bookmarks"`, which never pass through Swift.

## 3. API

```swift
extension TestApp {
    /// The local links, form targets and redirect in `response` that no route
    /// serves for their method, as "METHOD /path". Empty when all resolve.
    public func unroutedLinks(in response: TestResponse) async throws -> [String]
}
```

In an app's test:

```swift
let queue = try await browser.get("/bookmarks")
#expect(try await app.unroutedLinks(in: queue) == [])
```

It returns strings so that `RoostTest` doesn't import Testing.

## 4. Behavior

It collects, from the response:

- `href` of `<a>` elements, as GET;
- `action` of `<form>` elements, with the form's method, or the hidden
  `_method` field's value when the form has one;
- the `Location` header, as GET.

It keeps targets that start with `/` but not `//`, drops the query and the
fragment, and decodes `&amp;`. Links to other sites, `#anchor` and `mailto:`
are skipped.

Each target is matched by a `Router` built from the app's routes with stub
handlers, so Roost doesn't copy Nexus's internal path matching. A GET that no
route matches then goes once through the app's real pipeline, so a file that
`roost_staticFiles()` serves counts as routed. It counts as routed only when
that answer has a 2xx status: an app-level plug that halts before the router,
such as a `requireAuth()` in `plugs` that redirects to the login page, would
otherwise answer every misspelled link with a 302 and hide it. A path served
only for another method is reported.

ESW always quotes attributes with `"`, so scanning the HTML with patterns is
enough. Don't add an HTML parser.

## 5. Files

- `Sources/RoostTest/TestApp.swift`: keep the app's routes at init.
- New `Sources/RoostTest/UnroutedLinks.swift`.
- New `Tests/RoostTests/UnroutedLinksTests.swift`: a routed link, a link with
  `:id`, a misspelled path, a right path with the wrong method, a `_method`
  form, a `Location` header, a static file, and the skipped kinds.
- `examples/Roost/Tests`: check the reading queue page and the redirect after
  a bookmark is created.
- `Sources/RoostTest/RoostTest.docc/TestingHTTP.md`: a section. Mention it in
  `Sources/Roost/Roost.docc/TestingYourApp.md`.
- `CHANGELOG.md`: a line under Unreleased. No Upgrade note.

## 6. Out of scope

An opt-in mode where `TestBrowser` checks every response. URLs built in
JavaScript. Pages the tests never fetch.

## 7. Done when

`swift build` prints no warnings, `swift test` passes, and
`python3 scripts/build_docs.py` passes.
