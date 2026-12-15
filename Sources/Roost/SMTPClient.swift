import Foundation
import NIOCore
import NIOPosix
import NIOSSL

/// One SMTP session: connect, secure, authenticate, send one message, quit.
struct SMTPClient: Sendable {
    let host: String
    let port: Int
    let username: String
    let password: String
    let security: SMTPDelivery.Security
    let tlsConfiguration: TLSConfiguration
    let timeout: Duration

    func send(from: String, to: String, message: String) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await session(from: from, to: to, message: message) }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw MailError.protocolError("The SMTP server at \(host):\(port) didn't finish within \(timeout)")
            }
            defer { group.cancelAll() }
            _ = try await group.next()
        }
    }

    private func session(from: String, to: String, message: String) async throws {
        let sslContext = security == .none ? nil : try NIOSSLContext(configuration: tlsConfiguration)
        // SNI and certificate checks take a name; an IP address can't be sent as one.
        let serverHostname = (try? SocketAddress(ipAddress: host, port: 0)) == nil ? host : nil
        let implicitTLS = security == .implicitTLS
        let channel = try await ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .connectTimeout(.seconds(10))
            .connect(host: host, port: port) { channel in
                channel.eventLoop.makeCompletedFuture {
                    if implicitTLS, let sslContext {
                        try channel.pipeline.syncOperations.addHandler(
                            NIOSSLClientHandler(context: sslContext, serverHostname: serverHostname))
                    }
                    return try NIOAsyncChannel<ByteBuffer, ByteBuffer>(wrappingChannelSynchronously: channel)
                }
            }

        try await channel.executeThenClose { inbound, outbound in
            var reader = SMTPLineReader(inbound.makeAsyncIterator())
            func command(_ line: String?, expecting expected: Range<Int> = 200..<300) async throws -> [String] {
                if let line { try await outbound.write(ByteBuffer(string: line + "\r\n")) }
                let (code, lines) = try await reader.reply()
                guard expected.contains(code) else {
                    throw MailError.rejected(code: code, message: lines.joined(separator: " "))
                }
                return lines
            }

            _ = try await command(nil)
            var extensions = try await command("EHLO localhost")
            if security == .startTLS, let sslContext {
                guard extensions.contains(where: { $0.uppercased() == "STARTTLS" }) else {
                    throw MailError.protocolError("The SMTP server at \(host) doesn't offer STARTTLS")
                }
                _ = try await command("STARTTLS")
                // Bytes read before the handshake would be trusted as if they came over TLS.
                guard !reader.hasBufferedBytes else {
                    throw MailError.protocolError("The SMTP server sent data before TLS started")
                }
                let nioChannel = channel.channel
                try await nioChannel.eventLoop.submit {
                    try nioChannel.pipeline.syncOperations.addHandler(
                        NIOSSLClientHandler(context: sslContext, serverHostname: serverHostname), position: .first)
                }.get()
                extensions = try await command("EHLO localhost")
            }

            if !username.isEmpty {
                let mechanisms = extensions
                    .first { $0.uppercased().hasPrefix("AUTH ") }
                    .map { $0.uppercased().split(separator: " ").dropFirst().map(String.init) } ?? []
                if mechanisms.contains("PLAIN") {
                    _ = try await command("AUTH PLAIN " + base64("\0\(username)\0\(password)"))
                } else if mechanisms.contains("LOGIN") {
                    _ = try await command("AUTH LOGIN", expecting: 300..<400)
                    _ = try await command(base64(username), expecting: 300..<400)
                    _ = try await command(base64(password))
                } else {
                    throw MailError.protocolError("The SMTP server at \(host) offers neither AUTH PLAIN nor AUTH LOGIN")
                }
            }

            _ = try await command("MAIL FROM:<\(from)>")
            _ = try await command("RCPT TO:<\(to)>")
            _ = try await command("DATA", expecting: 300..<400)
            _ = try await command(message + "\r\n.")
            _ = try? await command("QUIT")
        }
    }

    private func base64(_ text: String) -> String { Data(text.utf8).base64EncodedString() }
}

/// Reads CRLF-terminated lines from a channel.
struct SMTPLineReader {
    private var iterator: NIOAsyncChannelInboundStream<ByteBuffer>.AsyncIterator
    private var buffer = ByteBuffer()

    init(_ iterator: NIOAsyncChannelInboundStream<ByteBuffer>.AsyncIterator) { self.iterator = iterator }

    var hasBufferedBytes: Bool { buffer.readableBytes > 0 }

    /// The next line without its line ending, or `nil` once the peer closes.
    mutating func next() async throws -> String? {
        while true {
            let view = buffer.readableBytesView
            if let newline = view.firstIndex(of: UInt8(ascii: "\n")) {
                let bytes = buffer.readBytes(length: view.distance(from: view.startIndex, to: newline) + 1)!
                var line = String(decoding: bytes.dropLast(), as: UTF8.self)
                if line.hasSuffix("\r") { line.removeLast() }
                return line
            }
            guard var chunk = try await iterator.next() else { return nil }
            buffer.writeBuffer(&chunk)
        }
    }

    /// A reply's code and the text of each of its lines: `250-a`, `250 b` gives `(250, ["a", "b"])`.
    mutating func reply() async throws -> (Int, [String]) {
        var lines: [String] = []
        while true {
            guard let line = try await next() else {
                throw MailError.protocolError("The SMTP server closed the connection")
            }
            guard line.utf8.count >= 3, let code = Int(line.prefix(3)) else {
                throw MailError.protocolError("The SMTP server sent an answer without a code: \(line)")
            }
            lines.append(String(line.dropFirst(4)))
            if line.dropFirst(3).first != "-" { return (code, lines) }
        }
    }
}

// MARK: - Message

