import Foundation
import NIOCore
import NIOPosix
import NIOSSL
import Testing

@testable import Roost

@Suite("SMTPDelivery")
struct SMTPDeliveryTests {
    let email = Email(to: "Ada <ada@example.com>", from: "noreply@app.test", subject: "Welcome", body: "Hello")

    @Test func startTLSThenAuthPlain() async throws {
        try await withFakeSMTPServer(.init(startTLS: true, auth: "PLAIN LOGIN")) { port, transcript in
            try await delivery(port: port, security: .startTLS).deliver(email)
            let plain = Data("\0user\0secret".utf8).base64EncodedString()
            #expect(await transcript.lines == [
                "EHLO localhost", "STARTTLS", "EHLO localhost", "AUTH PLAIN \(plain)",
                "MAIL FROM:<noreply@app.test>", "RCPT TO:<ada@example.com>", "DATA", "QUIT",
            ])
        }
    }

    @Test func refusesToSendWithoutTLSWhenTheServerDoesNotOfferStartTLS() async throws {
        try await withFakeSMTPServer(.init(startTLS: false)) { port, transcript in
            await #expect(throws: MailError.self) { try await delivery(port: port, security: .startTLS).deliver(email) }
            #expect(await !transcript.lines.contains { $0.hasPrefix("AUTH") })
        }
    }

    @Test func implicitTLSFromURL() async throws {
        try await withFakeSMTPServer(.init(implicitTLS: true)) { port, transcript in
            var delivery = try SMTPDelivery(url: "smtps://user:secret@localhost:\(port)")
            delivery.tlsConfiguration = trustingLocalhost
            try await delivery.deliver(email)
            #expect(await transcript.lines.first == "EHLO localhost")
            #expect(await transcript.lines.contains("RCPT TO:<ada@example.com>"))
        }
    }

    @Test func authLoginWhenTheServerOffersOnlyLogin() async throws {
        try await withFakeSMTPServer(.init(auth: "LOGIN")) { port, transcript in
            try await delivery(port: port, security: .none).deliver(email)
            let lines = await transcript.lines
            #expect(lines.contains("AUTH LOGIN"))
            #expect(lines.contains(Data("user".utf8).base64EncodedString()))
            #expect(lines.contains(Data("secret".utf8).base64EncodedString()))
        }
    }

    @Test func stuffsLinesThatStartWithADot() async throws {
        try await withFakeSMTPServer(.init()) { port, transcript in
            let email = Email(to: "a@example.com", from: "b@example.com", subject: "Dots",
                              body: ".hidden\nplain\n.")
            try await delivery(port: port, security: .none).deliver(email)
            let data = await transcript.data
            let body = Array(data.drop { !$0.isEmpty }.dropFirst())
            #expect(body == ["..hidden", "plain", ".."])
            #expect(data.contains("Content-Type: text/plain; charset=utf-8"))
        }
    }

    @Test func encodesASubjectOutsideASCII() async throws {
        try await withFakeSMTPServer(.init()) { port, transcript in
            let subject = "Bienvenue à bord ✓"
            let email = Email(to: "a@example.com", from: "b@example.com", subject: subject, body: "Hi")
            try await delivery(port: port, security: .none).deliver(email)
            let data = await transcript.data
            let start = try #require(data.firstIndex { $0.hasPrefix("Subject: ") })
            var header = [String(data[start].dropFirst("Subject: ".count))]
            header += data[(start + 1)...].prefix { $0.hasPrefix(" ") }.map { String($0.dropFirst()) }
            let decoded = try header.map { word in
                #expect(word.hasPrefix("=?UTF-8?B?") && word.hasSuffix("?="))
                let base64 = word.dropFirst("=?UTF-8?B?".count).dropLast(2)
                return String(decoding: try #require(Data(base64Encoded: String(base64))), as: UTF8.self)
            }
            #expect(decoded.joined() == subject)
        }
    }

    @Test func aRejectedRecipientThrows() async throws {
        try await withFakeSMTPServer(.init(rejectRecipient: true)) { port, _ in
            await #expect(throws: MailError.rejected(code: 550, message: "5.1.1 No such user")) {
                try await delivery(port: port, security: .none).deliver(email)
            }
        }
    }

    @Test(arguments: ["to", "from", "subject"])
    func rejectsCRAndLFInHeaders(field: String) async throws {
        let injected = "x@example.com\r\nBcc: victim@example.com"
        let email = Email(
            to: field == "to" ? injected : "a@example.com",
            from: field == "from" ? injected : "b@example.com",
            subject: field == "subject" ? "Hi\nBcc: victim@example.com" : "Hi",
            body: "Hi")
        // Port 9 is never contacted: the check runs before the connection.
        await #expect(throws: MailError.invalidHeader(field)) {
            try await SMTPDelivery(host: "localhost", port: 9, username: "", password: "", security: .none)
                .deliver(email)
        }
    }

    @Test(arguments: [
        ("to", "a@b.example> NOTIFY=NEVER"),
        ("to", "Ada <a@b.example> NOTIFY=NEVER>"),
        ("from", "<>"),
        ("from", "   "),
        ("to", "a b@example.com"),
        ("from", "a\u{7}b@example.com"),
    ])
    func rejectsEnvelopeAddressesThatCouldAddSMTPParameters(field: String, value: String) async throws {
        let email = Email(to: field == "to" ? value : "a@example.com", from: field == "from" ? value : "b@example.com",
                          subject: "Hi", body: "Hi")
        await #expect(throws: MailError.invalidHeader(field)) {
            try await SMTPDelivery(host: "localhost", port: 9, username: "", password: "", security: .none)
                .deliver(email)
        }
    }

    @Test(arguments: [("to", "ada@exämple.com"), ("from", "Équipe <équipe@example.com>")])
    func rejectsAddressesOutsideASCII(field: String, value: String) async throws {
        let email = Email(to: field == "to" ? value : "a@example.com", from: field == "from" ? value : "b@example.com",
                          subject: "Hi", body: "Hi")
        await #expect(throws: MailError.invalidHeader(field)) {
            try await SMTPDelivery(host: "localhost", port: 9, username: "", password: "", security: .none)
                .deliver(email)
        }
    }

    @Test func encodesDisplayNamesOutsideASCII() async throws {
        try await withFakeSMTPServer(.init()) { port, transcript in
            let email = Email(to: "\"Zoë Ådahl\" <zoe@example.com>", from: "Équipe <no-reply@example.com>",
                              subject: "Hi", body: "Hi")
            try await delivery(port: port, security: .none).deliver(email)
            let data = await transcript.data
            #expect(data.allSatisfy { $0.unicodeScalars.allSatisfy(\.isASCII) })
            #expect(await transcript.lines.contains("MAIL FROM:<no-reply@example.com>"))
            for (header, name, address) in [("From", "Équipe", "no-reply@example.com"),
                                             ("To", "Zoë Ådahl", "zoe@example.com")] {
                let line = try #require(data.first { $0.hasPrefix("\(header): ") })
                let word = try #require(line.dropFirst(header.count + 2).split(separator: " ").first)
                #expect(word.hasPrefix("=?UTF-8?B?") && word.hasSuffix("?="))
                let base64 = String(word.dropFirst("=?UTF-8?B?".count).dropLast(2))
                #expect(String(decoding: try #require(Data(base64Encoded: base64)), as: UTF8.self) == name)
                #expect(line.hasSuffix(" <\(address)>"))
            }
        }
    }

    @Test func sendsAttachmentsAfterTheBody() async throws {
        try await withFakeSMTPServer(.init()) { port, transcript in
            let pdf = Data((0..<200).map { UInt8($0) })
            let email = Email(
                to: "a@example.com", from: "b@example.com", subject: "Invoice", body: "Attached.",
                attachments: [
                    EmailAttachment(filename: "invoice.pdf", contentType: "application/pdf", data: pdf),
                    EmailAttachment(filename: "café.txt", contentType: "text/plain", data: Data("menu".utf8)),
                ])
            try await delivery(port: port, security: .none).deliver(email)
            let data = await transcript.data
            let multipart = try #require(data.first { $0.hasPrefix("Content-Type: multipart/mixed; boundary=") })
            let boundary = String(multipart.split(separator: "\"")[1])
            #expect(data.filter { $0 == "--\(boundary)" }.count == 3)
            #expect(data.last == "--\(boundary)--")
            #expect(data.contains("Attached."))
            #expect(data.contains("Content-Disposition: attachment; filename=\"invoice.pdf\""))
            #expect(data.contains("Content-Type: application/pdf; name=\"invoice.pdf\""))
            #expect(data.contains("Content-Disposition: attachment; filename*=UTF-8''caf%C3%A9.txt"))
            #expect(data.contains(Data("menu".utf8).base64EncodedString()))
            let encoded = pdf.base64EncodedString(options: .lineLength76Characters).components(separatedBy: "\r\n")
            #expect(encoded.allSatisfy { data.contains($0) })
        }
    }

    @Test(arguments: [
        EmailAttachment(filename: "a\r\nBcc: victim@example.com", data: Data()),
        EmailAttachment(filename: "a.txt", contentType: "text/plain\r\nX-Injected: 1", data: Data()),
        EmailAttachment(filename: "a.txt", contentType: "pdf", data: Data()),
    ])
    func refusesAnAttachmentThatWouldAddHeaders(attachment: EmailAttachment) async throws {
        let email = Email(to: "a@example.com", from: "b@example.com", subject: "S", body: "B", attachments: [attachment])
        await #expect(throws: MailError.invalidHeader("attachment")) {
            try await delivery(port: 1, security: .none).deliver(email)
        }
    }

    @Test func theLoggerNamesAttachmentsWithoutTheirContent() {
        let email = Email(to: "a@example.com", from: "b@example.com", subject: "S", body: "B",
                          attachments: [EmailAttachment(filename: "invoice.pdf", contentType: "application/pdf", data: Data(count: 10))])
        #expect(LoggerDelivery.metadata(email)["attachments"] == .array([.string("invoice.pdf (application/pdf, 10 bytes)")]))
    }

    @Test func parsesURLs() throws {
        let starttls = try SMTPDelivery(url: "smtp://apikey:p%40ss@smtp.example.com")
        #expect(starttls.host == "smtp.example.com")
        #expect(starttls.port == 587)
        #expect(starttls.security == .startTLS)
        #expect(starttls.username == "apikey")
        #expect(starttls.password == "p@ss")

        let implicit = try SMTPDelivery(url: "smtps://smtp.example.com")
        #expect(implicit.port == 465)
        #expect(implicit.security == .implicitTLS)
        #expect(implicit.username == "")

        // A local relay without TLS, such as Mailpit, asks for it by name.
        let plain = try SMTPDelivery(url: "smtp://localhost:1025?tls=none")
        #expect(plain.security == .none)
        #expect(plain.port == 1025)
        #expect(plain.username == "")
        #expect(try SMTPDelivery(url: "smtp://localhost?tls=none").port == 25)
        let fromEnvironment = Mailer.environmentDelivery(["ROOST_SMTP_URL": "smtp://localhost:1025?tls=none"], env: .dev)
        #expect((fromEnvironment as? SMTPDelivery)?.security == SMTPDelivery.Security.none)

        #expect(throws: MailError.self) { try SMTPDelivery(url: "http://smtp.example.com") }
        #expect(throws: MailError.self) { try SMTPDelivery(url: "smtp://") }
        #expect(throws: MailError.self) { try SMTPDelivery(url: "smtps://smtp.example.com?tls=none") }
        #expect(throws: MailError.self) { try SMTPDelivery(url: "smtp://smtp.example.com?tls=optional") }
    }

    @Test(arguments: [
        "smtp://qz7user:zx9/pass#qw3@mx.qz7.test:587",
        "smtp://qz7user:zx9?qw3@mx.qz7.test",
        "http://qz7user:zx9qw3@mx.qz7.test",
        "smtp://qz7user:zx9qw3@",
    ])
    func anInvalidURLNeverRevealsItsCredentials(url: String) throws {
        let error = try #require(throws: MailError.self) { try SMTPDelivery(url: url) }
        let fallback = try #require(
            Mailer.environmentDelivery(["ROOST_SMTP_URL": url], env: .prod) as? MisconfiguredDelivery)
        for printed in [String(describing: error), String(reflecting: error), error.localizedDescription,
                        String(reflecting: fallback.error)] {
            #expect(!printed.contains("qz7") && !printed.contains("zx9") && !printed.contains("qw3"), "\(printed)")
        }
    }

    private func delivery(port: Int, security: SMTPDelivery.Security) -> SMTPDelivery {
        var delivery = SMTPDelivery(host: "localhost", port: port, username: "user", password: "secret",
                                    security: security)
        delivery.tlsConfiguration = trustingLocalhost
        return delivery
    }
}

