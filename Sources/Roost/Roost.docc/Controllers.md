# Controllers

Group request handlers into controllers, route to their actions by name, and
decode only the parameters each action accepts.

## Overview

A controller is a Swift type whose actions handle requests, like a controller in
Phoenix or Rails. Routes name a controller and an action instead of holding a
closure, so the router reads as a table of the app's endpoints:

```swift
@RouteBuilder var routes: [Route] {
    GET("/", PageController.self, .home)
    resources("/recipes", RecipeController.self)
    POST("/recipes/:id/publish", RecipeController.self, .publish)
}
```

The compiler checks the names. A route can only name an action the controller
declares, and a controller must provide a function for every action it declares.
Each request records the controller and action that handled it, so request logs
and traces name the action.

### Write a controller

Mark a struct with ``Controller()``. Each of its methods that takes nothing
and returns a `Connection` is an action, named after the method, and reads the
request from `conn`:

```swift
import Roost

@Controller
struct PageController {
    func home() throws -> Connection {
        try conn.render(HomeView(), title: "Welcome")
    }

    func about() throws -> Connection {
        try conn.render(AboutView(), title: "About")
    }

    private func helper() { ... }  // private methods aren't actions
}
```

Roost makes the struct for each request, so it holds no stored properties or
initializer of its own. The macro writes the `Action` enum that routes and
controller plugs name, such as `.home`, so a route to a method that doesn't
exist fails to compile. It reads the struct's body, so declare actions there,
outside `#if`, rather than in an extension.

In a module that isolates its code to the main actor by default, the actions
run on the main actor, and routes reach them from any isolation. Declare the
app `nonisolated struct`, and mark a controller's `static let plugs` and
`static let flash` `nonisolated`.

### Serve a resource by convention

A controller for a resource's seven REST actions can be empty. Mark it with
``Resource()`` and name it after the resource:

```swift
@Resource
struct RecipeController {}

resources("/recipes", RecipeController.self)
```

`RecipeController` reads and writes through `RecipesContext`, and renders the
views roost-cli generates: `RecipesIndexView(recipes:)`,
`RecipeShowView(recipe:)`, `RecipeNewView(values:errors:)`, and
`RecipeEditView(recipe:values:errors:)`. The context conforms to
``ResourceContext``, as the contexts roost-cli 3.1 generates do:

```swift
struct RecipesContext: ResourceContext {
    static let permitted = Permitted<Recipe>(\.title, \.servings)
    let recipes: ScopedRepo<Recipe, UUID>

    init(_ conn: Connection) async throws {
        recipes = try conn.repo().scoped(\Recipe.userId, to: conn.requireScope(CookScope.self).userID)
    }

    func list() async throws -> [Recipe] { try await recipes.query().all() }
    func get(_ id: UUID) async throws -> Recipe { try await recipes.get(id) }
    static func changeset(_ changes: Changes<Recipe>, for record: Recipe? = nil) throws -> ModelChangeset<Recipe> {
        try changes.changeset(for: record).validateRequired(\.title)
    }
    func create(_ changes: Changes<Recipe>) async throws -> Recipe {
        try await recipes.save(Self.changeset(changes))
    }
    func update(_ id: UUID, with changes: Changes<Recipe>) async throws -> Recipe {
        let record = try await get(id)
        return try await recipes.save(Self.changeset(changes, for: record))
    }
    func delete(_ id: UUID) async throws { try await recipes.delete(id) }
}
```

To keep the domain independent of HTTP, make `RecipesContext` conform to
``ResourceOperations`` with the same methods and the stored property
`let recipes: ScopedRepo<Recipe, UUID>`. Remove `init(_ conn:)` so Swift can
synthesize `init(recipes:)`. Build the scope in the controller instead.

```swift
@Resource
struct RecipeController {
    static func makeContext(_ conn: Connection) async throws -> RecipesContext {
        let cook = try conn.requireScope(CookScope.self)
        return RecipesContext(recipes: conn.repo().scoped(\Recipe.userId, to: cook.userID))
    }
}
```

Both the default REST actions and `try await context` use this factory.
A job can create the same context from its own repository and owner ID.
Roost maps `SpectroError.notFound` to 404 and
`SpectroError.connectionPoolExhausted` to 503. Use ``HTTPError`` for failures
that originate in the controller.

`create` and `update` decode the context's ``ResourceOperations/permitted``
fields. When the context throws ``ValidationErrors``, they render the form
again with what was submitted and the errors, as a 422, and otherwise
redirect with a flash. `delete` redirects to the list. Records are named by
`UUID` keys unless the context declares another ``ResourceOperations/ID``, such as
`typealias ID = Int`.