/// The address inside `Name <address>`, or the whole string.
func roost_mailAddress(_ value: String) -> String {
    if let open = value.lastIndex(of: "<"), let close = value.lastIndex(of: ">"), open < close {
        return String(value[value.index(after: open)..<close])
    }
    return value.trimmingCharacters(in: .whitespaces)
}

/// The DATA payload for `email`: headers and body, CRLF line endings, dot-stuffed,
/// without the final `.` line.
func roost_smtpMessage(_ email: Email, date: Date = Date()) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(identifier: "UTC")
    formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
    let sender = roost_mailAddress(email.from)
    let domain = sender.split(separator: "@").last.map(String.init) ?? "localhost"

    let lines = email.body.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
    let plain = lines.allSatisfy { $0.utf8.count <= 998 && $0.unicodeScalars.allSatisfy(\.isASCII) }
    let body = plain
        ? lines
        : [Data(lines.joined(separator: "\r\n").utf8).base64EncodedString(options: .lineLength76Characters)]
    let text = [
        "Content-Type: text/\(email.isHTML ? "html" : "plain"); charset=utf-8",
        "Content-Transfer-Encoding: \(plain ? "7bit" : "base64")",
    ]

    var headers = [
        "From: \(addressHeader(email.from))",
        "To: \(addressHeader(email.to))",
        "Subject: \(encodedHeader(email.subject))",
        "Date: \(formatter.string(from: date))",
        "Message-ID: <\(UUID().uuidString)@\(domain)>",
        "MIME-Version: 1.0",
    ]
    headers += email.headers.sorted { $0.key.lowercased() < $1.key.lowercased() }
        .map { "\($0.key): \(encodedHeader($0.value))" }
    var parts: [String]
    if email.attachments.isEmpty {
        headers += text
        parts = body
    } else {
        // Base64 has no hyphen, and the UUID keeps the boundary out of a plain body.
        let boundary = "roost-\(UUID().uuidString)"
        headers.append("Content-Type: multipart/mixed; boundary=\"\(boundary)\"")
        parts = ["--\(boundary)"] + text + [""] + body
        for attachment in email.attachments {
            parts += [
                "--\(boundary)",
                "Content-Type: \(attachment.contentType); \(parameter("name", attachment.filename))",
                "Content-Disposition: attachment; \(parameter("filename", attachment.filename))",
                "Content-Transfer-Encoding: base64",
                "",
                attachment.data.base64EncodedString(options: .lineLength76Characters),
            ]
        }
        parts.append("--\(boundary)--")
    }
    // Base64 lines never start with a dot, so the encoded parts need no stuffing.
    return (headers + [""] + parts).map { $0.hasPrefix(".") ? "." + $0 : $0 }.joined(separator: "\r\n")
}

/// The headers ``roost_smtpMessage(_:date:)`` writes itself, which `Email.headers` can't set.
private let roost_reservedMailHeaders: Set<String> = [
    "from", "to", "subject", "date", "message-id", "mime-version", "content-type", "content-transfer-encoding",
]

/// The name of the first custom header that can't be sent: one Roost writes
/// itself, a name outside printable ASCII or with a colon, or a value with a CR or LF.
func roost_invalidCustomHeader(in email: Email) -> String? {
    email.headers.keys.sorted().first { name in
        let value = email.headers[name] ?? ""
        return roost_reservedMailHeaders.contains(name.lowercased())
            || name.isEmpty
            || name.unicodeScalars.contains { !($0.value > 0x20 && $0.value < 0x7F) || $0 == ":" }
            || value.unicodeScalars.contains { $0 == "\r" || $0 == "\n" }
    }
}

/// `name="value"` for a printable ASCII value without quotes or backslashes;
/// otherwise RFC 2231's `name*=UTF-8''value`, percent-encoded.
private func parameter(_ name: String, _ value: String) -> String {
    let quotable = value.unicodeScalars.allSatisfy { $0.isASCII && $0.value >= 0x20 && $0 != "\"" && $0 != "\\" }
    if quotable { return "\(name)=\"\(value)\"" }
    let safe = CharacterSet.alphanumerics.intersection(CharacterSet(charactersIn: Unicode.Scalar(0)...Unicode.Scalar(127)))
        .union(CharacterSet(charactersIn: "!#$&+-.^_`|~"))
    return "\(name)*=UTF-8''\(value.addingPercentEncoding(withAllowedCharacters: safe) ?? "")"
}

/// `Name <address>` with the name encoded as `encodedHeader(_:)` encodes it when
/// it isn't ASCII. `SMTPDelivery` has already rejected an address outside ASCII.
private func addressHeader(_ value: String) -> String {
    guard !value.unicodeScalars.allSatisfy(\.isASCII), let open = value.lastIndex(of: "<") else { return value }
    var name = value[..<open].trimmingCharacters(in: .whitespaces)
    if name.count >= 2, name.hasPrefix("\""), name.hasSuffix("\"") { name = String(name.dropFirst().dropLast()) }
    return "\(encodedHeader(name)) <\(roost_mailAddress(value))>"
}

/// ASCII as it is; otherwise RFC 2047 encoded words of at most 75 characters,
/// each on its own folded line.
private func encodedHeader(_ value: String) -> String {
    guard !value.unicodeScalars.allSatisfy(\.isASCII) else { return value }
    var words: [String] = []
    var chunk = ""
    for character in value {
        // 45 bytes encode to 60 characters, plus 12 for `=?UTF-8?B?` and `?=`.
        if chunk.utf8.count + character.utf8.count > 45 {
            words.append(chunk)
            chunk = ""
        }
        chunk.append(character)
    }
    words.append(chunk)
    return words.map { "=?UTF-8?B?\(Data($0.utf8).base64EncodedString())?=" }.joined(separator: "\r\n ")
}
