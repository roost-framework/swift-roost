import Foundation
import Logging
import RoostTest
import Testing

@testable import Roost

@Suite("Mailer")
struct MailerTests {

    @Test("TestDelivery collects sent emails")
    func testDeliveryCollectsEmails() async throws {
        let testDelivery = TestDelivery()
        let email = Email(
            to: "user@example.com",
            from: "app@example.com",
            subject: "Hello",
            body: "Welcome!"
        )

        try await testDelivery.deliver(email)

        let emails = await testDelivery.sentEmails
        #expect(emails.count == 1)
        #expect(emails[0].to == "user@example.com")
        #expect(emails[0].from == "app@example.com")
        #expect(emails[0].subject == "Hello")
        #expect(emails[0].body == "Welcome!")
        #expect(emails[0].isHTML == false)
    }

    @Test("TestDelivery collects HTML emails")
    func testDeliveryCollectsHTMLEmails() async throws {
        let testDelivery = TestDelivery()
        let email = Email(
            to: "user@example.com",
            from: "app@example.com",
            subject: "Receipt",
            body: "<h1>Thank you</h1>",
            isHTML: true
        )

        try await testDelivery.deliver(email)

        let emails = await testDelivery.sentEmails
        #expect(emails.count == 1)
        #expect(emails[0].isHTML == true)
    }

    @Test("TestDelivery collects multiple emails in order")
    func testDeliveryCollectsMultipleEmails() async throws {
        let testDelivery = TestDelivery()

        try await testDelivery.deliver(Email(
            to: "a@example.com", from: "app@test.com",
            subject: "First", body: "one"
        ))
        try await testDelivery.deliver(Email(
            to: "b@example.com", from: "app@test.com",
            subject: "Second", body: "two"
        ))

        let emails = await testDelivery.sentEmails
        #expect(emails.count == 2)
        #expect(emails.map(\.to) == ["a@example.com", "b@example.com"])
    }

    @Test("TestDelivery reset clears collected emails")
    func testDeliveryReset() async throws {
        let testDelivery = TestDelivery()

        try await testDelivery.deliver(Email(
            to: "user@example.com", from: "app@test.com",
            subject: "Test", body: "body"
        ))
        #expect(await testDelivery.sentEmails.count == 1)

        await testDelivery.reset()

        #expect(await testDelivery.sentEmails.isEmpty)
    }

    @Test("LoggerDelivery does not throw")
    func loggerDeliveryDoesNotThrow() async throws {
        let delivery = LoggerDelivery()
        let email = Email(
            to: "user@example.com",
            from: "app@example.com",
            subject: "Test",
            body: "Logged, not sent"
        )

        try await delivery.deliver(email)
        // No assertion — just verifying it doesn't throw
    }

    @Test("Mailer facade uses configured delivery")
    func mailerFacadeUsesConfiguredDelivery() async throws {
        let testDelivery = TestDelivery()
        let previousDelivery = Mailer.delivery
        Mailer.delivery = testDelivery
        defer { Mailer.delivery = previousDelivery }

        try await Mailer.deliver(Email(
            to: "recipient@test.com",
            from: "sender@test.com",
            subject: "Facade test",
            body: "via Mailer facade"
        ))

        let emails = await testDelivery.sentEmails
        #expect(emails.count == 1)
        #expect(emails[0].subject == "Facade test")
    }

    @Test("Email struct has correct defaults")
    func emailDefaults() {
        let email = Email(
            to: "user@example.com",
            from: "app@example.com",
            subject: "Subject",
            body: "Body"
        )

        #expect(email.isHTML == false)
    }
}

// MARK: - Wiring

private struct WelcomeApp: RoostApp {
    @RouteBuilder var routes: [Route] {
        POST("/welcome") { conn in
            try await conn.mailer.deliver(Email(
                to: "ada@example.com", from: "noreply@example.com", subject: "Welcome", body: "Hi"))
            return conn.text("sent")
        }
    }
}

@Suite("Mailer wiring")
struct MailerWiringTests {
    @Test func eachTestAppHasItsOwnMailbox() async throws {
        let first = try await TestApp(WelcomeApp.self, database: .some(nil))
        let second = try await TestApp(WelcomeApp.self, database: .some(nil))

        _ = try await first.post("/welcome", form: [:])

        #expect(await first.mailbox.sentEmails.map(\.to) == ["ada@example.com"])
        #expect(await second.mailbox.sentEmails.isEmpty)
    }

    @Test func defaultMailerReadsROOST_SMTP_URL() throws {
        let smtp = try #require(
            Mailer.environmentDelivery(["ROOST_SMTP_URL": "smtps://u:p@smtp.example.com"], env: .prod)
                as? SMTPDelivery)
        #expect(smtp.host == "smtp.example.com")
        #expect(smtp.security == .implicitTLS)

        #expect(Mailer.environmentDelivery([:], env: .dev) is LoggerDelivery)
        #expect(Mailer.environmentDelivery([:], env: .prod) is ProductionLoggerDelivery)
        let misconfigured = Mailer.environmentDelivery(["ROOST_SMTP_URL": "mailto:ops@example.com"], env: .prod)
        let error = try #require((misconfigured as? MisconfiguredDelivery)?.error)
        #expect(!String(describing: error).contains("ops@example.com"))
    }
}

// MARK: - Logged mail

private final class MailLogCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var _events: [(level: Logger.Level, message: String, metadata: Logger.Metadata)] = []
    var events: [(level: Logger.Level, message: String, metadata: Logger.Metadata)] { lock.withLock { _events } }
    func append(_ level: Logger.Level, _ message: String, _ metadata: Logger.Metadata) {
        lock.withLock { _events.append((level, message, metadata)) }
    }

    var logger: Logger { Logger(label: "test") { _ in MailLogHandler(capture: self) } }
}

private struct MailLogHandler: LogHandler {
    let capture: MailLogCapture
    var logLevel: Logger.Level = .trace
    var metadata: Logger.Metadata = [:]
    subscript(metadataKey key: String) -> Logger.Metadata.Value? {
        get { metadata[key] }
        set { metadata[key] = newValue }
    }
    func log(event: LogEvent) {
        capture.append(event.level, event.message.description, event.metadata ?? [:])
    }
}

@Suite("Logged mail")
struct LoggedMailTests {
    let email = Email(to: "ada@example.com", from: "noreply@example.com", subject: "Reset",
                      body: "https://example.com/password/reset/SECRET-TOKEN")

    @Test func loggerDeliveryLogsTheBodyForDevelopment() async throws {
        let capture = MailLogCapture()
        try await LoggerDelivery(logger: capture.logger).deliver(email)
        #expect(capture.events.first?.metadata["body"] == .string(email.body))
    }

    @Test func productionFallbackWarnsOnceAndNeverLogsTheBody() async throws {
        let capture = MailLogCapture()
        let delivery = ProductionLoggerDelivery(logger: capture.logger)
        try await delivery.deliver(email)
        try await delivery.deliver(email)

        let events = capture.events
        #expect(events.filter { $0.level == .warning }.count == 1)
        let infos = events.filter { $0.level == .info }
        #expect(infos.count == 2)
        #expect(Set(infos[0].metadata.keys) == ["to", "from", "subject", "isHTML"])
        #expect(infos[0].metadata["to"] == .string("ada@example.com"))
        #expect(!events.contains { "\($0.message)\($0.metadata)".contains("SECRET-TOKEN") })
    }
}
