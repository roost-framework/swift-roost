# Data, contexts, and migrations

Use Spectro repositories for domain operations and Spectro migrations for schema changes.

## Overview

Configure a database on ``RoostApp``:

```swift
let database: Database? = Database.postgres(database: "reading_room")
```

By default, that becomes `reading_room_dev` in development,
`reading_room_test` in tests, and `reading_room` in production. Set `DB_NAME`
explicitly for deployment. Tests accept overrides through `ROOST_TEST_DB_NAME`
or `ROOST_TEST_DATABASE_URL`. See <doc:ConfigurationAndDeployment> for the full
configuration precedence.

### Give contexts a repository

Generated contexts store `any Repo`. Request handlers obtain it with
`conn.repo()`, which honors a repository injected by the test harness before
falling back to the application's Spectro client.

`conn.spectro` accesses the application's concrete client. Prefer `conn.repo()`
in contexts and routes that should support transaction-owned repositories in
tests. A database must be configured, or a repository injected, before calling
these helpers.

### Scope a context to its owner

A ``ScopedRepo`` limits a repository to the records one owner holds. Build it
once, when the context is created, and every method of the context inherits the
ownership rule:

```swift
struct BookmarksContext: Sendable {
    let bookmarks: ScopedRepo<Bookmark, UUID>

    init(repo: any Repo, reader: ReaderScope) {
        bookmarks = repo.scoped(\Bookmark.userId, to: reader.userID)
    }

    func listBookmarks() async throws -> [Bookmark] {
        try await bookmarks.query().orderBy(\.createdAt, .asc).all()
    }

    func updateBookmark(id: UUID, with changes: Changes<Bookmark>) async throws -> Bookmark {
        try await bookmarks.update(id, Bookmark.validate(changes))
    }

    func deleteBookmark(id: UUID) async throws {
        try await bookmarks.delete(id)
    }
}
```

This snippet assumes the `Bookmark` generated in <doc:CLIAndGenerators> and the
`ReaderScope` from <doc:AuthenticationAndSessions>. `query()` and `get(_:)` only
return the owner's records. `update(_:_:)` and `delete(_:)` match the primary
key and the owner in one SQL statement, so a method doesn't read a record
before changing it. Another owner's record and a missing one are both a 404.
`insert(_:)` sets the owner itself, so a request can't choose it.

Contexts that pass the owner to each method and keep the ownership predicate
in every query, as roost-cli generates them, still work; a scoped repository
removes the need to repeat it.

### Write typed changes

``Changes`` holds the values to write to a model, each named by a key path, so
the compiler checks the property name and the value's type:

```swift
let changes = Changes<Bookmark>().setting(\.read, to: true)
try await repo.update(Bookmark.self, id: id, changes)
```

Writes through ``Changes`` set an `updatedAt` timestamp to the current time
unless the changes set it themselves. Empty changes write nothing. Spectro's `update(_:id:changes:)` takes a
dictionary keyed by property name instead; a misspelled key fails only when the
query runs.

### Permit and validate at the domain boundary

Declare the fields a request may set once, as a ``Permitted`` value, and decode
them from both HTML forms and JSON bodies with
``Nexus/Connection/permit(_:decoder:)-(Permitted<Model>,_)``:

```swift
extension Bookmark {
    static let editable = Permitted<Bookmark>(\.title, \.url, \.note, \.read)

    static func validate(_ changes: Changes<Bookmark>) async throws -> Changes<Bookmark> {
        try await changes.trimmingWhitespace().validated(using: [
            .required(\.title),
            .length(\.title, max: 160),
            .length(\.note, max: 2000),
        ])
    }
}

// In a controller action:
let bookmark = try await context.createBookmark(conn.permit(Bookmark.editable))
```

Each field decodes as its property's type. Fields the list leaves out, such as
`userId`, are ignored. A JSON body may also name a field the way `@Schema`
encodes it, including an explicit alias such as `@Column("display_name") var name`.
A client can therefore send back the same field names it read. By default, an
omitted optional field keeps its stored value in JSON and becomes `nil` in a
form. An unchecked checkbox in a full form sets a nonoptional Boolean to `false`.

For an edit that shows only some of the fields, use ``Permitted/partial``.
In both forms and JSON, omitted fields stay out of the changes. When you
validate against the record, a required title can come from the stored bookmark.

```swift
let edits = try conn.permit(Bookmark.editable.partial)
let write = try edits.changeset(for: bookmark).validateRequired(\.title)
```

Send an empty form value or JSON `null` to clear an optional field. Send
`false` explicitly to uncheck a Boolean in a partial edit. Browsers omit
unchecked checkboxes, so use the full list for a standard checkbox form.

The key path rules of ``ValidatorRule`` name each field
after the schema property, and ``ValidationErrors`` uses that name, which is
also the form field's name. A rule checks only the fields the changes set,
except `required`, which treats a missing field as blank. The other rules skip
a blank string, as Ecto casts `""` to `nil`, so a field left empty shows only
"can't be blank", not a format error under it as well. Adding a column then
means changing the schema, the permitted list, and any rule for the field.

When the database enforces a business rule, turn the decoded edits into a
``ModelChangeset``. It is Spectro's writable changeset, so key-path validators,
named constraints and transaction hooks travel with the write. For example, a
registration context can declare the unique index that owns the email rule:

