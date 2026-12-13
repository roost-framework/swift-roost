import Foundation
import HTTPTypes
import Roost
import RoostTest
import Testing

// MARK: - Fixtures

@Schema("widgets")
private struct Widget {
    @ID var id: UUID
    @Column var name: String
}

/// Widgets kept in memory, so the resource needs no database.
private final class WidgetStore: @unchecked Sendable {
    private let lock = NSLock()
    private var widgets: [UUID: Widget] = [:]
    private var order: [UUID] = []

    subscript(id: UUID) -> Widget? {
        get { lock.withLock { widgets[id] } }
        set {
            lock.withLock {
                if widgets[id] == nil { order.append(id) }
                widgets[id] = newValue
                if newValue == nil { order.removeAll { $0 == id } }
            }
        }
    }

    var all: [Widget] { lock.withLock { order.compactMap { widgets[$0] } } }
}

private enum WidgetStoreKey: AssignKey {
    typealias Value = WidgetStore
}

private struct WidgetsContext: ResourceContext {
    static let permitted = Permitted<Widget>(\.name)
    let store: WidgetStore

    init(_ conn: Connection) throws {
        guard let store = conn[WidgetStoreKey.self] else { throw NexusHTTPError(.internalServerError) }
        self.store = store
    }

    func list() async throws -> [Widget] { store.all }

    func get(_ id: UUID) async throws -> Widget {
        guard let widget = store[id] else { throw NexusHTTPError(.notFound, message: "Widget not found") }
        return widget
    }

    func create(_ changes: Changes<Widget>) async throws -> Widget {
        var widget = Widget()
        widget.id = UUID()
        try await Self.validate(changes).apply(to: &widget)
        store[widget.id] = widget
        return widget
    }

    func update(_ id: UUID, with changes: Changes<Widget>) async throws -> Widget {
        var widget = try await get(id)
        try await Self.validate(changes).apply(to: &widget)
        store[id] = widget
        return widget
    }

    func delete(_ id: UUID) async throws {
        _ = try await get(id)
        store[id] = nil
    }

    private static func validate(_ changes: Changes<Widget>) async throws -> Changes<Widget> {
        try await changes.validated(using: [.required(\.name)])
    }
}

private func describe(_ values: [String: String], _ errors: ValidationErrors) -> String {
    "name=\(values["name"] ?? "") errors=\(errors["name"].joined(separator: ","))"
}

private struct WidgetsIndexView: ESWView {
    let widgets: [Widget]
    func render() -> String { "index " + widgets.map(\.name).joined(separator: ",") }
}

private struct WidgetShowView: ESWView, TitledView {
    let widget: Widget
    var title: String { "Widget \(widget.name)" }
    func render() -> String { "show \(widget.name)" }
}

private struct WidgetNewView: ESWView {
    var values: [String: String] = [:]
    var errors = ValidationErrors()
    func render() -> String { "new " + describe(values, errors) }
}

private struct WidgetEditView: ESWView {
    let widget: Widget
    let values: [String: String]
    let errors: ValidationErrors

    init(widget: Widget, values: [String: String]? = nil, errors: ValidationErrors = ValidationErrors()) throws {
        self.widget = widget
        self.values = values ?? ["name": widget.name]
        self.errors = errors
    }

    func render() -> String { "edit \(widget.id) " + describe(values, errors) }
}

/// Every action comes from the conventions.
@Resource
private struct WidgetController {}

// A second resource over the same widgets, which replaces some conventions.
private struct GizmosIndexView: ESWView {
    let gizmos: [Widget]
    func render() -> String { "gizmos" }
}

private struct GizmoShowView: ESWView {
    let gizmo: Widget
    func render() -> String { "gizmo" }
}

private struct GizmoNewView: ESWView {
    var values: [String: String] = [:]
    var errors = ValidationErrors()
    func render() -> String { "new gizmo " + describe(values, errors) }
}

