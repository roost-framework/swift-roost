import Foundation
import Nexus
import NexusRouter
import Spectro

/// A route that says whether the app can serve requests, for a load balancer's
/// or a hosting platform's health check.
///
/// ```swift
/// @RouteBuilder var routes: [Route] {
///     health()
///     // …
/// }
/// ```
///
/// It answers `200` with `{"status":"ok","database":"ok"}` when the app's
/// database answers `SELECT 1` within `timeout`, and `503` with
/// `"unavailable"` otherwise, so a platform stops sending traffic to an
/// instance that can't reach its database. An app without a database answers
/// `200` with `"database":"none"`. The response is never cached.
public func health(_ path: String = "/health", timeout: Duration = .seconds(3)) -> Route {
    GET(path) { conn in
        let database: String
        if conn[RepositoryKey.self] == nil, conn[SpectroKey.self] == nil {
            database = "none"
        } else {
            database = await roost_databaseAnswers(conn.repo(), within: timeout) ? "ok" : "unavailable"
        }
        let healthy = database != "unavailable"
        return try conn.json(
            status: healthy ? .ok : .serviceUnavailable,
            value: ["status": healthy ? "ok" : "unavailable", "database": database]
        ).putRespHeader(.cacheControl, "no-store")
    }
}

/// Whether `repo` answers a query within `timeout`. A query still waiting then is cancelled.
func roost_databaseAnswers(_ repo: any Repo, within timeout: Duration) async -> Bool {
    await withTaskGroup(of: Bool.self) { group in
        group.addTask { (try? await repo.executeRawSQL("SELECT 1")) != nil }
        group.addTask {
            try? await Task.sleep(for: timeout)
            return false
        }
        let answered = await group.next() ?? false
        group.cancelAll()
        return answered
    }
}
