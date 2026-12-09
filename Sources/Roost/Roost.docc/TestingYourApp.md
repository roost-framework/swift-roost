# Testing your app

Exercise the same request pipeline without starting an HTTP listener.

## Overview

The `RoostTest` product provides `TestApp`, `TestBrowser`, response inspection,
transaction rollback helpers, and in-process channel and SSE tools.

Add the `RoostTest` product to the app's test target. Generated manifests already
do this. Import `Testing` and `RoostTest`, then your app module with `@testable`.

Start with the test in <doc:GettingStarted>. In the documentation navigator,
open **RoostTest** for the detailed guides:

- **Testing HTTP requests** covers request bodies, responses, links that no
  route serves, and owned resources.
- **Testing browser workflows** covers cookie jars, CSRF, redirects, and isolation.
- **Database test isolation** covers repository injection and rollback.
- **Testing jobs, mail, channels, and streams** covers signing a request in,
  `app.jobs` and `runJobsInline`, `app.mailbox`, `app.store`,
  `connectSocket` and `app.presence`, and `collectSSE`.

Tests that initialize an app-owned database client must await `app.shutdown()`
on success and failure. Injected repositories remain the caller's responsibility.
Use a test database for operations that begin their own transactions.

Each test app collects the mail its requests send through `conn.mailer` in
its own `mailbox`, whatever the app's ``RoostApp/mailer`` says, so tests
never send mail: `await app.mailbox.sentEmails`. See <doc:SendingEmail>.

Links and redirects are strings the compiler doesn't check. Add
`#expect(try await app.unroutedLinks(in: response) == [])` to a test to report
the links, form targets, and redirect in a response that no route serves.

Passing in-process tests proves handler and middleware behavior. It does not
verify the HTTP listener, browser JavaScript, actual WebSocket transport,
deployment packaging, or a production database connection. roost-cli's
acceptance runner, `scripts/check_generated_app.py` in the
[roost-cli](https://github.com/roost-framework/roost-cli) repository, covers
generated-app behavior over real HTTP and an owned local PostgreSQL database.
Run it from a roost-cli checkout, with `--framework` naming a Roost checkout to
test local framework changes.
