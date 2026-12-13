import Foundation
import NexusTest
import Testing
@testable import Roost
@testable import RoostTest

private actor Calls {
    var paths: [String] = []
    func record(_ path: String) { paths.append(path) }
}

/// A page without messages: its `Info` is `Never`.
private struct Counter: LivePage {
    struct State: Sendable { var count = 0; var room = ""; var filter = "" }
    func mount(_ conn: Connection, context: LiveContext) async throws -> State {
        State(room: context.parameters["room"] ?? "", filter: context.parameters["filter"] ?? "")
    }
    func handleEvent(_ event: LiveEvent, state: State, conn: Connection) async throws -> State {
        var next = state
        next.count += 1
        return next
    }
    func render(_ state: State) -> ESWLiveRender {
        #live("<p>room {state.room}, filter {state.filter}, count {state.count}</p>")
    }
}

private enum BoardNote: Sendable, Codable { case posted(String) }

private struct Board: LivePage {
    typealias Info = BoardNote
    func mount(_ conn: Connection, context: LiveContext) async throws -> [String] { [] }
    func handleEvent(_ event: LiveEvent, state: [String], conn: Connection) async throws -> [String] { state }
    func topics(_ conn: Connection, context: LiveContext) throws -> [String] { ["board"] }
    func handleInfo(_ info: BoardNote, state: [String], conn: Connection) async throws -> [String] {
        guard case .posted(let text) = info else { return state }
        return state + [text]
    }
    func render(_ state: [String]) -> ESWLiveRender {
        #live("<p>{state.joined(separator: \", \")}</p>")
    }
}

/// A page that keeps its page number in the URL, like a paginated list.
private struct Pager: LivePage {
    struct State: Sendable { var page = 0; var reader = "" }
    func mount(_ conn: Connection, context: LiveContext) async throws -> State { State() }
    func handleParams(_ location: LiveLocation, state: State, conn: Connection) async throws -> State {
        var next = state
        next.page = Int(location.value("page") ?? "1") ?? 1
        next.reader = conn.getReqHeader("X-Reader") ?? ""
        return next
    }
    func handleEvent(_ event: LiveEvent, state: State, conn: Connection) async throws -> State {
        try LiveNavigation.patch(to: "/items?page=\(state.page + 1)")
        return state
    }
    func render(_ state: State) -> ESWLiveRender {
        #live("<p>page {state.page} for {state.reader}</p>")
    }
    func title(_ state: State) -> String? { "Page \(state.page)" }
}

private struct PagerApp: RoostApp {
    let sessionStore: (any SessionStore)? = KeyValueSessionStore()
    var layout: HTMLLayout? { { _, title, content in "<title>\(title)</title>" + content } }
    @RouteBuilder var routes: [Route] {
        live("/items", Pager())
    }
}

/// Lets a request through only with `X-Allowed: yes`, as `requireAuth()` lets a signed-in reader through.
private let gate: Plug = { conn in
    conn.getReqHeader("X-Allowed") == "yes" ? conn : conn.redirect(to: "/login")
}

private struct AdminApp: RoostApp {
    static let calls = Calls()
    let sessionStore: (any SessionStore)? = KeyValueSessionStore()
    @RouteBuilder var routes: [Route] {
        scope("/admin", through: [gate]) {
            live("/rooms/:room", Counter(), title: "Room") { conn in
                await Self.calls.record(conn.requestPath)
                guard conn.getReqHeader("X-Authorized") != "no" else { throw LiveError.unauthorized }
            }
        }
        POST("/logout") { conn in
            await conn.invalidateLivePages()
            return conn.respond(status: .noContent)
        }
    }
}

private struct BoardApp: RoostApp {
    static let pubSub = PubSub.inMemory()
    var pubSub: (any RoostPubSub)? { Self.pubSub }
    let sessionStore: (any SessionStore)? = KeyValueSessionStore()
    @RouteBuilder var routes: [Route] {
        live("/", Board())
        POST("/notes") { conn in
            await conn.pubSub.broadcast(BoardNote.posted(conn.queryParams["text"] ?? ""), to: "board")
            return conn.respond(status: .noContent)
        }
    }
}

