import Foundation
import HTTPTypes
import Nexus
import NexusRouter
import NexusTest
import Roost
import Spectro

// MARK: - PresenceAccessor

/// Provides access to the presence list for a given `ChannelRegistry`.
/// Obtained via `TestApp.presence`.
public struct PresenceAccessor: Sendable {
    private let registry: ChannelRegistry

    init(registry: ChannelRegistry) {
        self.registry = registry
    }

    /// Returns the current presence list for the given topic, sorted by `online_at`.
    public func list(_ topic: String) async -> [PresenceEntry] {
        registry.listPresence(topic: topic)
    }
}

// MARK: - Shared channel registry per App type

/// Thread-safe storage for per-App.Type channel registries.
/// Allows multiple `TestApp<ChatApp>` instances to share the same `ChannelRegistry`
/// so sockets from different instances can exchange broadcasts.
private enum SharedChannelRegistry {
    nonisolated(unsafe) static var lock = NSLock()
    nonisolated(unsafe) static var registries: [ObjectIdentifier: ChannelRegistry] = [:]

    static func registry(for typeID: ObjectIdentifier, router: ChannelRouter) -> ChannelRegistry {
        lock.withLock {
            if let existing = registries[typeID] { return existing }
            let r = ChannelRegistry(router: router)
            registries[typeID] = r
            return r
        }
    }
}

// MARK: - TestApp

/// A test harness that runs requests through a ``/Roost/RoostApp`` pipeline
/// without starting a server.
///
/// For a database-free application named `HelloApp`:
///
/// ```swift
/// @Test func homeResponds() async throws {
///     let app = try await TestApp(HelloApp.self, database: .some(nil))
///     let response = try await app.get("/")
///     #expect(response.status == .ok)
///     await app.shutdown()
/// }
/// ```
public struct TestApp<App>: Sendable {

    /// The app's full pipeline, as `main()` serves it.
    let plug: Plug
    private let ownedClient: SpectroClient?

    /// The PubSub adapter injected into the pipeline: the app's, or an
    /// in-memory one when the app has none. It's never `nil`.
    /// Use this in tests to subscribe or broadcast directly.
    public let pubSub: (any RoostPubSub)?

    /// The live pages the app's routes serve, which ``shutdown()`` stops.
    private let live: LiveRegistry

    /// The channel registry shared across all `TestApp<App>` instances.
    /// Use `app.channels.broadcast(topic:event:payload:)` to push server-initiated events.
    public let channels: ChannelRegistry

    /// Provides access to the presence list for this app's channel registry.
    public var presence: PresenceAccessor { PresenceAccessor(registry: channels) }

    /// Socket assigns injected into every `ChannelSocket` created via `connectSocket`.
    public let socketAssigns: SocketAssigns

    /// The key-value store behind `conn.store`, for setting up or checking values.
    ///
    /// It's a fresh `MemoryKeyValueStore` for each test app unless the
    /// initializer receives one, whatever `RoostApp.store` says, so
    /// tests don't share state or need a server.
    public let store: any KeyValueStore

    /// The in-memory job queue for this test app.
    /// Use `app.jobs.pending(_:)`, `app.jobs.discarded(_:)`, and `app.jobs.failedAttempts(_:)` to inspect state.
    /// When `RoostApp.jobs` is a `PostgresJobQueue`, it accepts only the job types that queue lists or the app
    /// schedules, as the server does.
    public let jobs: InMemoryJobQueue

    /// The mails this app sent, through `conn.mailer`. Each test app has its
    /// own, whatever `RoostApp.mailer` says, so tests don't send mail or see
    /// each other's.
    ///
    /// ```swift
    /// _ = try await app.post("/users", form: ["email": "ada@example.com"])
    /// let sent = await app.mailbox.sentEmails
    /// #expect(sent.map(\.to) == ["ada@example.com"])
    /// ```
    public let mailbox: TestDelivery
    /// The app's ``RoostApp/maxRequestBodySize``, which the server applies before routing.
    private let maxRequestBodySize: Int

    /// The channel router from the app (for creating `TestChannelSocket` instances).
    private let channelRouter: ChannelRouter

    /// The app's routes, which ``unroutedLinks(in:)`` matches links against.
    let routes: [Route]

    /// The `Roost.env` requests run in, `.test` unless the initializer received another.
    public let environment: Environment