// MARK: - Fake server

private var trustingLocalhost: TLSConfiguration {
    var configuration = TLSConfiguration.makeClientConfiguration()
    configuration.trustRoots = .certificates(try! NIOSSLCertificate.fromPEMBytes(Array(localhostCertificate.utf8)))
    return configuration
}

struct FakeSMTPOptions: Sendable {
    var implicitTLS = false
    var startTLS = false
    var auth: String? = "PLAIN LOGIN"
    var rejectRecipient = false
}

actor FakeSMTPTranscript {
    /// Every command line, and the AUTH LOGIN answers, as received.
    private(set) var lines: [String] = []
    /// The lines between DATA and the final dot, still dot-stuffed.
    private(set) var data: [String] = []

    func append(_ line: String) { lines.append(line) }
    func setData(_ data: [String]) { self.data = data }
}

/// Serves one SMTP session on 127.0.0.1, on a port the system picks.
func withFakeSMTPServer(
    _ options: FakeSMTPOptions,
    _ body: (Int, FakeSMTPTranscript) async throws -> Void
) async throws {
    let transcript = FakeSMTPTranscript()
    let sslContext = try NIOSSLContext(configuration: .makeServerConfiguration(
        certificateChain: try NIOSSLCertificate.fromPEMBytes(Array(localhostCertificate.utf8)).map { .certificate($0) },
        privateKey: .privateKey(try NIOSSLPrivateKey(bytes: Array(localhostKey.utf8), format: .pem))
    ))
    let server = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
        .bind(host: "127.0.0.1", port: 0) { channel in
            channel.eventLoop.makeCompletedFuture {
                if options.implicitTLS {
                    try channel.pipeline.syncOperations.addHandler(NIOSSLServerHandler(context: sslContext))
                }
                return try NIOAsyncChannel<ByteBuffer, ByteBuffer>(wrappingChannelSynchronously: channel)
            }
        }
    let port = try #require(server.channel.localAddress?.port)
    try await withThrowingTaskGroup(of: Void.self) { group in
        group.addTask {
            try await server.executeThenClose { connections in
                for try await connection in connections {
                    try? await serveSMTP(connection, options: options, sslContext: sslContext, transcript: transcript)
                    return
                }
            }
        }
        try await body(port, transcript)
        group.cancelAll()
    }
}

