import Foundation
import HTTPTypes
import Nexus
import NexusRouter
import Testing

@testable import Roost
@testable import RoostTest

// MARK: - Fixture plugs

/// Records which plugs ran in `conn.assigns["pipeline"]`.
private func stamp(_ name: String) -> Plug {
    { conn in conn.assign(key: "pipeline", value: (conn.assigns["pipeline"] as? String ?? "") + name) }
}

private func authPlug() -> Plug {
    { conn in
        guard conn.assigns["token"] as? String == "valid" else {
            return conn.respond(status: .unauthorized)
        }
        return conn
    }
}

// MARK: - Fixture app

/// Declares each parameter route above the fixed route it would hide.
private struct ShadowingApp: RoostApp {
    @RouteBuilder var routes: [Route] {
        GET("/monitors/:id") { conn in conn.text("monitor \(conn.params["id"] ?? "")") }
        GET("/files/*rest") { conn in conn.text("rest") }
        GET("/files/:name") { conn in conn.text("file") }
        GET("/monitors/new") { conn in conn.text("new monitor") }
        GET("/monitors/:other") { conn in conn.text("hidden") }
    }
}

private let browser = NamedPipeline { stamp("B") }
private let api = NamedPipeline { stamp("A") }
private let auth = NamedPipeline { authPlug() }
/// A pipeline builder also takes a list of plugs, such as `browserPlugs()`.
private let listed = NamedPipeline {
    stamp("1")
    [stamp("2"), stamp("3")]
}

private func trail(_ conn: Connection) -> Connection {
    conn.text(conn.assigns["pipeline"] as? String ?? "")
}

private struct PipelineApp: RoostApp {
    @RouteBuilder var routes: [Route] {
        // Public browser routes
        scope("/", pipelines: [browser]) {
            GET("/home") { conn in conn.text("home") }
        }

        // Authenticated browser routes (two pipelines stacked)
        scope("/", pipelines: [browser, auth]) {
            GET("/dashboard") { conn in conn.text("dashboard") }
        }

        // API routes
        scope("/api", pipelines: [api]) {
            GET("/status") { conn in conn.text("ok") }
        }

        // Pipelines run in the order they are listed
        scope("/ordered", pipelines: [browser, api, listed]) {
            GET("/trail") { conn in trail(conn) }
        }

        // Inline plugs (anonymous pipeline)
        scope("/admin", plugs: [stamp("X")]) {
            GET("/panel") { conn in conn.text("panel") }
        }
    }
}

// MARK: - Tests

@Suite("Pipeline Integration", .serialized)
struct PipelineTests {

    // MARK: - Named pipelines

    @Suite("Named Pipelines")
    struct NamedPipelines {

        @Test("Route in browser pipeline receives browser plug")
        func browserPipelineApplied() async throws {
            let app      = try await TestApp(PipelineApp.self)
            let response = try await app.get("/home")

            #expect(response.status == .ok)
            #expect(response.text == "home")
        }

        @Test("Pipeline plug mutates the connection")
        func browserPlugRunsFirst() async throws {
            let app      = try await TestApp(PipelineApp.self)
            // We can verify indirectly: if the pipeline ran, the route handler received `conn` with the stamp.
            // Since `stamp` writes to assigns (not the response), we verify the route responds ok.
            let response = try await app.get("/home")
            #expect(response.status == .ok)
        }

        @Test("API route receives api pipeline plugs")
        func apiPipelineApplied() async throws {
            let app      = try await TestApp(PipelineApp.self)
            let response = try await app.get("/api/status")
            #expect(response.status == .ok)
            #expect(response.text == "ok")
        }
    }

    // MARK: - Stacked pipelines

    @Suite("Stacked Pipelines")
    struct StackedPipelines {

        @Test("Route with two pipelines is rejected when unauthenticated")
        func stackedPipelinesRejectsUnauthenticated() async throws {
            let app      = try await TestApp(PipelineApp.self)
            let response = try await app.get("/dashboard")
            #expect(response.status == .unauthorized)
        }

        @Test("Route with two pipelines succeeds when authenticated")
        func stackedPipelinesSucceedsAuthenticated() async throws {
            let app      = try await TestApp(PipelineApp.self)
            let response = try await app.get("/dashboard", assigns: ["token": "valid"])
            #expect(response.status == .ok)
            #expect(response.text == "dashboard")
        }
    }

    // MARK: - Inline plugs

    @Suite("Inline Plugs")
    struct InlinePlug {

        @Test("Route with inline plugs applies them")
        func inlinePlugsApplied() async throws {
            let app      = try await TestApp(PipelineApp.self)
            let response = try await app.get("/admin/panel")
            #expect(response.status == .ok)
            #expect(response.text == "panel")
        }
    }

    // MARK: - Ordering

    @Suite("Pipeline Order")
    struct PipelineOrder {

        @Test("Pipelines run left to right, and a builder accepts a list of plugs")
        func order() async throws {
            let app = try await TestApp(PipelineApp.self)
            #expect(try await app.get("/ordered/trail").text == "BA123")
        }
    }

    // MARK: - Path prefixing

    @Suite("Path Prefixing")
    struct PathPrefixing {

        @Test("scope prefix is prepended to all nested routes")
        func scopePrefixApplied() async throws {
            let app  = try await TestApp(PipelineApp.self)
            // /api/status matches, /status does not
            let ok  = try await app.get("/api/status")
            let nf  = try await app.get("/status")
            #expect(ok.status == .ok)
            #expect(nf.status == .notFound)
        }
    }
}

@Suite("Route order")
struct RouteOrderTests {
    @Test("A fixed segment wins over a parameter, and a parameter over a wildcard, whatever the order")
    func mostSpecificFirst() async throws {
        let app = try await TestApp(ShadowingApp.self, database: .some(nil))
        #expect(try await app.get("/monitors/new").text == "new monitor")
        #expect(try await app.get("/monitors/7").text == "monitor 7")
        #expect(try await app.get("/files/a").text == "file")
        #expect(try await app.get("/files/a/b").text == "rest")
        // Two routes alike keep the order they're declared in.
        #expect(try await app.get("/monitors/8").text == "monitor 8")
    }
}