    /// Creates a test harness for the given app type.
    ///
    /// Builds the same pipeline as `main()` but skips server boot.
    ///
    /// - Parameters:
    ///   - type: The `RoostApp` type to test.
    ///   - database: Override database config. Pass `.some(nil)` for no DB, or omit to use the app's default.
    ///   - assigns: Socket assigns to inject into every socket created via `connectSocket(_:)`.
    ///   - runJobsInline: When `true` (default), jobs execute synchronously inside `push()`. Set to `false` to inspect the queue without executing.
    ///   - repository: A caller-owned repository, usually from `withTestDatabase`. Skips creating a database client: requests get it from `conn.repo()` and jobs from `context.repo()`, and `JobContext.spectro` is `nil`.
    ///   - store: The store behind `conn.store`. Defaults to a new `MemoryKeyValueStore`.
    ///   - environment: The `Roost.env` the app is built and served in. Defaults to `.test`. Pass `.prod`
    ///     to check that a route the app declares only outside production answers 404.
    public init(
        _ type: App.Type, database: Database?? = nil, assigns: SocketAssigns = [:],
        runJobsInline: Bool = true, repository: (any Repo)? = nil, store: (any KeyValueStore)? = nil,
        environment: Environment = .test
    ) async throws where App: RoostApp {
        self = try await Roost.$environmentOverride.withValue(environment) {
            let app = App()
            app.configure(for: environment)
            return try await Self(configured: app, database: database, assigns: assigns,
                                  runJobsInline: runJobsInline, repository: repository, store: store,
                                  environment: environment)
        }
    }

    private init(
        configured app: App, database: Database??, assigns: SocketAssigns, runJobsInline: Bool,
        repository: (any Repo)?, store: (any KeyValueStore)?, environment: Environment
    ) async throws where App: RoostApp {
        self.environment = environment
        // PubSub setup (call once to get a stable shared instance)
        let pubSubAdapter = app.pubSub

        // Channel setup — shared registry per App.Type so cross-instance broadcasts work
        let router = app.channels
        let registry = SharedChannelRegistry.registry(
            for: ObjectIdentifier(App.self),
            router: router
        )
        self.channels = registry
        self.channelRouter = router
        self.socketAssigns = assigns

        // Job queue setup — always use an in-memory queue in tests
        let jobQueue = InMemoryJobQueue(runInline: runJobsInline)
        let schedule = app.scheduledJobs
        jobQueue.registerSchedule(schedule)
        // As on the server, a job the app's PostgreSQL queue doesn't list can't be pushed.
        if let queue = app.jobs as? PostgresJobQueue {
            try jobQueue.accept(queue.registeredJobs(scheduling: schedule))
        }
        self.jobs = jobQueue

        // As in `main()`: jobs get the PubSub of requests, and their mail goes to the mailbox.
        let pubSub = pubSubAdapter ?? InMemoryPubSub()
        let mailbox = TestDelivery()
        self.mailbox = mailbox
        self.maxRequestBodySize = app.maxRequestBodySize
        jobQueue.pubSub = pubSub
        jobQueue.mailer = mailbox
        // A job that reads through `context.repo()` joins the test's transaction.
        jobQueue.repository = repository

        // Database setup
        var spectro: SpectroClient?
        let dbConfig = database ?? app.database
        if let dbConfig, repository == nil {
            let client = try SpectroClient(configuration: dbConfig.spectroConfiguration())
            spectro = client
            // As in `main()`: jobs see the app's database.
            jobQueue.spectro = client
            do { try await app.willStart(spectro: client) }
            catch {
                await client.shutdown()
                throw error
            }
        }

        let store = store ?? MemoryKeyValueStore()
        self.store = store
        self.ownedClient = spectro
        let pipeline = roost_applicationPipeline(app, spectro: spectro, repository: repository, store: store,
            mailer: mailbox, channels: registry, jobs: jobQueue, pubSub: pubSub)
        self.plug = pipeline.plug
        self.routes = pipeline.routes
        self.pubSub = pipeline.pubSub
        self.live = pipeline.live
    }

    /// Closes the app's live pages, and a database client created by this
    /// harness. Injected repositories are caller-owned.
    public func shutdown() async {
        await live.shutdown()
        await ownedClient?.shutdown()
    }

    // MARK: - Channel Methods

    /// Creates an in-process channel socket for the app's channels.
    ///
    /// An app has one socket, so `path` isn't checked: any value connects to it.
    /// The socket is pre-loaded with the `assigns` provided at `TestApp` init time.
    /// Use the returned `TestChannelSocket` to join topics, push events, and receive broadcasts.
    public func connectSocket(_ path: String) async throws -> TestChannelSocket {
        let socket = ChannelSocket(assigns: socketAssigns, registry: channels)
        return TestChannelSocket(socket: socket, registry: channels, router: channelRouter)
    }

