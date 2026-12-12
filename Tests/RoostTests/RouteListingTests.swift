import Foundation
import Nexus
import NexusRouter
import Testing
@testable import Roost

private struct PageController: Controller {
    enum Action: String, ControllerAction { case home }
    static func action(_ action: Action) -> Plug { { $0 } }
}

private struct NoteController: Controller {
    enum Action: String, ControllerAction { case index, show, create, archive }
    static func action(_ action: Action) -> Plug { { $0 } }
}

private struct NotesLive: LivePage {
    func mount(_ conn: Connection, context: LiveContext) async throws -> Int { 0 }
    func render(_ state: Int) -> ESWLiveRender { #live("<p>{state}</p>") }
}

private let gate: Plug = { $0 }

private struct ListedApp: RoostApp {
    @RouteBuilder var routes: [Route] {
        GET("/", PageController.self, .home)
        health()
        scope("/", through: [gate]) {
            live("/notes/live", NotesLive(), title: "Notes")
            resources("/notes", NoteController.self, only: [.index, .show])
            scope("/notes") {
                POST("/:id/archive", NoteController.self, .archive)
            }
        }
        GET("/ping") { $0 }
    }
}

@Suite("App routes")
struct RouteListingTests {
    private func lines(_ app: some RoostApp) throws -> [RouteListingLine] {
        try app.roost_routeListing.split(separator: "\n").map {
            try JSONDecoder().decode(RouteListingLine.self, from: Data($0.utf8))
        }
    }

    @Test("the text table is unchanged, without tags")
    func textTable() {
        #expect(ListedApp().roost_routeTable == """
            GET   /
            GET   /health
            GET   /notes/live
            GET   /notes/live/_live/:live_id/stream
            POST  /notes/live/_live/:live_id/event
            GET   /notes
            GET   /notes/:id
            POST  /notes/:id/archive
            GET   /ping
            GET   /_live/assets/:live_asset
            """)
    }

    @Test("JSON names each route's handler, between a begin and a summary line")
    func listing() throws {
        let lines = try lines(ListedApp())
        #expect(lines.first == .begin())
        #expect(lines.first.map { $0.protocol == 1 && $0.command == "routes" } == true)
        #expect(lines.last == .summary(count: 10))
        let routes = lines.dropFirst().dropLast()
        #expect(routes.map(\.path) == [
            "/", "/health", "/notes/live", "/notes/live/_live/:live_id/stream", "/notes/live/_live/:live_id/event",
            "/notes", "/notes/:id", "/notes/:id/archive", "/ping", "/_live/assets/:live_asset",
        ])
        #expect(routes.map(\.method) == ["GET", "GET", "GET", "GET", "POST", "GET", "GET", "POST", "GET", "GET"])
        #expect(routes.map(\.handler) == [
            "controller", "closure", "live", "live", "live", "controller", "controller", "controller", "closure", "live",
        ])
        #expect(routes.map(\.controller) == ["PageController", nil, nil, nil, nil, "NoteController", "NoteController", "NoteController", nil, nil])
        #expect(routes.map(\.action) == ["home", nil, nil, nil, nil, "index", "show", "archive", nil, nil])
        // The client belongs to no page: every live page loads it.
        #expect(routes.map(\.page) == [nil, nil, "NotesLive", "NotesLive", "NotesLive", nil, nil, nil, nil, nil])
        #expect(routes.map(\.internal) == [false, false, false, true, true, false, false, false, false, true])
        #expect(routes.map(\.endpoint) == [nil, nil, nil, "stream", "event", nil, nil, nil, nil, "assets"])
    }

    @Test("JSON lines hold only known fields, and paths keep their slashes")
    func encoding() {
        let listing = ListedApp().roost_routeListing.split(separator: "\n").map(String.init)
        #expect(listing.first == #"{"command":"routes","protocol":1,"type":"begin"}"#)
        #expect(listing[1] == #"{"action":"home","controller":"PageController","handler":"controller","internal":false,"method":"GET","path":"/","type":"route"}"#)
        #expect(listing.last == #"{"command":"routes","count":10,"type":"summary"}"#)
        #expect(!listing.contains { $0.contains("\\u0000") })
    }

    @Test("routes built without a describer carry no tag", arguments: [false, true])
    func untaggedServerRoutes(describing: Bool) {
        let describer = RouteDescriber()
        let routes = describing ? RouteDescriber.$current.withValue(describer) { ListedApp().routes } : ListedApp().routes
        #expect(routes.contains { $0.path.contains("\u{0}") } == describing)
        #expect(routes.map { describer.untagged($0.path).path } == ListedApp().routes.map(\.path))
    }

    @Test("an unknown format is a usage error", arguments: [["--format", "yaml"], ["--format"], ["--format=xml"]])
    func unknownFormat(arguments: [String]) {
        #expect(ListedApp().runRoutesCommand(arguments) == 64)
    }
}
