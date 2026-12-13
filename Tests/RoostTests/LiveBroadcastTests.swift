import Foundation
import NexusTest
import Testing
@testable import Roost
@testable import RoostTest

@Suite("Live broadcasts from the domain")
struct LiveBroadcastTests {
    @Test func explicitMessageNamesAreStableAndExistingTagsAreUnchanged() {
        enum First: LiveBroadcastMessage {
            static let broadcastName = "room.changed.v1"
            case changed
        }
        enum Renamed: LiveBroadcastMessage {
            static let broadcastName = "room.changed.v1"
            case changed
        }
        #expect(liveBroadcastName(First.self) == "named:room.changed.v1")
        #expect(liveBroadcastName(First.self) == liveBroadcastName(Renamed.self))
        #expect(liveBroadcastName(Room.Info.self) == String(reflecting: Room.Info.self))
    }

    @Test func topicRegistrationLivesAsLongAsTheConnectedState() throws {
        let listeners = LiveListeners()
        let conn = TestConnection.build()
        var registration = listeners.register("page", topics: ["one", "one", "two"])
        let first = try #require(listeners.open("page", conn: conn))
        let second = try #require(listeners.open("page", conn: conn))
        listeners.close("page", token: first)
        #expect(listeners.streams(listeningTo: "one").count == 1)
        listeners.close("page", token: second)
        #expect(listeners.streams(listeningTo: "one").isEmpty)
        #expect(listeners.open("page", conn: conn) != nil)
        #expect(listeners.streams(listeningTo: "two").count == 1)
        withExtendedLifetime(registration) {}
        registration = nil
        #expect(listeners.streams(listeningTo: "two").isEmpty)
        #expect(listeners.open("page", conn: conn) == nil)
    }

    /// A page the browser only displays: it handles no events.
    fileprivate struct Board: LivePage {
        func mount(_ conn: Connection, context: LiveContext) async throws -> Int { 0 }
        func render(_ count: Int) -> ESWLiveRender { #live("<p>{count}</p>") }
    }

    @Test func aPageWithoutEventsRefusesThem() async throws {
        let conn = Connection(request: HTTPRequest(method: .post, scheme: "https", authority: "example.test", path: "/"))
        await #expect(throws: LiveError.invalidEvent) {
            try await LiveRequest.withConnection(conn) {
                _ = try await Board().handleEvent(LiveEvent(name: "click"), state: 0)
            }
        }
    }

    fileprivate struct Room: LivePage {
        enum Info: Sendable, Codable { case said(String) }
        func mount(_ conn: Connection, context: LiveContext) async throws -> [String] { [] }
        func handleEvent(_ event: LiveEvent, state: [String], conn: Connection) async throws -> [String] {
            if event.name == "say", let text = event.value("text") {
                await conn.pubSub.broadcast(Info.said(text), to: "room:lobby")
            }
            return state
        }
        // Even an explicit ESW event handler cannot intercept a server message.
        func handleEvent(_ event: LiveEvent, state: [String]) async throws -> [String] {
            #expect(event.name != LiveRequest.infoEvent)
            let conn = try #require(LiveRequest.connection)
            return try await handleEvent(event, state: state, conn: conn)
        }
        func topics(_ conn: Connection, context: LiveContext, state: [String]) async throws -> [String] {
            #expect(context.isConnected)
            await Task.yield()
            return state.isEmpty ? ["room:lobby"] : []
        }
        func handleInfo(_ info: Info, state: [String], conn: Connection) async throws -> [String] {
            guard case .said(let text) = info else { return state }
            return state + [text]
        }
        func render(_ state: [String]) -> ESWLiveRender {
            #live("<p>{state.joined(separator: \", \")}</p>")
        }
    }

    /// The same JSON as `Room.Info`, under another type.
    fileprivate enum Lookalike: Sendable, Codable { case said(String) }

    private struct ForwardingWriter: ResponseBodyWriter {
        let packets: AsyncStream<String>.Continuation
        mutating func write(_ data: Data) async throws { packets.yield(String(decoding: data, as: UTF8.self)) }
    }

    private func request(_ path: String = "/", method: HTTPRequest.Method = .get, session: [String: String]? = [:],
                         headers: [String: String] = [:], body: Data? = nil, pubSub: any RoostPubSub) -> Connection {
        var fields = HTTPFields()
        for (name, value) in headers { fields[HTTPField.Name(name)!] = value }
        return TestConnection.build(method: method, path: path, body: body.map { .buffered($0) } ?? .empty, headers: fields)
            .assign(RoostSessionKey.self, value: MemorySessionStore())
            .assign(key: Connection.sessionKey, value: session ?? [:])
            .assign(PubSubKey.self, value: pubSub)
    }