    // MARK: - SSE Methods

    /// Connects to an SSE endpoint, establishes the subscription, then runs `action`,
    /// and collects `count` events before disconnecting.
    ///
    /// Uses the `assigns` injected at `TestApp` init time (e.g. `currentUser`).
    /// Stream routes subscribe before returning. For a producer, action runs on
    /// the first write. Send a comment or snapshot once the subscription is ready.
    ///
    /// ```swift
    /// let events = try await app.collectSSE("/live/orders", count: 1) {
    ///     await MyApp.broadcaster.publish(event)
    /// }
    /// ```
    public func collectSSE(
        _ path: String,
        count: Int,
        timeout: Duration = .seconds(5),
        then action: @escaping @Sendable () async throws -> Void = {}
    ) async throws -> [ServerSentEvent] {
        var conn = TestConnection.build(method: .get, path: path, body: .empty, headers: HTTPFields())

        for (key, value) in socketAssigns {
            conn = conn.assign(key: key, value: value)
        }

        // Run the route — subscription is established inside the handler.
        var result = try await Roost.$environmentOverride.withValue(environment) { try await plug(conn) }
        result = result.runBeforeSend()

        guard count > 0 else { return [] }
        let chunks: AsyncThrowingStream<Data, any Error>
        let producer: Task<Void, Never>?
        switch result.responseBody {
        case .stream(let stream):
            chunks = stream
            producer = nil
        case .producer(let produce):
            let (stream, continuation) = AsyncThrowingStream<Data, any Error>.makeStream()
            chunks = stream
            producer = Task {
                var writer: any ResponseBodyWriter = SSETestWriter(output: continuation)
                do {
                    try await produce(&writer)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        default:
            return []
        }
        defer { producer?.cancel() }

        return try await withThrowingTaskGroup(of: [ServerSentEvent].self) { group in
            defer { group.cancelAll() }
            group.addTask {
                var needsAction = producer != nil
                if !needsAction { try await action() }
                var collected: [ServerSentEvent] = []
                var frame = Data()
                var previousWasCR = false
                for try await chunk in chunks {
                    if needsAction {
                        try await action()
                        needsAction = false
                    }
                    // Normalize line endings before scanning for a blank line. A
                    // write may split a CRLF, a UTF-8 scalar or a whole event.
                    for byte in chunk {
                        let afterCR = previousWasCR
                        previousWasCR = byte == 13
                        if afterCR && byte == 10 { continue }
                        let normalized: UInt8 = previousWasCR ? 10 : byte
                        if normalized == 10 && frame.last == 10 {
                            if let event = ServerSentEvent.parse(frame) {
                                collected.append(event)
                                if collected.count == count { return collected }
                            }
                            frame.removeAll(keepingCapacity: true)
                        } else {
                            frame.append(normalized)
                        }
                    }
                }
                return collected
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                return []
            }
            return try await group.next() ?? []
        }
    }

    // MARK: - Request Methods

    /// Sends a HEAD request through the pipeline (returns headers, no body).
    public func head(
        _ path: String,
        headers: [String: String] = [:],
        assigns: [String: any Sendable] = [:],
        session: [String: String]? = nil
    ) async throws -> TestResponse {
        try await request(method: .head, path: path, headers: headers, assigns: assigns, session: session)
    }

    /// Sends a GET request through the pipeline.
    public func get(
        _ path: String,
        headers: [String: String] = [:],
        assigns: [String: any Sendable] = [:],
        session: [String: String]? = nil
    ) async throws -> TestResponse {
        try await request(method: .get, path: path, headers: headers, assigns: assigns, session: session)
    }

    /// Sends a POST request with a JSON body through the pipeline.
    public func post(
        _ path: String,
        json: any Encodable & Sendable,
        headers: [String: String] = [:],
        assigns: [String: any Sendable] = [:],
        session: [String: String]? = nil
    ) async throws -> TestResponse {
        let data = try JSONEncoder().encode(json)
        var h = headers
        h["Content-Type"] = "application/json"
        return try await request(method: .post, path: path, body: data, headers: h, assigns: assigns, session: session)
    }

    /// Sends a PUT request with a JSON body through the pipeline.
    public func put(
        _ path: String,
        json: any Encodable & Sendable,
        headers: [String: String] = [:],
        assigns: [String: any Sendable] = [:],
        session: [String: String]? = nil
    ) async throws -> TestResponse {
        let data = try JSONEncoder().encode(json)
        var h = headers
        h["Content-Type"] = "application/json"
        return try await request(method: .put, path: path, body: data, headers: h, assigns: assigns, session: session)
    }

    /// Sends a DELETE request through the pipeline.
    public func delete(
        _ path: String,
        headers: [String: String] = [:],
        assigns: [String: any Sendable] = [:],
        session: [String: String]? = nil
    ) async throws -> TestResponse {
        try await request(method: .delete, path: path, headers: headers, assigns: assigns, session: session)
    }

    /// Sends a request with the given method through the pipeline.
    public func request(
        method: HTTPRequest.Method,
        path: String,
        body: Data? = nil,
        headers: [String: String] = [:],
        assigns: [String: any Sendable] = [:],
        session: [String: String]? = nil
    ) async throws -> TestResponse {
        var fields = HTTPFields()
        for (key, value) in headers {
            if let name = HTTPField.Name(key) {
                fields[name] = value
            }
        }

        // The server stops reading a larger body before it routes the request.
        if let body, body.count > maxRequestBodySize {
            return TestResponse(status: .contentTooLarge, headers: [:], body: Data())
        }
        let requestBody: RequestBody = body.map { .buffered($0) } ?? .empty

        var conn = TestConnection.build(
            method: method,
            path: path,
            body: requestBody,
            headers: fields
        )

        // Inject assigns
        for (key, value) in assigns {
            conn = conn.assign(key: key, value: value)
        }

        // Inject session
        if let session {
            conn = conn.assign(TestSessionSeedKey.self, value: session)
                .assign(key: Connection.sessionKey, value: session)
        }

        // Run pipeline
        var result = try await Roost.$environmentOverride.withValue(environment) { try await plug(conn) }
        result = result.runBeforeSend()

        // Extract response
        let responseData: Data
        switch result.responseBody {
        case .empty:
            responseData = Data()
        case .buffered(let data):
            responseData = data
        case .stream(let stream):
            // An SSE stream never finishes: read it with collectSSE.
            if result.isEventStream { return TestResponse(status: result.response.status, headers: result.response.headerFields, body: Data()) }
            responseData = try await Self.collectBody(timeout: streamedBodyTimeout) {
                var data = Data()
                for try await chunk in stream { data.append(chunk) }
                return data
            }
        case .producer(let produce):
            if result.isEventStream { throw EventStreamResponseBody(path: path) }
            responseData = try await Self.collectBody(timeout: streamedBodyTimeout) {
                var writer: any ResponseBodyWriter = CollectingBodyWriter()
                try await produce(&writer)
                return (writer as? CollectingBodyWriter)?.data ?? Data()
            }
        }

        return TestResponse(
            status: result.response.status,
            headers: result.response.headerFields,
            body: responseData
        )
    }
}

/// How long a request waits for a streamed body, such as one sent with
/// `sendChunked` or `sendFile`, to finish.
private let streamedBodyTimeout: Duration = .seconds(10)

extension TestApp {
    fileprivate static func collectBody(
        timeout: Duration,
        _ read: @escaping @Sendable () async throws -> Data
    ) async throws -> Data {
        try await withThrowingTaskGroup(of: Data?.self) { group in
            defer { group.cancelAll() }
            group.addTask { try await read() }
            group.addTask {
                try await Task.sleep(for: timeout)
                return nil
            }
            guard let data = try await group.next() ?? nil else { throw UnfinishedResponseBody(timeout: timeout) }
            return data
        }
    }
}

extension Connection {
    fileprivate var isEventStream: Bool {
        response.headerFields[.contentType]?.lowercased().hasPrefix("text/event-stream") == true
    }
}

private struct CollectingBodyWriter: ResponseBodyWriter {
    var data = Data()

    mutating func write(_ chunk: Data) async throws {
        try Task.checkCancellation()
        data.append(chunk)
    }
}

private struct UnfinishedResponseBody: Error, CustomStringConvertible {
    let timeout: Duration
    var description: String { "The streamed response body did not finish within \(timeout)." }
}

private struct EventStreamResponseBody: Error, CustomStringConvertible {
    let path: String
    var description: String { "\(path) answers with an event stream, which never finishes. Read it with collectSSE(_:count:)." }
}

private struct SSETestWriter: ResponseBodyWriter {
    let output: AsyncThrowingStream<Data, any Error>.Continuation

    mutating func write(_ data: Data) async throws {
        try Task.checkCancellation()
        if case .terminated = output.yield(data) { throw CancellationError() }
    }
}
