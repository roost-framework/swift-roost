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

### Write a model through its context

Start with the context's `permitted` list and `changeset` function. The list
controls which fields clients can submit. The function holds the rules for
saving a record, including calls from outside HTTP.

```swift
struct BookmarksContext: Sendable {
    let repo: any Repo
    static let permitted = Permitted<Bookmark>(\.title, \.url, \.note, \.read)

    static func changeset(_ changes: Changes<Bookmark>, for record: Bookmark? = nil) throws -> ModelChangeset<Bookmark> {
        try changes.trimmingWhitespace().changeset(for: record)
            .validateRequired(\.title, \.url)
            .validateLength(\.title, max: 160)
            .validateLength(\.note, max: 2000)
    }

    func create(_ changes: Changes<Bookmark>) async throws -> Bookmark {
        try await repo.save(Self.changeset(changes))
    }

    func update(_ id: UUID, with changes: Changes<Bookmark>) async throws -> Bookmark {
        let record = try await repo.getOrFail(Bookmark.self, id: id)
        return try await repo.save(Self.changeset(changes, for: record))
    }
}
```

An HTML or JSON controller needs only these two lines to create a bookmark.

```swift
let changes = try conn.permit(BookmarksContext.permitted)
let bookmark = try await BookmarksContext(repo: conn.repo()).create(changes)
```

``Nexus/Connection/permit(_:decoder:)-(Permitted<Model>,_)`` decodes a
``Permitted`` list into typed ``Changes``. Fields outside the list, such as
`userId`, are ignored. JSON can use a property's Swift name or its declared
column alias, such as `display_name` for `@Column("display_name") var name`.

The context turns those values into a ``ModelChangeset``, Spectro's writable
changeset. Passing the loaded record selects an update and gives validators
access to stored fields. Only submitted changes are written. A nonempty edit
also touches `updatedAt` when the model declares that timestamp.

### Preview the same rules in a live form

```swift
let changes = try FormValues(values).decode(BookmarksContext.permitted)
try BookmarksContext.changeset(changes).requireValid()
```

Pass `for: record` on an edit. `requireValid()` checks local rules without
writing, preparing a transaction or querying PostgreSQL. Submit through
`create` or `update` even after a successful preview. See <doc:LivePages>.

Declare a database constraint on the same changeset when the database enforces
a rule. For example, a user changeset can include this call.

```swift
.uniqueConstraint(\.email, name: "users_email_key", message: "Email is already taken")
```

`save` runs the local checks and writes through Spectro with the changeset's
transaction hooks. Local failures and violations of named constraints become
``ValidationErrors``. The resource controller redisplays the form or returns
JSON with status 422. Unrelated database errors propagate.

### Choose what omission means

A complete form or JSON request may omit a field with a declared Swift
default such as `@Column var kind: String = "http"`. It keeps the stored
value on edit. With the development version of Spectro, `validateRequired`
also sees that default on creation. A submitted blank string still fails
presence, and length and format checks skip blank text.

For a field backed only by a PostgreSQL `DEFAULT`, use `permitted.partial`
on creation and leave the field out of `validateRequired`. The database
chooses the value after validation. If the user must make a real choice,
Spectro's `@Column(required: true) var role: Role?` can hold an unset draft.
Use `.validateRequired(\.role)` for immediate feedback and `NOT NULL` in SQL.

Without a declared default, an omitted optional field keeps its stored value in JSON and
becomes `nil` in a form. An unchecked checkbox sets a nonoptional Boolean to
`false`. Use ``Permitted/partial`` for an edit that displays only some fields.

```swift
let changes = try conn.permit(BookmarksContext.permitted.partial)
let bookmark = try await context.update(id, with: changes)
```

Now every omitted field stays unchanged in both formats. A required title can
come from the stored bookmark. Send an empty form value or JSON `null` to
clear an optional field. Send `false` explicitly to uncheck a Boolean in a
partial edit.

### Scope a context to its owner

For a reader's private bookmarks, keep the same `permitted` and `changeset`
and store a ``ScopedRepo`` in the context. Obtain the reader from the
authenticated session as in <doc:AuthenticationAndSessions>.

```swift
let bookmarks: ScopedRepo<Bookmark, UUID>

init(repo: any Repo, reader: ReaderScope) {
    bookmarks = repo.scoped(\Bookmark.userId, to: reader.userID)
}

func create(_ changes: Changes<Bookmark>) async throws -> Bookmark {
    try await bookmarks.save(Self.changeset(changes))
}

func update(_ id: UUID, with changes: Changes<Bookmark>) async throws -> Bookmark {
    let record = try await bookmarks.get(id)
    return try await bookmarks.save(Self.changeset(changes, for: record))
}
```

