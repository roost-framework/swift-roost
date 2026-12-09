# Spec: Generators that meet the framework (roost-cli)

**Status:** Approved
**Date:** 2026-12-09
**Depends on:** specs 20 and 23, released in the framework version the CLI pins.

---

This spec changes the roost-cli repository. It is kept here with the specs it
depends on.

## 1. Goal

What `roost` generates uses the framework's current API: a generated resource
works with `@Resource`, and generated authentication can reset a password.

## 2. Resources

### What exists

The views and the names already meet. roost-cli emits
`TodosIndexView(todos:)`, `TodoShowView(todo:)`, `TodoNewView(values:errors:)`
and `TodoEditView(todo:values:errors:)`, which are the calls `@Resource`
writes, and it names the context `TodosContext`, which the macro expects.

Only the context's shape differs
(`Sources/RoostCLI/Templates/GeneratorTemplates.swift`): it has
`listTodos(scopeId:)` and `getTodo(id:scopeId:)`, a `CreateTodoInput` with a
string-keyed changeset, and an update that takes a dictionary. It has no
`init(_ conn:)`, no `permitted` and no `Changes`. The JSON controller, the
live page (`LiveTemplates.swift`) and the generated tests use it, so they move
with it. The framework needs no new API.

### What the generator emits

A controller that writes all seven actions inside a `@Resource` struct. A
declared method replaces its convention, so the code is visible and the
developer owns it, as with Phoenix's generators, and the compiler checks it.
Deleting a method that matches the convention restores the convention; writing
one that differs replaces it. `--bare` emits `@Resource struct TodoController {}`.

```swift
@Resource
struct TodoController {
    static let plugs: [ActionPlug<Action>] = [.plug(requireAuth())]

    func index() async throws -> Connection {
        try await conn.render(TodosIndexView(todos: context.list()), title: "Todos")
    }
    func create() async throws -> Connection {
        do {
            let todo = try await context.create(conn.permit(Context.permitted))
            return conn.putFlash(.info, "Todo created").redirect(to: "/todos/\(todo.id)")
        } catch let errors as ValidationErrors {
            return try conn.render(TodoNewView(values: conn.bodyParams, errors: errors),
                                   title: "New todo", status: .unprocessableContent)
        }
    }
    // show, new, edit, update and delete follow.
}

struct TodosContext: ResourceContext {
    static let permitted = Permitted<Todo>(\.title, \.done)
    let todos: ScopedRepo<Todo, UUID>

    init(repo: any Repo, userID: UUID) { todos = repo.scoped(\Todo.userId, to: userID) }
    init(_ conn: Connection) throws { /* the signed-in user, or a 401 */ }

    func list() async throws -> [Todo] { try await todos.query().orderBy(\.createdAt, .asc).all() }
    func get(_ id: UUID) async throws -> Todo { try await todos.get(id) }
    func create(_ changes: Changes<Todo>) async throws -> Todo { try await todos.insert(Self.validate(changes)) }
    func update(_ id: UUID, with changes: Changes<Todo>) async throws -> Todo { try await todos.update(id, Self.validate(changes)) }
    func delete(_ id: UUID) async throws { try await todos.delete(id) }

    /// Shared with the live page's "validate" event.
    static func validate(_ changes: Changes<Todo>) async throws -> Changes<Todo> {
        try await changes.validated(using: [.required(\.title)])
    }
}
```

- An unscoped resource holds `let repo: any Repo`. Its `create` applies the
  changes to a new record with `Changes.apply(to:)` and inserts it. Don't add
  `Repo.insert(_: Changes<T>)` for it.
- The JSON controller stays a plain `Controller` and calls the same context.
- The live page decodes with `FormValues(values).decode(TodosContext.permitted)`
  and validates with `TodosContext.validate`.
- `CreateTodoInput`, `ControllerScope.helper` and the `currentUserID` helper go.
- Titles come from a copy of the framework's `humanize`, so `BlogPost` reads
  "Blog post" in both.

### `pluralize`

Apply the change of spec 20, section 3, to `FieldParser.swift`, and test the
same word list as `Tests/RoostMacrosTests/ControllerMacroTests.swift`. The two
copies stay copies.

## 3. Password reset

`gen.auth` emits registration, login and logout only
(`Sources/RoostCLI/Templates/AuthTemplates.swift`). The `user_tokens` table it
creates already has `context`, `sent_to` and `created_at`, so a reset needs no
migration.

Add a notifier, a `ResetPasswordController`, two views, the context's
functions and the routes:

```swift
// create: the same answer whether or not the account exists
if let user = try await accounts.user(email: form.email) {
    let token = try await accounts.createToken(for: user, context: "reset_password")
    try await UserNotifier(mailer: conn.mailer).deliverResetInstructions(
        to: user, url: Roost.url("/auth/reset/\(token)"))
}
return conn.putFlash(.info, "If that email exists, a reset link is on its way")
    .redirect(to: "/auth/login")
```

- The token is stored hashed, records the address it was sent to, and expires
  after one hour.
- `update` checks the token, sets the password, and deletes every token of the
  user, sessions included.
- The mail is sent in the request, as `phx.gen.auth` does.
- The notifier writes the sender's address in the generated code. There is no
  `ROOST_MAIL_FROM`.

The generated test reads the link from `app.mailbox`.

## 4. Smaller changes

- The generated `Package.swift` asks for ESW `from: "1.7.0"`, which the
  framework's Troubleshooting article already requires.
- `RoostCLI.frameworkVersion` rises to the release that carries specs 20 and 23.

## 5. Tests and the acceptance check

- `GeneratorContractTests.swift`: the HTML controller contains `@Resource` and
  seven methods; `--bare` emits an empty struct; the context conforms to
  `ResourceContext` and has no `Input` type.
- `scripts/check_generated_app.py`: generate one resource with `--bare` and an
  irregular or multi-word name, such as `Category` or `BlogPost`, so that a
  difference between the two copies of `pluralize` or `humanize` fails to
  compile. Add the flow: forgot password, mailbox, reset, log in. Keep the
  existing flows.

## 6. Changelog

roost-cli's next minor release, with an **Upgrade** note: an existing app keeps
its contexts, which still compile; to adopt `@Resource`, rewrite the context
to the new shape.

In swift-roost, `Controllers.md` and the Unreleased section of `CHANGELOG.md`
stop saying that generated contexts don't conform, and `Controllers.md` gains
a passage on leaving a convention: delete or write a method, and use
`resources(..., only:)` to remove a route.

## 7. Out of scope

A migrate entrypoint, a `HEALTHCHECK` and the resource bundle in the generated
Dockerfile. Generated forms that use `<.input>`. A package shared by the two
repositories for `pluralize`.

## 8. Done when

roost-cli's tests pass, and
`python3 scripts/check_generated_app.py --framework ../swift-roost --release`
passes.
