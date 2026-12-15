import Foundation
import HTTPTypes
import Nexus
import NexusRouter
import Testing

@testable import Roost
@testable import RoostTest

private struct APIApp: RoostApp {
    var plugs: [Plug] { [acceptsJSON(under: ["/api/"])] + browserPlugs(except: ["/api/"]) }

    @RouteBuilder var routes: [Route] {
        POST("/api/monitors") { $0.text("created") }
        DELETE("/api/monitors/:id") { _ in throw ClientError(.notFound, "No monitor here") }
        GET("/api/secret") { _ in throw NexusHTTPError(.forbidden, message: "token table is locked") }
        POST("/apis") { $0.text("not the API") }
        GET("/page") { _ in throw ClientError(.gone, "This incident was deleted") }
        GET("/missing") { _ in throw NexusHTTPError(.notFound, message: "monitors row 42") }
    }
}

private struct MonitorJSON: Codable, Equatable {
    var name: String
    var uptime24h: Double
    var oauth2Token: String
    @Nullable var openIncident: String?
    var checkedAt: Date
}

@Suite("API")
struct APITests {
    @Test("browserPlugs(except:) leaves an API prefix out of the CSRF check")
    func csrfSkipsTheAPIPrefix() async throws {
        let app = try await TestApp(APIApp.self, database: .some(nil))
        #expect(try await app.request(method: .post, path: "/api/monitors").status == .ok)
        #expect(try await app.request(method: .delete, path: "/api/monitors/1").status == .notFound)
        // A neighbor of the prefix is still protected.
        #expect(try await app.request(method: .post, path: "/apis").status == .forbidden)
        await app.shutdown()
    }

    @Test("an API's errors are JSON whatever Accept says, with a client message")
    func apiErrorsAreJSON() async throws {
        let app = try await TestApp(APIApp.self, database: .some(nil))
        let deleted = try await app.request(method: .delete, path: "/api/monitors/1", headers: ["Accept": "*/*"])
        #expect(deleted.status == .notFound)
        #expect(deleted.header("Content-Type") == "application/json")
        #expect(deleted.json["message"] as? String == "No monitor here")

        // A NexusHTTPError's message stays on the server.
        let secret = try await app.get("/api/secret", headers: ["Accept": "*/*"])
        #expect(secret.status == .forbidden)
        #expect(secret.json["error"] as? String == "Forbidden")
        #expect(secret.json["message"] == nil)

        let unrouted = try await app.get("/api/v1/nope", headers: ["Accept": "*/*"])
        #expect(unrouted.status == .notFound)
        #expect(unrouted.header("Content-Type") == "application/json")
        #expect(unrouted.json["status"] as? String == "404")
        await app.shutdown()
    }

    @Test("pages keep the HTML error page, which shows a ClientError's message")
    func pagesKeepHTML() async throws {
        let app = try await TestApp(APIApp.self, database: .some(nil))
        let gone = try await app.get("/page", headers: ["Accept": "text/html"])
        #expect(gone.status == .gone)
        #expect(gone.text.contains("This incident was deleted"))
        let missing = try await app.get("/missing", headers: ["Accept": "text/html"])
        #expect(!missing.text.contains("monitors row 42"))
        #expect(try await app.get("/nope", headers: ["Accept": "text/html"]).text == "Not Found")
        await app.shutdown()
    }

    @Test("JSONEncoder.api writes snake_case keys split before digits, null and ISO dates")
    func apiEncoder() throws {
        let date = Date(timeIntervalSince1970: 0)
        let value = MonitorJSON(name: "API", uptime24h: 99.5, oauth2Token: "t", openIncident: nil, checkedAt: date)
        let text = String(decoding: try JSONEncoder.api.encode(value), as: UTF8.self)
        #expect(text == #"{"checked_at":"1970-01-01T00:00:00Z","name":"API","oauth2_token":"t","open_incident":null,"uptime_24h":99.5}"#)
        #expect(try JSONDecoder.api.decode(MonitorJSON.self, from: Data(text.utf8)) == value)
        let withoutKey = #"{"checked_at":"1970-01-01T00:00:00Z","name":"API","oauth2_token":"t","uptime_24h":1}"#
        #expect(try JSONDecoder.api.decode(MonitorJSON.self, from: Data(withoutKey.utf8)).openIncident == nil)
    }

    @Test(arguments: [
        ("openIncidentID", "open_incident_id"), ("uptime24h", "uptime_24h"), ("oauth2Token", "oauth2_token"),
        ("HTTPStatus", "http_status"), ("already_snake", "already_snake"), ("name", "name"),
    ])
    func snakeCase(key: String, expected: String) {
        #expect(roost_snakeCase(key) == expected)
    }
}