private struct GizmoEditView: ESWView {
    let gizmo: Widget
    var values: [String: String]?
    var errors: ValidationErrors
    func render() -> String { "edit gizmo " + (values.map { describe($0, errors) } ?? "values=nil") }
}

@Resource
private struct GizmoController {
    typealias Context = WidgetsContext
    /// Routed under the `/admin` scope.
    static let resourcePath = "/admin/gizmos"

    static let flash = ResourceFlash(created: "Gizmo made", updated: "Gizmo changed", deleted: "Gizmo gone")
    static let plugs: [ActionPlug<Action>] = [.plug({ $0.assign(key: "audited", value: true) }, only: [.archive])]

    func show() async throws -> Connection {
        let gizmo = try await context.get(id)
        return conn.text("custom show \(gizmo.name)")
    }

    func archive() async throws -> Connection {
        let id = try self.id
        let audited = conn.assigns["audited"] as? Bool ?? false
        let route = conn.matchedRoute
        return conn.text("archived \(id) audited=\(audited) \(route.controller ?? "-").\(route.action ?? "-")")
    }

    private func helper() -> Connection { conn }
}

@Controller
private struct PageController {
    func home() -> Connection { conn.text("home") }
    func about() async throws -> Connection { conn.text("about \(conn.requestPath)") }
    func report(_ name: String) -> Connection { conn.text(name) }
    static func shout() -> Connection { fatalError("not an action") }
    private func helper() -> Connection { conn }
}

// A resource whose records have Int keys.
@Schema("memos")
private struct Memo {
    @ID var id: Int
    @Column var text: String
}

private final class MemoStore: @unchecked Sendable {
    private let lock = NSLock()
    private var memos: [Int: Memo] = [:]
    subscript(id: Int) -> Memo? {
        get { lock.withLock { memos[id] } }
        set { lock.withLock { memos[id] = newValue } }
    }
    func insert(_ memo: Memo) -> Memo {
        lock.withLock {
            var memo = memo
            memo.id = (memos.keys.max() ?? 0) + 1
            memos[memo.id] = memo
            return memo
        }
    }
}

private enum MemoStoreKey: AssignKey {
    typealias Value = MemoStore
}

private struct MemosContext: ResourceContext {
    typealias ID = Int
    static let permitted = Permitted<Memo>(\.text)
    let store: MemoStore

    init(_ conn: Connection) async throws {
        guard let store = conn[MemoStoreKey.self] else { throw NexusHTTPError(.internalServerError) }
        self.store = store
    }

    func list() async throws -> [Memo] { [] }
    func get(_ id: Int) async throws -> Memo {
        guard let memo = store[id] else { throw NexusHTTPError(.notFound) }
        return memo
    }
    func create(_ changes: Changes<Memo>) async throws -> Memo {
        var memo = Memo()
        changes.apply(to: &memo)
        return store.insert(memo)
    }
    func update(_ id: Int, with changes: Changes<Memo>) async throws -> Memo {
        var memo = try await get(id)
        changes.apply(to: &memo)
        store[id] = memo
        return memo
    }
    func delete(_ id: Int) async throws {
        _ = try await get(id)
        store[id] = nil
    }
}

private struct MemosIndexView: ESWView {
    let memos: [Memo]
    func render() -> String { "memos" }
}

private struct MemoShowView: ESWView {
    let memo: Memo
    func render() -> String { "memo \(memo.id) \(memo.text)" }
}

private struct MemoNewView: ESWView {
    var values: [String: String] = [:]
    var errors = ValidationErrors()
    func render() -> String { "new memo" }
}

private struct MemoEditView: ESWView {
    let memo: Memo
    var values: [String: String]?
    var errors: ValidationErrors
    func render() -> String { "edit memo \(memo.id)" }
}

@Resource
private struct MemoController {}

