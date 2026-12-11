import Foundation
import Roost
@testable import RoostTest
import Testing

private struct LinkedApp: RoostApp {
    @RouteBuilder var routes: [Route] {
        GET("/posts") { $0.text("posts") }
        GET("/posts/:id") { $0.text("post") }
        POST("/posts") { $0.redirect(to: "/posts/1") }
        DELETE("/posts/:id") { $0.redirect(to: "/posts") }
        POST("/drafts") { $0.redirect(to: "/drafts/1") }
        scope("/admin") {
            GET("/stats") { $0.text("stats") }
        }
    }
}

/// Serves the directory a test binds to `publicDirectory` with `roost_staticFiles`.
private struct StaticApp: RoostApp {
    @TaskLocal static var publicDirectory = ""

    var plugs: [Plug] { [roost_staticFiles(from: Self.publicDirectory)] }

    @RouteBuilder var routes: [Route] {
        GET("/posts") { $0.text("posts") }
    }
}

/// Sends every request it doesn't know to the login page before routing, as
/// a `requireAuth()` in `plugs` does.
private struct GuardedApp: RoostApp {
    var plugs: [Plug] {
        [{ conn in conn.requestPath == "/posts" ? conn : conn.redirect(to: "/login").halted() }]
    }

    @RouteBuilder var routes: [Route] {
        GET("/posts") { $0.text("posts") }
    }
}

private func page(_ body: String, location: String? = nil) -> TestResponse {
    var headers = HTTPFields()
    if let location { headers[.location] = location }
    return TestResponse(status: location == nil ? .ok : .found, headers: headers, body: Data(body.utf8))
}

@Suite("Unrouted links")
struct UnroutedLinksTests {
    @Test("Links to routed paths, with a parameter, a query, a fragment or under a scope, all resolve")
    func routedLinks() async throws {
        let app = try await TestApp(LinkedApp.self, database: .some(nil))
        let response = page("""
            <a href="/posts">All</a> <a class="x" href="/posts/42">One</a>
            <a href="/posts?page=2&amp;sort=new#top">Next</a> <a href="/admin/stats">Stats</a>
            """)
        #expect(try await app.unroutedLinks(in: response) == [])
    }

    @Test("A misspelled path and a path served only for another method are reported")
    func unroutedLinks() async throws {
        let app = try await TestApp(LinkedApp.self, database: .some(nil))
        let response = page("""
            <a href="/post">Typo</a>
            <form method="post" action="/posts/42"><button>Go</button></form>
            <form action="/drafts"></form>
            """)
        #expect(try await app.unroutedLinks(in: response) == ["GET /post", "POST /posts/42", "GET /drafts"])
    }

    @Test("A form's hidden _method field names its method")
    func methodOverride() async throws {
        let app = try await TestApp(LinkedApp.self, database: .some(nil))
        let response = page("""
            <form method="post" action="/posts/42"><input type="hidden" name="_method" value="delete"></form>
            <form method="post" action="/posts/42"><input value="PATCH" name="_method" type="hidden"></form>
            <form method="post" action="/posts"><input type="hidden" name="_csrf_token" value="t"></form>
            """)
        #expect(try await app.unroutedLinks(in: response) == ["PATCH /posts/42"])
    }

    @Test("The Location header is checked as a GET")
    func location() async throws {
        let app = try await TestApp(LinkedApp.self, database: .some(nil))
        let created = try await app.request(method: .post, path: "/drafts")
        #expect(try await app.unroutedLinks(in: created) == ["GET /drafts/1"])
        #expect(try await app.unroutedLinks(in: page("", location: "/posts/1")) == [])
    }

    @Test("A file roost_staticFiles serves counts as routed")
    func staticFile() async throws {
        let directory = NSTemporaryDirectory() + "roost-unrouted-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: directory) }
        try "User-agent: *".write(toFile: directory + "/robots.txt", atomically: true, encoding: .utf8)
        try await StaticApp.$publicDirectory.withValue(directory) {
            let app = try await TestApp(StaticApp.self, database: .some(nil))
            let response = page(#"<a href="/robots.txt">Robots</a> <a href="/missing.txt">Missing</a>"#)
            #expect(try await app.unroutedLinks(in: response) == ["GET /missing.txt"])
        }
    }

    @Test("Other sites, anchors, mailto and relative links are skipped")
    func skipped() async throws {
        let app = try await TestApp(LinkedApp.self, database: .some(nil))
        let response = page("""
            <a href="https://example.com/x">Out</a> <a href="//cdn.example.com/x">CDN</a>
            <a href="#top">Top</a> <a href="mailto:me@example.com">Mail</a> <a href="edit">Edit</a>
            <link href="/missing.css" rel="stylesheet"> <form method="post"></form>
            """)
        #expect(try await app.unroutedLinks(in: response) == [])
    }

    @Test("Each unrouted target is reported once")
    func duplicates() async throws {
        let app = try await TestApp(LinkedApp.self, database: .some(nil))
        let response = page(#"<a href="/post">A</a> <a href="/post?x=1">B</a>"#, location: "/post")
        #expect(try await app.unroutedLinks(in: response) == ["GET /post"])
    }

    @Test("A GET a plug answers with a redirect before the router is reported")
    func redirectingPlug() async throws {
        let app = try await TestApp(GuardedApp.self, database: .some(nil))
        let response = page(#"<a href="/posts">Posts</a> <a href="/psots">Typo</a>"#)
        #expect(try await app.unroutedLinks(in: response) == ["GET /psots"])
    }
}