private func serveSMTP(
    _ connection: NIOAsyncChannel<ByteBuffer, ByteBuffer>,
    options: FakeSMTPOptions,
    sslContext: NIOSSLContext,
    transcript: FakeSMTPTranscript
) async throws {
    try await connection.executeThenClose { inbound, outbound in
        var reader = SMTPLineReader(inbound.makeAsyncIterator())
        func reply(_ line: String) async throws { try await outbound.write(ByteBuffer(string: line + "\r\n")) }
        var secure = options.implicitTLS
        try await reply("220 fake ESMTP")
        while let line = try await reader.next() {
            await transcript.append(line)
            switch line.split(separator: " ").first?.uppercased() ?? "" {
            case "EHLO":
                var lines = ["fake"]
                if options.startTLS && !secure { lines.append("STARTTLS") }
                if let auth = options.auth { lines.append("AUTH \(auth)") }
                for (index, text) in lines.enumerated() {
                    try await reply("250\(index == lines.count - 1 ? " " : "-")\(text)")
                }
            case "STARTTLS":
                // Answer and add TLS in one event loop turn, so the client's hello can't arrive in between.
                let channel = connection.channel
                try await channel.eventLoop.submit {
                    channel.writeAndFlush(ByteBuffer(string: "220 Ready to start TLS\r\n"), promise: nil)
                    try channel.pipeline.syncOperations.addHandler(
                        NIOSSLServerHandler(context: sslContext), position: .first)
                }.get()
                secure = true
            case "AUTH":
                if line.uppercased() == "AUTH LOGIN" {
                    try await reply("334 VXNlcm5hbWU6")
                    if let answer = try await reader.next() { await transcript.append(answer) }
                    try await reply("334 UGFzc3dvcmQ6")
                    if let answer = try await reader.next() { await transcript.append(answer) }
                }
                try await reply("235 2.7.0 Authentication successful")
            case "MAIL":
                try await reply("250 OK")
            case "RCPT":
                try await reply(options.rejectRecipient ? "550 5.1.1 No such user" : "250 OK")
            case "DATA":
                try await reply("354 End data with <CR><LF>.<CR><LF>")
                var data: [String] = []
                while let line = try await reader.next(), line != "." { data.append(line) }
                await transcript.setData(data)
                try await reply("250 OK queued")
            case "QUIT":
                try await reply("221 Bye")
                return
            default:
                try await reply("500 Unknown command")
            }
        }
    }
}
