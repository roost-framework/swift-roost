import Foundation
import Nexus
import NexusRouter
import RoostTest
import Testing

@testable import Roost

/// Answers health checks, quickly when its database doesn't.
private struct HealthApp: RoostApp {
    @RouteBuilder var routes: [Route] {
        health(timeout: .milliseconds(300))
    }
}

@Suite("Health")
struct HealthTests {
    @Test func anAppWithoutADatabaseIsHealthy() async throws {
        let app = try await TestApp(HealthApp.self)
        let response = try await app.get("/health")
        #expect(response.status == .ok)
        #expect(response.json["status"] as? String == "ok")
        #expect(response.json["database"] as? String == "none")
        #expect(response.header("Cache-Control") == "no-store")
    }

    @Test(.timeLimit(.minutes(1)))
    func aDatabaseThatDoesntAnswerMakesTheAppUnavailable() async throws {
        let unreachable = Database(hostname: "127.0.0.1", port: 1, username: "postgres", password: "", database: "none")
        let app = try await TestApp(HealthApp.self, database: unreachable)
        let started = ContinuousClock.now
        let response = try await app.get("/health")
        #expect(response.status == .serviceUnavailable)
        #expect(response.json["status"] as? String == "unavailable")
        #expect(response.json["database"] as? String == "unavailable")
        // The check gives up at its timeout instead of waiting for the connection pool.
        #expect(ContinuousClock.now - started < .seconds(5))
        await app.shutdown()
    }

    @Test(.timeLimit(.minutes(1)), .enabled(if: PostgresTestDatabase.database != nil))
    func aDatabaseThatAnswersKeepsTheAppHealthy() async throws {
        let app = try await TestApp(HealthApp.self, database: PostgresTestDatabase.database)
        let response = try await app.get("/health")
        #expect(response.status == .ok)
        #expect(response.json["database"] as? String == "ok")
        await app.shutdown()
    }
}