// A resource over the same memos whose list is served elsewhere, as by a live page: it has no index view.
private struct NoteShowView: ESWView {
    let note: Memo
    func render() -> String { "note \(note.id) \(note.text)" }
}

private struct NoteNewView: ESWView {
    var values: [String: String] = [:]
    var errors = ValidationErrors()
    func render() -> String { "new note" }
}

private struct NoteEditView: ESWView {
    let note: Memo
    var values: [String: String]?
    var errors: ValidationErrors
    func render() -> String { "edit note \(note.id)" }
}

@Resource(except: [.index])
private struct NoteController {
    typealias Context = MemosContext
}

// A resource whose records have String keys, chosen by whoever creates them.
@Schema("labels")
private struct Label {
    @ID var id: String
}

private struct LabelsContext: ResourceOperations {
    typealias ID = String
    static let permitted = Permitted<Label>(\.id)

    func list() async throws -> [Label] { [] }
    func get(_ id: String) async throws -> Label { Self.label(id) }
    func create(_ changes: Changes<Label>) async throws -> Label {
        var label = Label()
        changes.apply(to: &label)
        return label
    }
    func update(_ id: String, with changes: Changes<Label>) async throws -> Label { Self.label(id) }

    private static func label(_ id: String) -> Label {
        var label = Label()
        label.id = id
        return label
    }
    func delete(_ id: String) async throws {}
}

private struct LabelsIndexView: ESWView {
    let labels: [Label]
    func render() -> String { "labels" }
}

private struct LabelShowView: ESWView {
    let label: Label
    func render() -> String { "label \(label.id)" }
}

private struct LabelNewView: ESWView {
    var values: [String: String] = [:]
    var errors = ValidationErrors()
    func render() -> String { "new label" }
}

private struct LabelEditView: ESWView {
    let label: Label
    var values: [String: String]?
    var errors: ValidationErrors
    func render() -> String { "edit label" }
}

@Resource
private struct LabelController {
    static func makeContext(_ conn: Connection) async throws -> LabelsContext {
        guard conn.getReqHeader("X-Allowed") != "no" else {
            throw HTTPError(.forbidden, message: "Labels are private")
        }
        return LabelsContext()
    }
}

/// A public controller needs public members to conform to Controller.
@Controller
public struct PublicController {
    public func ping() -> Nexus.Connection { conn.text("pong") }
}

private struct ResourceApp: RoostApp {
    let store = WidgetStore()
    let memos = MemoStore()

    var sessionStore: SessionStore? { MemorySessionStore() }

    var plugs: [Plug] {
        [bodyParser(), methodOverride(), flashPlug(), { [store, memos] conn in
            conn.assign(WidgetStoreKey.self, value: store).assign(MemoStoreKey.self, value: memos)
        }]
    }

    var layout: HTMLLayout? {
        { conn, title, content in "[\(title)] [\(conn.flash.info ?? "")] \(content)" }
    }

    @RouteBuilder var routes: [Route] {
        resources("/widgets", WidgetController.self)
        POST("/widgets/:id/rename", WidgetController.self, .update)
        POST("/widgets/:id/remove", WidgetController.self, .delete)
        GET("/ping", PublicController.self, .ping)
        resources("/memos", MemoController.self)
        resources("/notes", NoteController.self)
        POST("/memos/:id/2", MemoController.self, .update)
        DELETE("/memos/:id/2", MemoController.self, .delete)
        resources("/labels", LabelController.self)
        scope("/admin") {
            resources("/gizmos", GizmoController.self)
            POST("/gizmos/:id/archive", GizmoController.self, .archive)
        }
        GET("/", PageController.self, .home)
        GET("/about", PageController.self, .about)
    }
}

/// Routes the conventional `create` and `delete` without the pages they redirect to.
private struct PartialResourceApp: RoostApp {
    let store = WidgetStore()

    var sessionStore: SessionStore? { MemorySessionStore() }