Redirects are built from the request's path, so the controller works under any
``scope(_:plugs:_:)``: `create` redirects to the path it was posted to followed
by the new record's key, and `update` and `delete` to the path up to the
record's key and up to the list. Under Nexus's `forward(_:to:)`, which removes
its prefix from the path, they lack the prefix.

Some route must serve those pages: a controller routed with
`only: [.create, .delete]` redirects to a record page and a list that answer
404 or 405 unless another declaration serves them, such as a live page at the
list's path. Write the action yourself to redirect elsewhere, and check the
redirects in a test with `unroutedLinks(in:)` on the response of each write:

```swift
let created = try await browser.post("/comments", form: ["body": "Nice"])
#expect(try await app.unroutedLinks(in: created) == [])
```

Write a method to replace a convention, or to add an action. Inside it, `id` is
the `:id` path parameter and `context` is the request's context:

```swift
@Resource
struct RecipeController {
    static let flash = ResourceFlash(created: "Recipe saved", updated: "Recipe saved", deleted: "Recipe removed")
    static let plugs: [ActionPlug<Action>] = [.plug(requireAuth(), except: [.index, .show])]

    func publish() async throws -> Connection {
        try await context.publish(id)
        return conn.putFlash(.info, "Published").redirect(to: "/recipes/\(try id)")
    }
}

POST("/recipes/:id/publish", RecipeController.self, .publish)
```

roost-cli 3.1 writes the seven actions out in the controller it generates, each
as its convention would run it, so the code is there to read and change, like
the controllers Phoenix generates. Change a method to leave its convention, and
delete it to go back to the convention. Deleting a method doesn't remove its
route, because the convention takes its place: pass `only:` or `except:` to
``resources(_:_:only:except:)`` to remove a route. `roost gen html --bare`
writes no action and leaves all seven to the conventions.

A view that conforms to ``TitledView`` names its page, such as a recipe's
title; otherwise the page is titled after the resource, such as "Edit Recipe".
A convention compiles only when its view exists, so a resource without some of
the views leaves those actions out, as in `@Resource(except: [.index])` for a
resource whose list is a live page, or declares them itself. An action left
out has no case in `Action`, so `resources` doesn't route it.

Each convention is a method of the controller, so a method of the same name
that can't replace it, such as a private `show()` in the struct or a `show()`
in an extension, fails to compile instead of being skipped. A private method
in an extension in another file is the exception: it compiles next to the
convention without replacing it.

### Link to a resource's pages

`@Resource` writes `path(_:)`, which builds the path of each page the
controller serves, so links, redirects and form actions don't repeat it:

```swift
return conn.redirect(to: RecipeController.path(.show(recipe.id)))
```

```html
<a href="{RecipeController.path(.edit(recipe.id))}">Edit</a>
<.form action={RecipeController.path(.show(recipe.id))} method="put"> … </.form>
```

`Path` has `.index` and `.new`, and `.show` and `.edit`, which take the
context's key, only for the pages the controller's actions serve: create
posts to `.index`, and update and delete go to `.show`. A link to an action
the controller leaves out fails to compile.

Paths are built under `resourcePath`: `/recipes`, as roost-cli routes the
resource. A controller routed elsewhere, such as under a scope, declares it:

```swift
@Resource
struct RecipeController {
    static let resourcePath = "/admin/recipes"
}

scope("/admin") { resources("/recipes", RecipeController.self) }
```

Unlike Phoenix's `~p`, nothing checks `resourcePath` against the routes when
the app compiles. A test that calls `unroutedLinks(in:)` on the pages it
fetches reports a link or a redirect that no route serves.

### Write a controller by hand

Without a macro, conform a type to ``Controller``. Its `Action` enum lists the
actions, and ``Controller/action(_:)`` returns each action's function from an
exhaustive `switch`:

```swift
import Roost

struct RecipeController: Controller {
    enum Action: String, ControllerAction {
        case index, show, new, create, publish
    }

    static func action(_ action: Action) -> Plug {
        switch action {
        case .index: index
        case .show: show
        case .new: new
        case .create: create
        case .publish: publish
        }
    }

    static func index(_ conn: Connection) async throws -> Connection {
        let recipes = try await RecipesContext(repo: conn.repo()).listRecipes()
        return try conn.render(RecipesIndexView(recipes: recipes), title: "Recipes")
    }

    static func show(_ conn: Connection) async throws -> Connection {
        let id: UUID = try conn.requireParam("id")
        let recipe = try await RecipesContext(repo: conn.repo()).getRecipe(id: id)
        return try conn.render(RecipeShowView(recipe: recipe), title: recipe.title)
    }

    // new, create, and publish follow the same shape.
}
```

