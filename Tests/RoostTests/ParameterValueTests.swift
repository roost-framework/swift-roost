import Foundation
import HTTPTypes
import NexusTest
import Testing

@testable import Roost

private enum Tab: String, ParameterValue {
    case open, closed
}

@Suite("Typed parameters")
struct ParameterValueTests {
    let id = UUID()

    @Test("reads each built-in type from its text")
    func readsBuiltInTypes() {
        #expect(UUID.fromParameter(id.uuidString) == id)
        #expect(UUID.fromParameter("42") == nil)
        #expect(Int.fromParameter("42") == 42)
        #expect(Int.fromParameter("4.2") == nil)
        #expect(Int64.fromParameter("-7") == -7)
        #expect(Double.fromParameter("4.5") == 4.5)
        #expect(String.fromParameter("") == "")
        #expect(Tab.fromParameter("closed") == .closed)
        #expect(Tab.fromParameter("archived") == nil)
        // `Int.init` and `Tab.init` still name a single initializer in an app's code.
        #expect(Optional("42").flatMap(Int.init) == 42)
        #expect(Optional("open").flatMap(Tab.init) == .open)
    }

    @Test("reads booleans as forms decode a checkbox")
    func readsBooleans() {
        #expect(["true", "ON", "1"].map(Bool.fromParameter) == [true, true, true])
        #expect(["false", "Off", "0"].map(Bool.fromParameter) == [false, false, false])
        #expect(Bool.fromParameter("yes") == nil)
    }

    @Test("reads path parameters, and requires them")
    func readsPathParameters() throws {
        let conn = TestConnection.build().mergeParams(["id": id.uuidString, "page": "3", "slug": "pie"])

        #expect(conn.param("id", as: UUID.self) == id)
        #expect(conn.param("page", as: Int.self) == 3)
        #expect(conn.param("slug", as: Int.self) == nil)
        #expect(conn.param("missing", as: String.self) == nil)

        let required = try conn.requireParam("id")
        #expect(required == id)
        let page: Int = try conn.requireParam("page")
        #expect(page == 3)
        #expect(try conn.requireParam("slug", as: String.self) == "pie")
        let error = #expect(throws: NexusHTTPError.self) { try conn.requireParam("slug", as: Int.self) }
        #expect(error?.status == .badRequest)
        #expect(throws: NexusHTTPError.self) { try conn.requireParam("missing") }
    }

    @Test("reads a session value stored as text or as itself")
    func readsSessionValues() {
        let conn = TestConnection.build()

        #expect(conn.putSessionValue("organization", id.uuidString).sessionValue("organization", as: UUID.self) == id)
        #expect(conn.putSessionValue("organization", id).sessionValue("organization", as: UUID.self) == id)
        #expect(conn.putSessionValue("organization", "nope").sessionValue("organization", as: UUID.self) == nil)
        #expect(conn.sessionValue("organization", as: UUID.self) == nil)
    }

    @Test("reads the authenticated user's ID")
    func readsAuthenticatedUserID() {
        let conn = TestConnection.build()

        #expect(conn.authenticatedUserID(as: UUID.self) == nil)
        #expect(conn.setCurrentUser(TestUser(id: id.uuidString)).authenticatedUserID(as: UUID.self) == id)
        #expect(conn.setCurrentUser(TestUser(id: "user-42")).authenticatedUserID(as: UUID.self) == nil)
    }

    @Test("reads a live page's parameters, URL and event fields")
    func readsLiveValues() throws {
        let context = LiveContext(parameters: ["id": id.uuidString, "tab": "open"])
        #expect(context.parameter("id", as: UUID.self) == id)
        #expect(context.parameter("tab", as: Tab.self) == .open)
        #expect(context.parameter("id", as: Int.self) == nil)

        let location = try #require(LiveLocation(url: "/monitors?page=2&peek=\(id.uuidString)&page=9"))
        // A repeated parameter keeps its last value, as a request's params do.
        #expect(location.value("page", as: Int.self) == 9)
        #expect(location.value("peek", as: UUID.self) == id)
        #expect(location.value("edit", as: UUID.self) == nil)
        // ESW's untyped reading still returns the first value.
        #expect(location.value("page") == "2")

        let event = LiveEvent(name: "archive", values: ["id": [id.uuidString], "confirm": ["on"]])
        #expect(event.value("id", as: UUID.self) == id)
        #expect(event.value("confirm", as: Bool.self) == true)
        #expect(event.value("id") == id.uuidString)
    }
}