    var plugs: [Plug] {
        [bodyParser(), methodOverride(), flashPlug(), { [store] conn in conn.assign(WidgetStoreKey.self, value: store) }]
    }

    @RouteBuilder var routes: [Route] {
        resources("/widgets", WidgetController.self, only: [.create, .delete])
    }
}

// MARK: - Tests

@Suite("Resource controllers")
struct ResourceControllerTests {
    @Test("An empty resource controller lists, shows, creates, edits, updates, and deletes")
    func conventions() async throws {
        let app = try await TestApp(ResourceApp.self)
        let browser = app.browser()

        #expect(try await browser.get("/widgets").text == "[Widgets] [] index ")
        #expect(try await browser.get("/widgets/new").text == "[New Widget] [] new name= errors=")

        let created = try await browser.post("/widgets", form: ["name": "Sprocket"])
        #expect(created.status == .seeOther)
        let location = try #require(created.header("Location"))
        let id = try #require(location.split(separator: "/").last.flatMap { UUID(uuidString: String($0)) })
        #expect(location == "/widgets/\(id)")

        #expect(try await browser.get(location).text == "[Widget Sprocket] [Widget created] show Sprocket")
        #expect(try await browser.get("/widgets").text == "[Widgets] [] index Sprocket")
        #expect(try await browser.get("\(location)/edit").text == "[Edit Widget] [] edit \(id) name=Sprocket errors=")

        let updated = try await browser.post(location, form: ["_method": "PUT", "name": "Cog"])
        #expect(updated.status == .seeOther)
        #expect(updated.header("Location") == location)
        #expect(try await browser.get(location).text == "[Widget Cog] [Widget updated] show Cog")

        let deleted = try await browser.post(location, form: ["_method": "DELETE"])
        #expect(deleted.header("Location") == "/widgets")
        #expect(try await browser.get("/widgets").text == "[Widgets] [Widget deleted] index ")
        #expect(try await browser.get(location).status == .notFound)
    }

    @Test("@Resource builds the path of each page the controller serves")
    func paths() async throws {
        let id = UUID()
        #expect(WidgetController.path(.index) == "/widgets")
        #expect(WidgetController.path(.new) == "/widgets/new")
        #expect(WidgetController.path(.show(id)) == "/widgets/\(id)")
        #expect(WidgetController.path(.edit(id)) == "/widgets/\(id)/edit")
        // Each context's own type of key, encoded as one path segment.
        #expect(MemoController.path(.show(42)) == "/memos/42")
        #expect(LabelController.path(.edit("a b/c?")) == "/labels/a%20b%2Fc%3F/edit")
        // A resource without a list still has the path its create action is routed at.
        #expect(NoteController.path(.index) == "/notes")

        // The paths are the ones the routes serve, including under a scope.
        let app = try await TestApp(ResourceApp.self)
        let browser = app.browser()
        let created = try await browser.post(GizmoController.path(.index), form: ["name": "Lever"])
        let location = try #require(created.header("Location"))
        let gizmo = try #require(location.split(separator: "/").last.flatMap { UUID(uuidString: String($0)) })
        #expect(location == GizmoController.path(.show(gizmo)))
        for path in [GizmoController.path(.index), GizmoController.path(.new), GizmoController.path(.edit(gizmo))] {
            #expect(try await browser.get(path).status == .ok, "\(path)")
        }
    }

    @Test("Invalid input renders the form again with what was typed and the errors, as a 422")
    func invalidInput() async throws {
        let app = try await TestApp(ResourceApp.self)
        let browser = app.browser()

        let invalid = try await browser.post("/widgets", form: ["name": ""])
        #expect(invalid.status == .unprocessableContent)
        #expect(invalid.text == "[New Widget] [] new name= errors=can't be blank")

        let location = try #require(try await browser.post("/widgets", form: ["name": "Sprocket"]).header("Location"))
        let id = try #require(location.split(separator: "/").last.map(String.init))
        _ = try await browser.get(location)
        let edit = try await browser.post(location, form: ["_method": "PATCH", "name": ""])
        #expect(edit.status == .unprocessableContent)
        #expect(edit.text == "[Edit Widget] [] edit \(id) name= errors=can't be blank")
    }

