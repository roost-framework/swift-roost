import Foundation
import HTTPTypes
import Nexus
import NexusRouter
import NexusTest
import Testing

@testable import Roost
@testable import RoostTest

private struct NotifyJob: RoostJob {
    struct Parameters: Codable, Sendable {}
    init() {}
    func execute(parameters: Parameters, context: JobContext) async throws {}
}

private struct StreamingApp: RoostApp {
    @RouteBuilder var routes: [Route] {
        GET("/export.csv") { conn in
            conn.sendDownload(filename: "audit.csv") { writer in
                for line in ["who,what\n", "ada,login\n", "grace,logout\n"] {
                    try await writer.write(Data(line.utf8))
                }
            }
        }
        GET("/report") { conn in
            conn.sendDownload(Data("# Post-mortem".utf8), filename: "Incident #42 — été.md")
        }
        GET("/events") { conn in
            var events = conn
            events.response.headerFields[.contentType] = "text/event-stream"
            return events.sendChunked { writer in
                try await writer.write(Data("data: hi\n\n".utf8))
                try await Task.sleep(for: .seconds(3600))
            }
        }
        GET("/notify") { conn in
            try await conn.jobs.push(NotifyJob.self, parameters: .init())
            return conn.text("queued")
        }
        if Roost.env != .prod {
            GET("/dev/texts") { $0.text("simulated texts") }
        }
    }
}

@Suite("Response helpers")
struct ResponseHelpersTests {
    @Test("TestApp reads a body sent with sendChunked")
    func testAppReadsAChunkedBody() async throws {
        let app = try await TestApp(StreamingApp.self, database: .some(nil))
        let reply = try await app.get("/export.csv")
        #expect(reply.status == .ok)
        #expect(reply.text == "who,what\nada,login\ngrace,logout\n")
        #expect(reply.headers[.contentType] == "text/csv; charset=utf-8")
        #expect(reply.headers[.contentDisposition] == #"attachment; filename="audit.csv""#)
        await app.shutdown()
    }

    @Test("an event stream points to collectSSE instead of waiting forever")
    func eventStreamPointsToCollectSSE() async throws {
        let app = try await TestApp(StreamingApp.self, database: .some(nil))
        let error = await #expect(throws: (any Error).self) { try await app.get("/events") }
        #expect(String(describing: error!).contains("collectSSE"))
        let events = try await app.collectSSE("/events", count: 1)
        #expect(events.map(\.data) == ["hi"])
        await app.shutdown()
    }

    @Test("sendDownload encodes a filename outside ASCII")
    func downloadEncodesTheFilename() async throws {
        let app = try await TestApp(StreamingApp.self, database: .some(nil))
        let reply = try await app.get("/report")
        #expect(reply.text == "# Post-mortem")
        #expect(reply.headers[.contentType] == "text/markdown; charset=utf-8")
        #expect(reply.headers[.contentDisposition]
            == #"attachment; filename="Incident #42 _ _t_.md"; filename*=UTF-8''Incident%20#42%20%E2%80%94%20%C3%A9t%C3%A9.md"#)
        await app.shutdown()
    }

    @Test func contentDispositionQuotesPlainNames() {
        #expect(roost_contentDisposition(.inline, filename: "report.pdf") == #"inline; filename="report.pdf""#)
        #expect(roost_contentDisposition(.attachment, filename: #"a"b.txt"#)
            == #"attachment; filename="a_b.txt"; filename*=UTF-8''a%22b.txt"#)
    }

    @Test("sendDownload(file:) streams the file under its name")
    func downloadsAFile() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("data.json").path
        try Data(#"{"ok":true}"#.utf8).write(to: URL(fileURLWithPath: path))

        let conn = try TestConnection.build(method: .get, path: "/")
            .sendDownload(file: path)
        #expect(conn.response.headerFields[.contentType] == "application/json")
        #expect(conn.response.headerFields[.contentDisposition] == #"attachment; filename="data.json""#)
        #expect(conn.isHalted)
    }

    @Test("conn.jobs without a queue throws instead of stopping the process")
    func jobsWithoutAQueueThrow() async throws {
        let conn = TestConnection.build(method: .post, path: "/")
        await #expect(throws: JobQueueNotConfigured.self) {
            try await conn.jobs.push(NotifyJob.self, parameters: .init())
        }
    }

    @Test("TestApp serves the app in the environment it is given")
    func testAppInProduction() async throws {
        let dev = try await TestApp(StreamingApp.self, database: .some(nil))
        #expect(try await dev.get("/dev/texts").status == .ok)
        await dev.shutdown()

        let prod = try await TestApp(StreamingApp.self, database: .some(nil), environment: .prod)
        #expect(prod.environment == .prod)
        #expect(try await prod.get("/dev/texts").status == .notFound)
        await prod.shutdown()
    }

    @Test("an email sends its own headers, sorted and encoded")
    func emailHeaders() {
        let email = Email(
            to: "a@example.com", from: "b@example.com", subject: "Update", body: "Hi",
            headers: ["Reply-To": "Équipe <support@example.com>", "List-Unsubscribe": "<https://x.test/u/1>"])
        let message = roost_smtpMessage(email)
        let lines = message.components(separatedBy: "\r\n")
        let unsubscribe = try? #require(lines.firstIndex(of: "List-Unsubscribe: <https://x.test/u/1>"))
        let replyTo = lines.firstIndex { $0.hasPrefix("Reply-To: =?UTF-8?B?") }
        #expect(unsubscribe != nil && replyTo != nil && unsubscribe! < replyTo!)
    }

    @Test(arguments: [["Subject": "x"], ["Bad Name": "x"], ["X-Note": "a\r\nBcc: v@example.com"], ["": "x"]])
    func rejectsInvalidEmailHeaders(headers: [String: String]) async throws {
        let email = Email(to: "a@example.com", from: "b@example.com", subject: "Hi", body: "Hi", headers: headers)
        // Port 9 is never contacted: the check runs before the connection.
        await #expect(throws: MailError.invalidHeader(headers.keys.first!)) {
            try await SMTPDelivery(host: "localhost", port: 9, username: "", password: "", security: .none)
                .deliver(email)
        }
    }
}