private struct TwoPagesApp: RoostApp {
    let sessionStore: (any SessionStore)? = KeyValueSessionStore()
    @RouteBuilder var routes: [Route] {
        live("/items", Pager())
        scope("/admin", through: [gate]) {
            live("/rooms/:room", Counter())
        }
    }
}

private struct PlainApp: RoostApp {
    @RouteBuilder var routes: [Route] {
        GET("/") { $0.respond(status: .ok) }
    }
}

private struct RefusingPage: LivePage {
    let error: LiveError
    func mount(_ conn: Connection, context: LiveContext) async throws -> Int { throw error }
    func render(_ state: Int) -> ESWLiveRender { #live("<p>{state}</p>") }
}

private struct RestrictedTopics: LivePage {
    func mount(_ conn: Connection, context: LiveContext) async throws -> Int { 1 }
    func topics(_ conn: Connection, context: LiveContext) throws -> [String] { throw LiveError.unauthorized }
    func render(_ state: Int) -> ESWLiveRender { #live("<p>private</p>") }
}

private struct RefusingApp: RoostApp {
    let sessionStore: (any SessionStore)? = KeyValueSessionStore()
    @RouteBuilder var routes: [Route] {
        live("/forbidden", RefusingPage(error: .unauthorized))
        live("/restricted", RestrictedTopics())
        live("/missing", RefusingPage(error: .notFound))
    }
}

@Suite("Live pages in one line")
struct LivePageRouteTests {
    @Test func initialRenderUsesLiveStatuses() async throws {
        let app = try await TestApp(RefusingApp.self)
        #expect(try await app.get("/forbidden").status == .forbidden)
        #expect(try await app.get("/restricted").status == .forbidden)
        #expect(try await app.get("/missing").status == .notFound)
        await app.shutdown()
    }