An action has the same signature as a plug: it receives the connection and
returns it with a response. Adding a case to `Action` without a matching
`switch` branch fails to compile, and so does a route naming a case that
doesn't exist. The raw value of each case is the action's name in logs and
traces.

### Route actions

``resources(_:_:only:except:)`` routes the REST actions a controller declares:

| Action   | Route                                       |
|----------|---------------------------------------------|
| `index`  | `GET /recipes`                              |
| `new`    | `GET /recipes/new`                          |
| `create` | `POST /recipes`                             |
| `show`   | `GET /recipes/:id`                          |
| `edit`   | `GET /recipes/:id/edit`                     |
| `update` | `PATCH /recipes/:id` and `PUT /recipes/:id` |
| `delete` | `DELETE /recipes/:id`                       |

Actions the controller doesn't declare are not routed. Use `only:` or `except:`
to route fewer of them:

```swift
resources("/recipes", RecipeController.self, only: [.index, .show])
resources("/comments", CommentController.self, except: [.delete])
```

Route any other action with ``GET(_:_:_:)``, ``POST(_:_:_:)``, ``PUT(_:_:_:)``,
``PATCH(_:_:_:)``, or ``DELETE(_:_:_:)``. Naming a non-REST action in `only:`, or
combining `only:` with `except:`, stops the app when its routes are built at
startup.

Routes can still take a closure, which is useful for a health check. Use a
controller for application endpoints so they are logged and traced by action.

### Run plugs before some actions

A controller's ``Controller/plugs`` run after routing and before the action.
Limit a plug to some actions with `only:` or `except:`, like Phoenix's
`plug :authorize when action in [...]`:

```swift
static let plugs: [ActionPlug<Action>] = [
    .plug(requireAuth(), except: [.index, .show]),
    .plug(requireOwner, only: [.publish]),
]
```

Plugs run in the order listed. A plug that halts the connection, such as
`requireAuth()` redirecting to the login page, stops the remaining plugs and
the action.

### Permit parameters

Decode the request's parameters into a `Decodable` type with
``Nexus/Connection/permit(_:decoder:)-(T.Type,_)``. The type is the list of permitted
fields, like Rails' strong parameters or Ecto's `cast`:

```swift
struct RecipeParams: Codable, Sendable {
    let title: String
    let servings: Int
    let vegetarian: Bool
    let notes: String?
}

static func create(_ conn: Connection) async throws -> Connection {
    do {
        let params = try conn.permit(RecipeParams.self)
        let recipe = try await RecipesContext(repo: conn.repo()).createRecipe(params)
        return conn.redirect(to: "/recipes/\(recipe.id)")
    } catch let errors as ValidationErrors {
        return try conn.render(RecipeNewView(values: conn.bodyParams, errors: errors),
                               title: "New recipe", status: .unprocessableContent)
    }
}
```

Fields the type doesn't declare are dropped, so a form can't set `userId` or
`admin` by adding a field. Values are converted to the declared types:

- JSON requests decode the body.
- Other requests decode query, form, and path parameters. A path parameter
  takes precedence over a form field with the same name, and a form field over
  the query.
- Form values follow ``FormValues``: an empty optional field is `nil`, an
  unchecked checkbox is `false`, and dates use ISO 8601.

A missing or invalid field throws ``ValidationErrors`` naming the field, so the
action can render the form again with status 422. A malformed JSON body is a
400 response. Put model rules such as a minimum length in the context's
`changeset` function. Use ``InputValidation`` for a standalone input struct.

To decode form values outside a request, for example in a test, use
``FormValues/decode(as:)``.

### Permit a model's fields

When the parameters set a model's columns, list them by key path in a
``Permitted`` value instead of declaring a struct.
``Nexus/Connection/permit(_:decoder:)-(Permitted<Model>,_)`` decodes them into
``Changes`` for the model:

```swift
static func create(_ conn: Connection) async throws -> Connection {
    do {
        let context = try await RecipesContext(conn)
        let recipe = try await context.create(conn.permit(RecipesContext.permitted))
        return conn.redirect(to: "/recipes/\(recipe.id)")
    } catch let errors as ValidationErrors {
        return try conn.render(RecipeNewView(values: conn.bodyParams, errors: errors),
                               title: "New recipe", status: .unprocessableContent)
    }
}
```

Decoding follows the rules above for a struct with the same properties, but
reports every missing or invalid field instead of stopping at the first. See
<doc:DataAndMigrations> to validate the changes and write them.

### Split routers across files

A router is a `[Route]`, so each area of the app can declare its routes in a
`@RouteBuilder` function in its own file, and the app mounts them:

