# Database test isolation

Give each workflow clear ownership of its database client and transaction.

## Overview

Generated apps select the test environment inside ``TestApp``. With no explicit
`DB_NAME`, a configured base database name receives `_test`. An explicit
`DB_NAME` overrides that suffix, so verify it before running database tests.

Create the test database once, with `ROOST_ENV=test roost db setup`, before
exercising persistence. ``withTestDatabase(_:_:)`` applies the migrations added
since.

### Run a test in the app's test database

``withTestDatabase(_:_:)`` reads the app's database configuration as in the
test environment, opens a client, runs the body in a transaction, rolls it
back, and closes the client:

```swift
try await withTestDatabase(ReadingRoom.self) { repo in
    let app = try await TestApp(ReadingRoom.self, repository: repo)
    let context = BookmarksContext(repo: repo)
    // Call context operations and request handlers, and assert their results.
    _ = context
    await app.shutdown()
}
```

Because it selects the test environment itself, a `swift test` run without
`ROOST_ENV=test` still opens the `_test` database, not the development one.

The first call in a test process applies the app's pending migrations to that
database, as `App migrate up` would, like the `ecto.migrate` that Phoenix's
`test` alias runs before `mix test`. A new migration then needs nothing more
than `swift test`. When they can't be applied, such as when the database
doesn't exist, every test that calls it fails with PostgreSQL's message and
the command that sets the database up.

The transaction is Spectro's sandbox. Each statement runs in a savepoint of
its own, so a statement the database refuses, such as an insert that breaks a
constraint, doesn't end the test's transaction: assert the error and carry on.

### Inject one transaction repository

``withTestRollback(repository:_:)`` opens a transaction on a repository the
test owns, runs the body, and rolls back its writes even when the body
succeeds. It propagates a real test or database error after rollback. Use it
when the test also reads the database after the rollback. Inside it, a
statement the database refuses ends the transaction, so assert that one last.

For an existing `repository` and generated `ReadingRoom` application:

```swift
try await withTestRollback(repository: repository) { transaction in
    let app = try await TestApp(ReadingRoom.self, repository: transaction)
    let context = BookmarksContext(repo: transaction)
    // Call context operations and request handlers using this same transaction.
    // Assert their results before the closure returns.
    _ = context
    await app.shutdown()
}
```

The important property is shared ownership: contexts and the HTTP pipeline use
the same repository. `TestApp` skips creating its own database client when a
repository is injected. Route handlers using `conn.repo()` honor that injection;
handlers reaching directly for `conn.spectro` require an app-owned client.
Jobs have no client either: their `context.spectro` is `nil`. A job that reads
through `context.repo()` gets the injected repository, so it sees the test's
rows and its writes roll back with them.

The caller still owns the injected repository and its underlying client.
The harness does not shut them down.

### Flows that start their own transaction

Registration and other operations that start their own transaction run inside
`withTestRollback` too. Their transaction is a savepoint of the test's: it rolls
back with the test, and one that fails rolls back alone, leaving the test's
transaction usable. Statements through any other repository of the same client
join the test's transaction as well.

A test that needs committed data uses an independently owned test database. The
local reading-list example's `./check` helper creates one, applies migrations,
runs tests, and removes that owned database afterward. The generated-app
acceptance script uses a similar ownership boundary.

### Close an app-owned client

When the harness creates a client from the app's database configuration, await
`app.shutdown()` after the test and in its error path. See <doc:TestingHTTP> for
the complete cleanup pattern.

Keep separate tests from sharing mutable database state accidentally.
Serialization alone does not restore a database; use rollback or owned
disposable databases according to the workflow's transaction behavior.