    @Test func routedViewsPreserveTheESWRenderCache() async throws {
        struct Cached: CachedInteractive {
            func mount(_ context: LiveContext) async throws -> Int { 1 }
            func handleEvent(_ event: LiveEvent, state: Int) async throws -> Int { state + 1 }
            func render(_ state: Int, cache: inout LiveRenderCache) -> ESWLiveRender {
                cache.fragment("count", input: state) { count in #live("<p>{count}</p>") }
            }
            func render(_ state: Int) -> ESWLiveRender { #live("<p>uncached</p>") }
        }
        let session = try await LiveSession(view: RoutedLiveView(base: Cached()))
        #expect(await session.html == "<p>1</p>")
        await session.close()
    }

    private struct ForwardingWriter: ResponseBodyWriter {
        let packets: AsyncStream<String>.Continuation
        mutating func write(_ data: Data) async throws { packets.yield(String(decoding: data, as: UTF8.self)) }
    }

    /// A rendered page: its cookies, CSRF token and transport URLs.
    private struct Page {
        let html: String
        let cookie: String
        let csrf: String
        let stream: String
        let event: String
        let script: String

        init(_ response: TestResponse) throws {
            html = response.text
            cookie = response.headers[values: .setCookie].compactMap { $0.split(separator: ";").first }.joined(separator: "; ")
            func attribute(_ pattern: Regex<(Substring, Substring)>) throws -> String {
                String(try #require(response.text.firstMatch(of: pattern)).output.1)
            }
            csrf = try attribute(#/data-esw-csrf="([^"]+)"/#)
            stream = try attribute(#/data-esw-stream="([^"]+)"/#)
            event = try attribute(#/data-esw-event="([^"]+)"/#)
            script = try attribute(#/<script type="module" src="([^"]+)"/#)
        }
    }

    /// Sends a request through the app's whole pipeline and returns its connection,
    /// whose body can be a stream.
    private func send<App: RoostApp>(_ app: TestApp<App>, _ path: String, cookie: String,
                                     headers: [String: String] = [:]) async throws -> Connection {
        var fields = HTTPFields()
        fields[.cookie] = cookie
        for (name, value) in headers { fields[HTTPField.Name(name)!] = value }
        let conn = TestConnection.build(method: .get, path: path, body: .empty, headers: fields)
        return try await Roost.$environmentOverride.withValue(.test) { try await app.plug(conn) }
    }

    private func event<App: RoostApp>(_ app: TestApp<App>, _ page: Page, revision: Int,
                                      headers: [String: String] = [:]) async throws -> TestResponse {
        var headers = headers
        headers["Cookie"] = page.cookie
        headers["X-CSRF-Token"] = page.csrf
        headers["Content-Type"] = "application/json"
        return try await app.request(method: .post, path: page.event,
            body: try JSONEncoder().encode(LiveEvent(name: "increment", baseRevision: revision)), headers: headers)
    }

    /// Opens the page's stream, past its initial snapshot.
    private func open<App: RoostApp>(_ app: TestApp<App>, _ page: Page, headers: [String: String] = [:]) async throws
        -> (packets: AsyncStream<String>.Iterator, streaming: Task<Void, any Error>) {
        let stream = try await send(app, page.stream, cookie: page.cookie, headers: headers)
        guard case .producer(let produce) = stream.responseBody else { throw LiveError.notConnected }
        let (packets, continuation) = AsyncStream<String>.makeStream()
        let streaming = Task {
            var writer: any ResponseBodyWriter = ForwardingWriter(packets: continuation)
            try await produce(&writer)
            continuation.finish()
        }
        var received = packets.makeAsyncIterator()
        _ = await received.next()
        return (received, streaming)
    }

    private let allowed = ["X-Allowed": "yes"]

    @Test(.timeLimit(.minutes(1)))
    func aScopedPageServesItsTransportUnderTheRequestPath() async throws {
        let app = try await TestApp(AdminApp.self, database: .some(nil))
        let response = try await app.get("/admin/rooms/lobby?room=kitchen&filter=unread", headers: allowed)
        #expect(response.status == .ok)
        // A path parameter wins over a query parameter of the same name.
        #expect(response.text.contains("room lobby, filter unread, count 0"))
        let page = try Page(response)
        let id = try #require(page.stream.firstMatch(of: #/_live/([^/]+)/stream/#)).output.1
        #expect(page.stream == "/admin/rooms/lobby/_live/\(id)/stream")
        #expect(page.event == "/admin/rooms/lobby/_live/\(id)/event")
        // Every page loads one client, so the app's scripts can import it.
        #expect(page.script == "/_live/assets/esw-live.js")

        let script = try await app.get(page.script, headers: allowed)
        #expect(script.status == .ok && script.text.contains("LiveClient"))
        let stream = try await send(app, page.stream, cookie: page.cookie, headers: allowed)
        #expect(stream.response.headerFields[.contentType]?.hasPrefix("text/event-stream") == true)
        let result = try await event(app, page, revision: 1, headers: allowed)
        #expect(result.status == .ok)
        #expect(result.text.contains("\"revision\":2"))
        await app.shutdown()
    }

    @Test func theRouteTableListsThePageAndItsTransport() {
        #expect(AdminApp().roost_routeTable == """
            GET   /admin/rooms/:room
            GET   /admin/rooms/:room/_live/:live_id/stream
            POST  /admin/rooms/:room/_live/:live_id/event
            POST  /logout
            GET   /_live/assets/:live_asset
            """)
    }

    @Test func everyPageLoadsTheOneClientTheAppServes() async throws {
        #expect(TwoPagesApp().roost_routeTable.components(separatedBy: "/_live/assets/").count == 2)
        #expect(!PlainApp().roost_routeTable.contains("/_live/"))
        let app = try await TestApp(TwoPagesApp.self, database: .some(nil))
        let items = try Page(try await app.get("/items"))
        let room = try Page(try await app.get("/admin/rooms/lobby", headers: allowed))
        #expect(items.script == "/_live/assets/esw-live.js" && room.script == items.script)
        // An app's hooks script imports the module the pages run, from the same URL.
        let script = try await app.get("/_live/assets/esw-live.js")
        #expect(script.status == .ok && script.text.contains("registerHooks"))
        #expect(script.headers[.contentType] == "text/javascript; charset=utf-8")
        #expect(try await app.get("/_live/assets/unknown.js").status == .notFound)
        await app.shutdown()
    }

    @Test func anAppWithoutLivePagesServesNoClient() async throws {
        let app = try await TestApp(PlainApp.self, database: .some(nil))
        #expect(try await app.get("/_live/assets/esw-live.js").status == .notFound)
        await app.shutdown()
    }

    @Test func aScopePlugThatHaltsATransportRequestKeepsTheEventFromRunning() async throws {
        let app = try await TestApp(AdminApp.self, database: .some(nil))
        let page = try Page(try await app.get("/admin/rooms/lobby", headers: allowed))
        _ = try await send(app, page.stream, cookie: page.cookie, headers: allowed)

        // The client's EventSource follows the redirect to an HTML page, which
        // isn't an event stream, so the page expires.
        let stream = try await send(app, page.stream, cookie: page.cookie)
        #expect(stream.response.status == .seeOther)
        #expect(stream.response.headerFields[.contentType]?.hasPrefix("text/event-stream") != true)
        // Its fetch follows the redirect too, and an answer that isn't JSON
        // never applies: the client resynchronizes, and the stream expires.
        let halted = try await event(app, page, revision: 1)
        #expect(halted.status == .seeOther)
        #expect(halted.headers[.location] == "/login")
        // The handler didn't run: the next event still starts from revision 1.
        let result = try await event(app, page, revision: 1, headers: allowed)
        #expect(result.status == .ok)
        #expect(result.text.contains("\"revision\":2"))
        await app.shutdown()
    }

    @Test func authorizeRunsOnThePageAndItsTwoTransportRoutes() async throws {
        let app = try await TestApp(AdminApp.self, database: .some(nil))
        let page = try Page(try await app.get("/admin/rooms/authorized", headers: allowed))
        var refused = allowed
        refused["X-Authorized"] = "no"
        #expect(try await app.get("/admin/rooms/authorized", headers: refused).status != .ok)
        #expect(try await send(app, page.stream, cookie: page.cookie, headers: refused).response.status == .forbidden)
        #expect(try await event(app, page, revision: 1, headers: refused).status == .forbidden)
        let paths = await AdminApp.calls.paths.filter { $0.hasPrefix("/admin/rooms/authorized") }
        #expect(Set(paths) == ["/admin/rooms/authorized", String(page.stream.split(separator: "?")[0]), page.event])
        // The client is the same public script for every page: no scope plug or `authorize` runs for it.
        #expect(try await app.get(page.script).status == .ok)
        await app.shutdown()
    }

    @Test(.timeLimit(.minutes(1)))
    func invalidateLivePagesClosesAnOpenStream() async throws {
        let app = try await TestApp(AdminApp.self, database: .some(nil))
        let page = try Page(try await app.get("/admin/rooms/lobby", headers: allowed))
        let (_, streaming) = try await open(app, page, headers: allowed)
        _ = try await app.request(method: .post, path: "/logout", headers: ["Cookie": page.cookie])
        try await streaming.value // Finishes, instead of waiting for a heartbeat.
        #expect(try await send(app, page.stream, cookie: page.cookie, headers: allowed).response.status == .noContent)
        await app.shutdown()
    }

    @Test(.timeLimit(.minutes(1)))
    func shutdownClosesTheLivePages() async throws {
        let app = try await TestApp(AdminApp.self, database: .some(nil))
        let page = try Page(try await app.get("/admin/rooms/lobby", headers: allowed))
        let (_, streaming) = try await open(app, page, headers: allowed)
        await app.shutdown()
        try await streaming.value
        #expect(try await app.get("/admin/rooms/lobby", headers: allowed).status != .ok)
    }

    private func post<App: RoostApp>(_ app: TestApp<App>, _ page: Page, _ event: LiveEvent,
                                     headers: [String: String] = [:]) async throws -> TestResponse {
        var headers = headers
        headers["Cookie"] = page.cookie
        headers["X-CSRF-Token"] = page.csrf
        headers["Content-Type"] = "application/json"
        return try await app.request(method: .post, path: page.event, body: try JSONEncoder().encode(event), headers: headers)
    }

    private func dynamics(_ reply: TestResponse) throws -> [String: String]? {
        let update = try JSONSerialization.jsonObject(with: Data(reply.text.utf8)) as? [String: Any]
        return (update?["render"] as? [String: Any])?["dynamics"] as? [String: String]
    }

    @Test(.timeLimit(.minutes(1)))
    func aPageReadsItsURLInHandleParams() async throws {
        let app = try await TestApp(PagerApp.self, database: .some(nil))
        let response = try await app.get("/items?page=3", headers: ["X-Reader": "ada"])
        #expect(response.text.contains("page 3 for ada"))
        #expect(response.text.contains("<title>Page 3</title>"))
        let page = try Page(response)
        let (_, streaming) = try await open(app, page)

        // A link with esw-patch, or back and forward, sends the new URL.
        let params = LiveEvent(name: LiveLocation.paramsEvent, values: ["url": ["/items?page=5"]], baseRevision: 1)
        let moved = try await post(app, page, params, headers: ["X-Reader": "grace"])
        #expect(moved.status == .ok)
        // A reply carries the values that changed: the page number and the reader.
        #expect(try dynamics(moved) == ["0": "5", "1": "grace"])
        // And the title of the new state, which the browser puts in the tab.
        let update = try JSONSerialization.jsonObject(with: Data(moved.text.utf8)) as? [String: Any]
        #expect(update?["title"] as? String == "Page 5")
        await app.shutdown()
        try await streaming.value
    }

    @Test(.timeLimit(.minutes(1)))
    func aHandlerPatchReachesTheBrowserInTheReplyAndTheStream() async throws {
        let app = try await TestApp(PagerApp.self, database: .some(nil))
        let page = try Page(try await app.get("/items?page=2"))
        var (packets, streaming) = try await open(app, page)

        let reply = try await post(app, page, LiveEvent(name: "next", baseRevision: 1))
        let update = try JSONSerialization.jsonObject(with: Data(reply.text.utf8)) as? [String: Any]
        let navigation = update?["navigation"] as? [String: String]
        #expect(navigation == ["kind": "patch", "url": "/items?page=3"])
        #expect(try dynamics(reply) == ["0": "3"])

        var packet = ""
        while !packet.contains("navigation"), let next = await packets.next() { packet = next }
        #expect(packet.contains(#""url":"\/items?page=3""#) || packet.contains(#""url":"/items?page=3""#))
        await app.shutdown()
        try await streaming.value
    }

    @Test(.timeLimit(.minutes(1)))
    func twoPipelinesThatShareAPubSubBehaveAsTwoServers() async throws {
        let first = try await TestApp(BoardApp.self, database: .some(nil))
        let second = try await TestApp(BoardApp.self, database: .some(nil))
        let page = try Page(try await second.get("/"))
        #expect(page.stream.hasPrefix("/_live/"))
        var (packets, streaming) = try await open(second, page)

        #expect(try await first.request(method: .post, path: "/notes?text=hello").status == .noContent)
        var packet = ""
        while !packet.contains("hello"), let next = await packets.next() { packet = next }
        #expect(packet.contains("hello"))

        await first.shutdown()
        await second.shutdown()
        try await streaming.value
    }
}