    @Test func resourceErrorsUseTheRequestedFormatAndCheckAccessBeforeResponding() async throws {
        let app = try await TestApp(ResourceApp.self)
        let create = try await app.post("/widgets", json: ["name": ""])
        let form = try await app.post("/widgets", form: ["name": ""], headers: ["Accept": "application/json"])
        let valid = try await app.post("/widgets", form: ["name": "Sprocket"])
        let location = try #require(valid.header("Location"))
        let update = try await app.put(location, json: ["name": ""])
        for response in [create, form, update] {
            #expect(response.status == .unprocessableContent)
            let errors = try response.decode(as: ValidationErrors.self)
            #expect(errors.fieldErrors == ["name": ["can't be blank"]])
        }
        let missing = try await app.put("/widgets/\(UUID())", json: ["other": "ignored"])
        #expect(missing.status == .notFound)
    }

    @Test("Redirects stay on the site when the request path has empty segments")
    func redirectsStayOnSite() async throws {
        let app = try await TestApp(ResourceApp.self)
        let browser = app.browser()
        let created = try await browser.post("//widgets/", form: ["name": "Sprocket"])
        let location = try #require(created.header("Location"))
        #expect(location.hasPrefix("/widgets/"))
        let deleted = try await browser.post("/" + location, form: ["_method": "DELETE"])
        #expect(deleted.header("Location") == "/widgets")
    }

    @Test("update and delete redirect to the record and the list on routes of their own")
    func customRoutes() async throws {
        let app = try await TestApp(ResourceApp.self)
        let browser = app.browser()
        let location = try #require(try await browser.post("/widgets", form: ["name": "Sprocket"]).header("Location"))
        let renamed = try await browser.post("\(location)/rename", form: ["name": "Cog"])
        #expect(renamed.header("Location") == location)
        let removed = try await browser.post("\(location)/remove", form: [:])
        #expect(removed.header("Location") == "/widgets")
        #expect(try await app.get("/ping").text == "pong")
    }

    @Test("@Resource(except:) leaves an action out of the controller and of its routes")
    func exceptIndex() async throws {
        let app = try await TestApp(ResourceApp.self)
        let browser = app.browser()
        #expect(NoteController.Action(rawValue: "index") == nil)
        // POST /notes is routed, so the path exists and GET isn't allowed on it.
        #expect(try await browser.get("/notes").status == .methodNotAllowed)
        let created = try await browser.post("/notes", form: ["text": "Call back"])
        #expect(created.header("Location") == "/notes/1")
        #expect(try await browser.get("/notes/1").text == "[Note] [Note created] note 1 Call back")
        #expect(try await browser.get("/notes/new").text.contains("new note"))
        // delete still redirects to the list's path, which another route serves.
        #expect(try await browser.post("/notes/1", form: ["_method": "DELETE"]).header("Location") == "/notes")
    }

    @Test("A context names records by its own type of key")
    func intKeys() async throws {
        let app = try await TestApp(ResourceApp.self)
        let browser = app.browser()
        let created = try await browser.post("/memos", form: ["text": "Buy milk"])
        #expect(created.header("Location") == "/memos/1")
        #expect(try await browser.get("/memos/1").text == "[Memo] [Memo created] memo 1 Buy milk")
        #expect(try await browser.get("/memos/1/edit").text == "[Edit Memo] [] edit memo 1")
        #expect(try await browser.get("/memos/one").status == .badRequest)
        #expect(try await browser.post("/memos/1", form: ["_method": "DELETE"]).header("Location") == "/memos")
    }