The scope supplies the owner on insert. An update loads the owner's record
for validation, then matches both its primary key and its owner in the SQL
write. If ownership changes between those steps, the previous owner gets a
404. An empty edit checks the scope again without touching timestamps.
`query()`, `get(_:)` and `delete(_:)` use the same owner.

Scoped `save` is available in Roost 4 with Spectro 4.2. See
<doc:BuildATodoApp#Verify-the-generated-release> for the complete check.
Existing projects can keep their generated contexts. To migrate, move the
model rules into `changeset`, route both writes through `save`, then use
`requireValid()` for previews.

### Validate input without a stored model

For login credentials, decode a struct with
``Nexus/Connection/permit(_:decoder:)-(T.Type,_)`` and use ``InputValidation``.

```swift
var input = InputValidation(data: credentials)
await input.validate(using: [.email("email") { $0.email }])
let valid = try input.requireValid()
```

The older ``Changeset`` name is an alias for this input validator.
Use ``ModelChangeset`` for model writes.

### Write a migration

``RoostMigrator`` delegates execution, status, and rollback to Spectro's
migration manager. It is not a separate migration engine.

An app's migrations are ``RoostApp/migrations``, a `MigrationRegistry` from
Spectro's `SpectroMigrations` module, which `import Roost` includes. As in
Rails, the directory is the list. Each migration is a Swift type in
`Sources/<App>/Migrations/`, in a file named after its ID, and the
`RoostMigrations` plugin lists those files as `.discovered`:

```swift
var migrations: MigrationRegistry? { .discovered }
```

`roost new` applies the plugin to the app's target in `Package.swift`:

```swift
plugins: [
    .plugin(name: "ESWBuildPlugin", package: "esw"),
    .plugin(name: "RoostMigrations", package: "swift-roost"),
]
```

Keep the `?`: a property of type `MigrationRegistry` doesn't implement the
requirement, and `App migrate` would run `Sources/Migrations/` instead.

`roost gen migration add_read_at_to_bookmarks` writes
`Migrations/1791704720_add_read_at_to_bookmarks.swift`, which declares
`struct AddReadAtToBookmarks: Migration` with that ID and an empty `change`.
Nothing else lists it: the next build does. Spectro refuses to plan an empty
migration, so `roost migrate` fails until you fill it in:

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
[Spectro's migration guide](https://github.com/roost-framework/Spectro/blob/4.2.0/docs/MIGRATIONS.md)
covers every operation.

With a registry, `App migrate` runs Spectro's migration command, and
`roost migrate up`, `down`, and `status` keep working. `App migrate plan`
prints the SQL of every migration without connecting to a database;
`plan --direction down` prints the rollbacks. `down` rolls back only the
newest migration unless you pass `--step`, or `--all` to roll back every one.
Spectro applies each migration transactionally and tracks its version in
`schema_migrations`.

### Name migration files after their IDs

Each time the target builds, the `RoostMigrations` plugin reads the files
directly in `Migrations/`:

- A file is named `<epoch seconds>_<snake_case name>.swift`, and its
  migration's `id` is that name without `.swift`. Spectro records each
  migration it applies by ID, so renaming a migration that a database has
  applied makes it a new one.
- It declares the type its name spells, in any capitalization:
  `1791704720_add_url_to_links.swift` declares `AddUrlToLinks` or
  `AddURLToLinks`.
- A file that isn't a migration, such as a helper, goes in a subdirectory of
  `Migrations/`, which the plugin doesn't read.
- The SQL files that `resources: [.copy("Migrations/SQL")]` bundles come
  first, as `SQLMigrations(bundle: .module, directory: "SQL")`. A
  `Migrations/SQL` directory with SQL files that the target doesn't bundle
  fails the build.

A file that breaks these rules fails the build with an error on its line:

```
Migrations/1791704723_add_notes.swift:4: error: AddNotes.id must be "1791704723_add_notes", the name of its file. Spectro records each migration it applies by ID, so the two can't differ.
```

Deleting a migration's file takes it out of the list. Xcode asks once to trust
the plugin, as it does for ESW's.

### List migrations by hand

An app created by roost-cli 3.10 or earlier lists its migrations in App.swift,
where the generators add theirs at a marker:

```swift
var migrations: MigrationRegistry? {
    MigrationRegistry {
        CreateBookmarks()
        AddReadAtToBookmarks()
        // roost:migrations
    }
}
```

That registry keeps working. To switch to `.discovered`, rename each file in
`Migrations/` after its migration's `id`, add the `RoostMigrations` plugin to
the target in `Package.swift`, and replace the registry with
`var migrations: MigrationRegistry? { .discovered }`. The build names any file
left to rename. A registry by hand still suits migrations that come from
another module or depend on a condition.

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
them again, and the generators then write Swift migrations after them. With
`.discovered`, the plugin lists the bundled SQL first by itself. The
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
