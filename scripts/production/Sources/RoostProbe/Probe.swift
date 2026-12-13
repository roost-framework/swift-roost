import Roost
import Synchronization

// Observe actual state lifetime without reconnecting any pages or resetting idle timers.
private final class Counter: Sendable {
    static let instances = Mutex(0)
    let value: Int

    init(_ value: Int) {
        self.value = value
        Self.instances.withLock { $0 += 1 }
    }

    deinit { Self.instances.withLock { $0 -= 1 } }
}

private struct Room: LivePage {
    // Keep Room private. Its reflected name differs between processes.
    enum Info: LiveBroadcastMessage {
        static let broadcastName = "probe.room.v1"
        case increment
    }

    func mount(_ conn: Connection, context: LiveContext) async throws -> Counter { Counter(0) }
    func topics(_ conn: Connection, context: LiveContext) throws -> [String] { ["room"] }
    func handleInfo(_ info: Info, state: Counter, conn: Connection) async throws -> Counter {
        Counter(state.value + 1)
    }
    func render(_ state: Counter) -> ESWLiveRender { #live("<p>{state.value}</p>") }
}

// Leave a window to probe admission while the application finishes its services.
private struct Worker: Service {
    func run() async throws {
        try await gracefulShutdown()
        try await Task.sleep(for: .milliseconds(500))
    }
}

private actor Holds {
    var count = 0

    func run(_ repo: any Repo) async throws {
        count += 1
        defer { count -= 1 }
        _ = try await repo.executeRawQuery(sql: "SELECT pg_sleep(1)")
    }
}

@main
struct Probe: RoostApp {
    private static let holds = Holds()
    var services: [any Service] { [Worker()] }
    static let bus = PubSub.valkey(
        url: ProcessInfo.processInfo.environment["VALKEY_URL"]!,
        channel: ProcessInfo.processInfo.environment["ROOST_PROBE_CHANNEL"]!
    )
    var pubSub: (any RoostPubSub)? { Self.bus }
    var sessionStore: SessionStore? { CookieSessionStore() }
    var database: Database? { .postgres(pool: .init(maxConnections: 2, acquireTimeout: .milliseconds(150))) }
    var plugs: [Plug] { [] }

    @RouteBuilder var routes: [Route] {
        GET("/ready") { conn in conn.respond(status: Self.bus.isSubscribed ? .ok : .serviceUnavailable) }
        health()
        GET("/instances") { conn in
            conn.respond(status: .ok, body: .string(String(Counter.instances.withLock { $0 })))
        }
        GET("/active") { conn in
            let count = await Self.holds.count
            return conn.respond(status: .ok, body: .string(String(count)))
        }
        GET("/hold") { conn in
            try await conn.repo().transaction { repo in try await Self.holds.run(repo) }
            return conn.respond(status: .ok)
        }
        GET("/query") { conn in
            _ = try await conn.repo().executeRawQuery(sql: "SELECT 1")
            return conn.respond(status: .ok)
        }
        POST("/publish") { conn in
            await conn.pubSub.broadcast(Room.Info.increment, to: "room")
            return conn.respond(status: .ok)
        }
        live("/room", Room(), capacity: 4_000)
    }
}