    @Test("Redirects find the record's key where the route puts :id, whatever its value")
    func keyPosition() async throws {
        let app = try await TestApp(ResourceApp.self)
        let browser = app.browser()
        _ = try await browser.post("/memos", form: ["text": "one"])
        _ = try await browser.post("/memos", form: ["text": "two"])
        #expect(try await browser.post("/memos/2/2", form: ["text": "Two"]).header("Location") == "/memos/2")
        #expect(try await browser.request(method: .delete, path: "/memos/2/2").header("Location") == "/memos")
    }

    @Test("A String key is a single path segment in redirects")
    func stringKeys() async throws {
        let app = try await TestApp(ResourceApp.self)
        let browser = app.browser()
        #expect(try await browser.post("/labels", form: ["id": "a b/c?d"]).header("Location") == "/labels/a%20b%2Fc%3Fd")
        #expect(try await browser.post("/labels", form: ["id": ".."]).header("Location") == "/labels")
        #expect(try await browser.post("/labels", form: ["id": "."]).header("Location") == "/labels")
        #expect(try await browser.get("/labels/a%20b").text == "[Label] [Label created] label a b")
        #expect(try await app.get("/labels", headers: ["X-Allowed": "no"]).status == .forbidden)
    }

    @Test("Another resource's id is a 404 on every action that takes one")
    func unknownRecord() async throws {
        let app = try await TestApp(ResourceApp.self)
        let missing = "/widgets/\(UUID())"
        #expect(try await app.get(missing).status == .notFound)
        #expect(try await app.get("\(missing)/edit").status == .notFound)
        #expect(try await app.put(missing, json: ["name": "x"]).status == .notFound)
        #expect(try await app.delete(missing).status == .notFound)
    }

    @Test("Methods replace conventions, others become actions, and redirects follow the mounted path")
    func overrides() async throws {
        let app = try await TestApp(ResourceApp.self)
        let browser = app.browser()

        let created = try await browser.post("/admin/gizmos", form: ["name": "Lever"])
        let location = try #require(created.header("Location"))
        #expect(location.hasPrefix("/admin/gizmos/"))
        #expect(try await browser.get("/admin/gizmos").text == "[Gizmos] [Gizmo made] gizmos")
        #expect(try await browser.get(location).text == "custom show Lever")

        let id = try #require(location.split(separator: "/").last.map(String.init))
        let archived = try await browser.post("\(location)/archive", form: [:])
        #expect(archived.text == "archived \(id) audited=true GizmoController.archive")
        #expect(try await browser.get("\(location)/edit").text == "[Edit Gizmo] [] edit gizmo values=nil")
        let invalid = try await browser.post(location, form: ["_method": "PUT", "name": ""])
        #expect(invalid.text == "[Edit Gizmo] [] edit gizmo name= errors=can't be blank")
        _ = try await browser.post(location, form: ["_method": "DELETE"])
        #expect(try await browser.get("/admin/gizmos").text == "[Gizmos] [Gizmo gone] gizmos")
    }

    @Test("A controller's actions are its instance methods that take nothing and return a Connection")
    func plainController() async throws {
        #expect(PageController.Action.allCases.map(\.rawValue) == ["home", "about"])
        #expect(GizmoController.Action.allCases.map(\.rawValue)
            == ["index", "new", "create", "show", "edit", "update", "delete", "archive"])
        let app = try await TestApp(ResourceApp.self)
        #expect(try await app.get("/").text == "home")
        #expect(try await app.get("/about?x=1").text == "about /about")
    }

    @Test("unroutedLinks reports a conventional create's redirect to a page no route serves")
    func unroutedRedirect() async throws {
        let app = try await TestApp(PartialResourceApp.self, database: .some(nil))
        let created = try await app.browser().post("/widgets", form: ["name": "Sprocket"])
        #expect(created.status == .seeOther)
        let location = try #require(created.headers[.location])
        #expect(try await app.unroutedLinks(in: created) == ["GET \(location)"])
    }
}
