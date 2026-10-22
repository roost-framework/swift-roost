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

private struct ResourceApp: RoostApp {
    let store = WidgetStore()

    var sessionStore: SessionStore? { MemorySessionStore() }

    var plugs: [Plug] {
        [bodyParser(), methodOverride(), flashPlug(), { [store] conn in conn.assign(WidgetStoreKey.self, value: store) }]
    }

    var layout: HTMLLayout? {
        { conn, title, content in "[\(title)] [\(conn.flash.info ?? "")] \(content)" }
    }

    @RouteBuilder var routes: [Route] {
        resources("/widgets", WidgetController.self)
        scope("/admin") {
            resources("/gizmos", GizmoController.self)
            POST("/gizmos/:id/archive", GizmoController.self, .archive)
        }
        GET("/", PageController.self, .home)
        GET("/about", PageController.self, .about)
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
}