```swift
let write = try changes.changeset()
    .validateRequired(\.email)
    .uniqueConstraint(\.email, name: "users_email_key", message: "Email is already taken")
let user = try await repo.save(write)
```

Pass a loaded record to `changes.changeset(for: user)` for an update. A missing
optional JSON key leaves its column alone. An explicit `null` clears it.
`repo.save` reports local validation failures and violations of declared
constraints as ``ValidationErrors``. The resource controller can then redisplay
the submitted fields or return a 422 to a JSON client. PostgreSQL errors for
unrelated constraints propagate. Keep owner-scoped writes on ``ScopedRepo``
so the database still matches both the owner and the ID in the write.

For a separate input such as login credentials, decode its struct with
``Nexus/Connection/permit(_:decoder:)-(T.Type,_)`` and check its fields with
``InputValidation``. Existing code can use its original name, ``Changeset``.

```swift
var input = InputValidation(data: credentials)
await input.validate(using: [.email("email") { $0.email }])
let valid = try input.requireValid()
```

Normalize input deliberately before validation. Never accept an ownership field
from the submitted body in place of the authenticated identity.

### Write a migration

``RoostMigrator`` delegates execution, status, and rollback to Spectro's
migration manager. It is not a separate migration engine.

A new app lists its migrations in ``RoostApp/migrations``, a
`MigrationRegistry` from Spectro's `SpectroMigrations` module, which
`import Roost` includes. Each migration is a Swift type in
`Sources/<App>/Migrations/`, and `roost new` leaves a marker in the registry
where the generators add theirs:

```swift
var migrations: MigrationRegistry? {
    MigrationRegistry {
        CreateBookmarks()
        AddReadAtToBookmarks()
        // roost:migrations
    }
}
```

Keep the `?`: a property of type `MigrationRegistry` doesn't implement the
requirement, and `App migrate` would run `Sources/Migrations/` instead.

`roost gen migration add_read_at_to_bookmarks` writes
`struct AddReadAtToBookmarks: Migration` with its ID and an empty `change`,
and adds it to the registry. Spectro refuses to plan an empty migration, so
`roost migrate` fails until you fill it in:

```swift
struct AddReadAtToBookmarks: Migration {
    static let id = "1791704720_add_read_at_to_bookmarks"

    var change: MigrationPlan {
        AlterTable("bookmarks") { table in
            table.add("read_at", .timestamptz)
        }
        CreateIndex("bookmarks_user_id_read_at_index", on: "bookmarks", columns: ["user_id", "read_at"])
    }
}
```

The generators that create a table, such as `gen resource`, write its
migration the same way, with `CreateTable` and `CreateIndex`. Spectro derives
the rollback: this one drops the index, then the column. Use `Reversible` for
a change it can't invert, `SQL(up:down:)` for anything outside the typed
operations, and `Irreversible` for a change that loses data.
[Spectro's migration guide](https://github.com/roost-framework/Spectro/blob/4.1.0/docs/MIGRATIONS.md)
covers every operation.

With a registry, `App migrate` runs Spectro's migration command, and
`roost migrate up`, `down`, and `status` keep working. `App migrate plan`
prints the SQL of every migration without connecting to a database;
`plan --direction down` prints the rollbacks. `down` rolls back only the
newest migration unless you pass `--step`, or `--all` to roll back every one.
Spectro applies each migration transactionally and tracks its version in
`schema_migrations`.

### Keep SQL migrations

An app without a registry, such as one created by roost-cli 3.4 or earlier,
keeps SQL files in `Sources/Migrations/`, and `roost gen migration` writes SQL
there. The CLI generates ordered filenames so referenced tables are created
before their dependents. Each file has an up and a down section:

```sql
-- migrate:up
CREATE TABLE "reading_tags" (
    "id" UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    "name" TEXT NOT NULL
);

-- migrate:down
DROP TABLE "reading_tags";
```

To move such an app to a registry, move the SQL files into the app target,
unchanged, bundle them with `resources: [.copy("Migrations/SQL")]` in
`Package.swift`, and list them first:

```swift
var migrations: MigrationRegistry? {
    MigrationRegistry {
        SQLMigrations(bundle: .module, directory: "SQL")
        // roost:migrations
    }
}
```

Their IDs stay the same, so a database that already applied them doesn't run
them again, and the generators then write Swift migrations after them. The
reading-list example keeps its SQL history this way.

### Run against the app's configuration

From the generated app root:

```sh
roost migrate up
roost migrate status
ROOST_ENV=test roost migrate up
```

The CLI invokes the app's migration command, so the CLI and server use the same
database configuration. Create the development and test databases first with
`roost db create`, or create, migrate, and seed them with `roost db setup`.
Starting a server does not apply migrations automatically.

For a disposable development database, `roost migrate down` rolls back
the latest migration; `--step 2` rolls back the two newest, and `--all` every
one. It executes each file's down section, which may remove data; inspect that
SQL before using it.

### Run the release binary

A compiled application also accepts the migration command:

```sh
ROOST_ENV=prod DB_NAME=reading_room .build/release/ReadingRoom migrate up
```

Supply the target database credentials in the environment. An app with a
registry reads its SQL from its resource bundle: ship the
`<Package>_<Target>.resources` directory (`.bundle` on macOS) from
`.build/release` beside the executable. Without a registry, run from the
application directory, or ship `Sources/Migrations/` beside the executable.
See <doc:ConfigurationAndDeployment> and <doc:TestingYourApp>.