    private func instance(_ conn: Connection) throws -> String {
        guard case .buffered(let data) = conn.responseBody else { throw LiveError.notFound }
        return String(try #require(String(decoding: data, as: UTF8.self).firstMatch(of: #/data-esw-id="([^"]+)"/#)).output.1)
    }

    /// Renders a page of `live` and opens its stream, past the initial snapshot.
    private func open(_ live: LiveRoute<Room>, pubSub: any RoostPubSub) async throws
        -> (page: Connection, packets: AsyncStream<String>.Iterator, streaming: Task<Void, any Error>) {
        let page = try await live.render(request(pubSub: pubSub))
        let stream = try await Router { live.routes }(request("/_live/\(try instance(page))/stream",
                                                              session: page.session, pubSub: pubSub))
        guard case .producer(let produce) = stream.responseBody else { throw LiveError.notConnected }
        let (packets, continuation) = AsyncStream<String>.makeStream()
        let streaming = Task {
            var writer: any ResponseBodyWriter = ForwardingWriter(packets: continuation)
            try await produce(&writer)
        }
        var received = packets.makeAsyncIterator()
        _ = await received.next()
        return (page, received, streaming)
    }

    private func next(_ packets: inout AsyncStream<String>.Iterator, containing text: String) async -> String {
        var packet = ""
        while !packet.contains(text), let next = await packets.next() { packet = next }
        return packet
    }

    @Test(.timeLimit(.minutes(1)))
    func aBroadcastReachesThePagesOfItsInfoTypeOnTheTopic() async throws {
        let pubSub = PubSub.inMemory()
        let registry = LiveRegistry(pubSub: pubSub)
        let live = LiveRoute(Room())
        registry.register(live)
        var (_, packets, streaming) = try await open(live, pubSub: pubSub)

        await pubSub.broadcast(Lookalike.said("impostor"), to: "room:lobby")
        await pubSub.broadcast(Room.Info.said("elsewhere"), to: "room:kitchen")
        await pubSub.broadcast(Room.Info.said("hello"), to: "room:lobby")
        #expect(await next(&packets, containing: "hello").contains("hello"))
        await pubSub.broadcast(Room.Info.said("done"), to: "room:lobby")
        let last = await next(&packets, containing: "done")
        #expect(!last.contains("impostor") && !last.contains("elsewhere"))

        await registry.shutdown()
        try await streaming.value
    }

    @Test(.timeLimit(.minutes(1)))
    func thePageWhoseHandlerBroadcastsIsSkipped() async throws {
        let pubSub = PubSub.inMemory()
        let registry = LiveRegistry(pubSub: pubSub)
        let live = LiveRoute(Room())
        registry.register(live)
        var speaker = try await open(live, pubSub: pubSub)
        var listener = try await open(live, pubSub: pubSub)

        let said = try await Router { live.routes }(request("/_live/\(try instance(speaker.page))/event", method: .post,
            session: speaker.page.session,
            headers: ["Content-Type": "application/json", "X-CSRF-Token": speaker.page.csrfToken],
            body: try JSONEncoder().encode(LiveEvent(name: "say", values: ["text": ["hi"]], baseRevision: 1)),
            pubSub: pubSub))
        #expect(said.response.status == .ok)
        #expect(await next(&listener.packets, containing: "hi").contains("hi"))
        await pubSub.broadcast(Room.Info.said("done"), to: "room:lobby")
        #expect(!(await next(&speaker.packets, containing: "done")).contains("hi"))

        await registry.shutdown()
        try await speaker.streaming.value
        try await listener.streaming.value
    }

    @Test(.timeLimit(.minutes(1)))
    func registriesThatShareAPubSubBehaveAsTwoServers() async throws {
        let pubSub = PubSub.inMemory()
        let first = LiveRegistry(pubSub: pubSub)
        let second = LiveRegistry(pubSub: pubSub)
        let firstRoute = LiveRoute(Room())
        let secondRoute = LiveRoute(Room())
        first.register(firstRoute)
        second.register(secondRoute)
        var (_, packets, streaming) = try await open(secondRoute, pubSub: pubSub)

        await pubSub.broadcast(Room.Info.said("hello"), to: "room:lobby")
        #expect(await next(&packets, containing: "hello").contains("hello"))

        await first.shutdown()
        await second.shutdown()
        try await streaming.value
    }

    @Test func shutdownClosesTheHostsAndStopsListening() async throws {
        let pubSub = InMemoryPubSub()
        let registry = LiveRegistry(pubSub: pubSub)
        let live = LiveRoute(Room())
        registry.register(live)
        _ = try await live.render(request(pubSub: pubSub))
        #expect(await live.host.count == 1)
        await registry.shutdown()
        #expect(await live.host.count == 0)
        await #expect(throws: LiveError.self) { try await live.render(request(pubSub: pubSub)) }
    }

    private struct QuietApp: RoostApp {
        @RouteBuilder var routes: [Route] {
            GET("/") { conn in
                await conn.pubSub.broadcast("hello", to: "anyone")
                return conn.respond(status: .noContent)
            }
        }
    }

    @Test func connPubSubWorksInAnAppWithoutAPubSub() async throws {
        let app = try await TestApp(QuietApp.self, database: .some(nil))
        #expect(app.pubSub is InMemoryPubSub)
        #expect(try await app.get("/").status == .noContent)
        await app.shutdown()
    }
}