```swift
// Routes/AuthRoutes.swift
@RouteBuilder
func authRoutes() -> [Route] {
    GET("/login", SessionController.self, .new)
    POST("/login", SessionController.self, .create)
    DELETE("/logout", SessionController.self, .delete)
}

// App.swift
@RouteBuilder var routes: [Route] {
    scope("/auth") { authRoutes() }
    resources("/recipes", RecipeController.self)
}
```

Share pipelines between files as `NamedPipeline` values. A misspelled pipeline
is a compile error, and pipelines don't depend on the order files are
evaluated in:

```swift
let browser = NamedPipeline { browserPlugs() }
let authenticated = NamedPipeline { requireAuth() }

@RouteBuilder
func accountRoutes() -> [Route] {
    scope("/account", pipelines: [browser, authenticated]) {
        GET("/", AccountController.self, .show)
    }
}
```

### Send a file to download

`conn.sendDownload` answers with a file the browser saves, as Phoenix's
`send_download` does. It sets `Content-Type` from the filename's extension
and writes `Content-Disposition`. A name outside ASCII, such as
`Post-mortem — été.md`, gets an ASCII fallback and its UTF-8 form
(`filename*`, RFC 6266):

```swift
func postMortem(_ conn: Connection) async throws -> Connection {
    let incident = try await context.get(try conn.requireParam("id"))
    return conn.sendDownload(Data(incident.postMortem.utf8), filename: "\(incident.title).md")
}
```

Pass a producer for a file too large to hold in memory, as with
`sendChunked`, or `file:` to stream a file from disk. ``ContentDisposition/inline``
lets the browser show the file instead of saving it.

```swift
return conn.sendDownload(filename: "audit.csv") { writer in
    for try await page in events.pages(of: 500) {
        try await writer.write(Data(page.csvLines().utf8))
    }
}
```

`TestApp` reads such a body to its end, so a test sees the whole file.

### Log and trace each action

``roost_requestLogger(filterParameters:logger:)`` writes one line per request
once the response is ready, naming the controller action, route, and
parameters:

```text
info roost.request : action=show controller=RecipeController duration_ms=3.1
  params=[id: 42] request_id=4F6C… route=/recipes/:id status=200
  [Roost] GET /recipes/42 → RecipeController.show → 200 in 3.1ms
```

The details are swift-log metadata, so a JSON log handler receives them as
fields. Parameters whose names contain `passw`, `secret`, `token`, `_key`,
`crypt`, `salt`, `certificate`, `otp`, `ssn`, `cvv`, or `cvc` are logged as
`[FILTERED]`, including inside JSON bodies. If a path parameter is filtered,
the request line shows the pattern, such as `/ping/:token`. Add more names
with `filterParameters:`. Requests that fail are logged with their action too.
Requests without a matched route appear as `[unmatched]` in logs and dev metrics.

``tracing(tracer:)`` starts a server span per request. It continues the caller's
trace when the tracer understands the incoming headers, names the span after
the matched route (`GET /recipes/:id`, so one endpoint has one name whatever the
IDs), and wraps each action in a child span named `RecipeController.show`. Spans
your action starts, such as database queries, nest under the action's span.
The span records the request's URL with each filtered query value replaced
by `[FILTERED]`. A filtered path parameter makes the span use the route
pattern for `http.target` and omit `http.url`. Unmatched requests omit both.
Spans use the default list above. Extra names supplied to the logger through
`filterParameters:` apply only to log lines.

```swift
var plugs: [Plug] {
    [requestId(), tracing(), roost_requestLogger()] + browserPlugs()
}
```

Logs, spans, and ``metrics()`` read the endpoint from
``Nexus/Connection/matchedRoute``, which you can also read in your own plugs.

## Topics

### Controllers

- ``Controller()``
- ``Resource()``
- ``ResourceController``
- ``ResourceContext``
- ``ResourceID``
- ``ResourceFlash``
- ``TitledView``
- ``Controller``
- ``ControllerAction``
- ``ActionPlug``

### Routes

- ``resources(_:_:only:except:)``
- ``GET(_:_:_:)``
- ``POST(_:_:_:)``
- ``PUT(_:_:_:)``
- ``PATCH(_:_:_:)``
- ``DELETE(_:_:_:)``

### Parameters

- ``Nexus/Connection/permit(_:decoder:)-(T.Type,_)``
- ``Nexus/Connection/permit(_:decoder:)-(Permitted<Model>,_)``
- ``Permitted``
- ``FormValues/decode(as:)``
- ``FormValues/decode(_:)``

### Responses

- ``ContentDisposition``

### Observability

- ``roost_requestLogger(filterParameters:logger:)``
- ``tracing(tracer:)``
- ``MatchedRoute``
