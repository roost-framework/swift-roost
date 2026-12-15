import Foundation
import Logging
import Nexus
import NIOSSL
import Synchronization

// MARK: - Email

/// Represents a single email message.
public struct Email: Sendable {
    /// Recipient email address.
    public let to: String
    /// Sender email address.
    public let from: String
    /// Email subject line.
    public let subject: String
    /// Body content (plain text or HTML depending on `isHTML`).
    public let body: String
    /// Whether the body is HTML content.
    public let isHTML: Bool
    /// Files sent with the email, after its body.
    public let attachments: [EmailAttachment]
    /// Other headers, such as `Reply-To` or `List-Unsubscribe`, sent in the order
    /// of their names. A value that isn't ASCII is encoded as RFC 2047 words.
    ///
    /// ```swift
    /// Email(to: subscriber.email, from: "status@example.com", subject: "Incident resolved", body: text,
    ///       headers: ["List-Unsubscribe": "<\(unsubscribeURL)>",
    ///                 "List-Unsubscribe-Post": "List-Unsubscribe=One-Click"])
    /// ```
    ///
    /// The headers Roost writes itself (`From`, `To`, `Subject`, `Date`,
    /// `Message-ID`, `MIME-Version`, `Content-Type` and
    /// `Content-Transfer-Encoding`) can't be set here.
    public let headers: [String: String]

    public init(
        to: String,
        from: String,
        subject: String,
        body: String,
        isHTML: Bool = false,
        attachments: [EmailAttachment] = [],
        headers: [String: String] = [:]
    ) {
        self.to = to
        self.from = from
        self.subject = subject
        self.body = body
        self.isHTML = isHTML
        self.attachments = attachments
        self.headers = headers
    }
}

/// A file sent with an ``Email``.
///
/// ```swift
/// let invoice = EmailAttachment(filename: "invoice.pdf", contentType: "application/pdf", data: pdf)
/// try await conn.mailer.deliver(Email(to: customer.email, from: "billing@example.com",
///                                     subject: "Your invoice", body: "Attached.", attachments: [invoice]))
/// ```
public struct EmailAttachment: Sendable, Equatable {
    /// The name the recipient sees, in any script.
    public let filename: String
    /// The file's media type, such as `application/pdf`.
    public let contentType: String
    public let data: Data

    public init(filename: String, contentType: String = "application/octet-stream", data: Data) {
        self.filename = filename
        self.contentType = contentType
        self.data = data
    }
}

// MARK: - MailDelivery Protocol

/// Protocol for email delivery backends.
public protocol MailDelivery: Sendable {
    /// Delivers an email through the configured backend.
    func deliver(_ email: Email) async throws
}

// MARK: - LoggerDelivery

/// Development email backend that logs each email instead of sending it.
///
/// It logs the body, so a developer can follow the links in an email. A body
/// can hold credentials, such as a password reset link, so it's for
/// development: in production without `ROOST_SMTP_URL`, the default
/// ``RoostApp/mailer`` logs each email without its body.
public struct LoggerDelivery: MailDelivery {
    private let logger: Logger

    /// Creates a logger-based delivery backend.
    /// - Parameter label: Logger label. Defaults to "roost.mailer".
    public init(label: String = "roost.mailer") {
        self.logger = Logger(label: label)
    }

    init(logger: Logger) { self.logger = logger }

    public func deliver(_ email: Email) async throws {
        var metadata = Self.metadata(email)
        metadata["body"] = .string(email.body)
        logger.info("Email (dev mode — not sent)", metadata: metadata)
    }

    /// Everything but the body, with the attachments by name.
    static func metadata(_ email: Email) -> Logger.Metadata {
        var metadata: Logger.Metadata = [
            "to": .string(email.to),
            "from": .string(email.from),
            "subject": .string(email.subject),
            "isHTML": .string(String(email.isHTML)),
        ]
        if !email.attachments.isEmpty {
            metadata["attachments"] = .array(email.attachments.map {
                .string("\($0.filename) (\($0.contentType), \($0.data.count) bytes)")
            })
        }
        return metadata
    }
}

/// The default mailer in production without `ROOST_SMTP_URL`: logs each email
/// without its body, which can hold credentials, and warns once, on the first,
/// that none leaves the server.
actor ProductionLoggerDelivery: MailDelivery {
    private let logger: Logger
    private var warned = false

    init(logger: Logger = Logger(label: "roost.mailer")) { self.logger = logger }

    func deliver(_ email: Email) async throws {
        if !warned {
            warned = true
            logger.warning("""
                Mail isn't leaving the server: ROOST_SMTP_URL is unset in production, so emails are only logged, \
                without their body. Set ROOST_SMTP_URL, or declare `var mailer: any MailDelivery` on your RoostApp.
                """)
        }
        logger.info("Email (not sent)", metadata: LoggerDelivery.metadata(email))
    }
}

/// The default mailer when `ROOST_SMTP_URL` can't be parsed. `main()` stops the app with its error.
struct MisconfiguredDelivery: MailDelivery {
    let error: MailError

    func deliver(_ email: Email) async throws { throw error }
}

extension Mailer {
    /// ``RoostApp/mailer``'s default: ``SMTPDelivery`` for `ROOST_SMTP_URL`
    /// when it's set, otherwise a logger.
    ///
    /// Return it from your own `mailer` to keep the default everywhere but in
    /// one environment, such as a local relay in development:
    ///
    /// ```swift
    /// var mailer: any MailDelivery {
    ///     Roost.env == .dev
    ///         ? SMTPDelivery(host: "localhost", port: 1025, username: "", password: "", security: .none)
    ///         : Mailer.environmentDelivery()
    /// }
    /// ```
    ///
    /// A `ROOST_SMTP_URL` that can't be read gives a mailer that `main()`
    /// refuses, so the app stops at launch, as with the default.
    public static func environmentDelivery(
        _ environment: [String: String] = ProcessInfo.processInfo.environment, env: Environment = Roost.env
    ) -> any MailDelivery {
        if let url = environment["ROOST_SMTP_URL"], !url.isEmpty {
            do { return try SMTPDelivery(url: url) }
            catch { return MisconfiguredDelivery(error: .invalidURL(MailError.smtpURLRequirements)) }
        }
        return env == .prod ? ProductionLoggerDelivery() : LoggerDelivery()
    }
}

// MARK: - TestDelivery

/// Test email backend that collects sent emails for assertions.
public actor TestDelivery: MailDelivery {
    /// All emails that have been delivered through this backend.
    public private(set) var sentEmails: [Email] = []

    public init() {}

    public func deliver(_ email: Email) async throws {
        sentEmails.append(email)
    }

    /// Clears all collected emails for test isolation.
    public func reset() {
        sentEmails = []
    }
}

// MARK: - MailError

/// Why an email wasn't sent.
public enum MailError: Error, Equatable, Sendable {
    /// The recipient, the sender or the subject, named by the associated value
    /// (`"to"`, `"from"` or `"subject"`), contains a CR or LF, which would let it
    /// add headers of its own, or the recipient's or sender's address can't be
    /// sent as it is. `"attachment"` names an attachment whose filename holds a
    /// control character, or whose content type isn't a media type such as
    /// `application/pdf`. Any other value names a header from ``Email/headers``
    /// that Roost writes itself, whose name isn't printable ASCII without a colon,
    /// or whose value contains a CR or LF.
    case invalidHeader(String)
    /// An SMTP URL that can't be read. The associated value says what an SMTP
    /// URL needs; it never holds the URL, whose user info is a credential.
    case invalidURL(String)
    /// The SMTP server refused a command with this reply.
    case rejected(code: Int, message: String)
    /// The SMTP server didn't offer what the delivery needs, such as STARTTLS or
    /// a supported AUTH mechanism, closed the connection, or took too long.
    case protocolError(String)
}

extension MailError {
    static let smtpURLRequirements = """
        The SMTP URL can't be read. Its scheme must be smtp or smtps, it needs a host, \
        reserved characters in the username and password must be percent-encoded, \
        and its only option is ?tls=none on smtp, for a relay without TLS.
        """
}

// MARK: - SMTPDelivery

/// Sends each email over SMTP, on its own connection.
///
/// Every email provider offers an SMTP relay. Set `ROOST_SMTP_URL` and the
/// default ``RoostApp/mailer`` uses it:
///
/// ```sh
/// ROOST_SMTP_URL=smtps://apikey:secret@smtp.example.com:465
/// ```
///
/// The client authenticates with AUTH PLAIN or AUTH LOGIN, whichever the server
/// offers, and skips authentication when the username is empty.
public struct SMTPDelivery: MailDelivery {
    /// How the connection to the server is secured.
    public enum Security: Sendable {
        /// TLS from the first byte, usually on port 465.
        case implicitTLS
        /// A plain connection upgraded with STARTTLS, usually on port 587.
        /// The delivery fails if the server doesn't offer STARTTLS.
        case startTLS
        /// No encryption: the password crosses the network in the clear.
        /// For a relay on the same machine, such as Mailpit.
        case none
    }

    let host: String
    let port: Int
    let username: String
    let password: String
    let security: Security
    /// The TLS settings for both kinds of TLS. Tests trust their own certificate here.
    var tlsConfiguration = TLSConfiguration.makeClientConfiguration()
    /// How long one email may take, from connecting to the server's last answer.
    var timeout: Duration = .seconds(60)

    /// Reads the server and credentials from a URL.
    ///
    /// `smtps://user:password@host:465` uses implicit TLS, and
    /// `smtp://user:password@host:587` requires STARTTLS. The port defaults to
    /// 465 and 587 respectively. `smtp://localhost:1025?tls=none` sends without
    /// encryption, to a relay on the same machine such as Mailpit; its port
    /// defaults to 25. Percent-encode reserved characters in the username and
    /// password.
    ///
    /// - Throws: ``MailError/invalidURL(_:)`` for another scheme, a URL without
    ///   a host, another `tls` option, or a URL that can't be parsed, such as a
    ///   password with an unencoded `/`, `#` or `?`. The error doesn't contain the URL.
    public init(url: String) throws {
        guard let components = URLComponents(string: url), let host = components.host, !host.isEmpty else {
            throw MailError.invalidURL(MailError.smtpURLRequirements)
        }
        var security: Security
        switch components.scheme?.lowercased() {
        case "smtps": security = .implicitTLS
        case "smtp": security = .startTLS
        default: throw MailError.invalidURL(MailError.smtpURLRequirements)
        }
        // Encryption is dropped only by name, and only from smtp, which would otherwise require STARTTLS.
        if let option = components.queryItems?.first(where: { $0.name == "tls" })?.value {
            guard option == "none", security == .startTLS else { throw MailError.invalidURL(MailError.smtpURLRequirements) }
            security = .none
        }
        let defaultPort = switch security {
        case .implicitTLS: 465
        case .startTLS: 587
        case .none: 25
        }
        self.init(
            host: host,
            port: components.port ?? defaultPort,
            username: components.user ?? "",
            password: components.password ?? "",
            security: security
        )
    }

    /// Creates an SMTP delivery backend.
    public init(
        host: String,
        port: Int = 587,
        username: String,
        password: String,
        security: Security = .startTLS
    ) {
        self.host = host
        self.port = port
        self.username = username
        self.password = password
        self.security = security
    }

    /// Creates an SMTP delivery backend. `useTLS` means implicit TLS on port 465
    /// and STARTTLS on any other port; `false` means ``Security/none``.
    public init(
        host: String,
        port: Int = 587,
        username: String,
        password: String,
        useTLS: Bool
    ) {
        self.init(
            host: host, port: port, username: username, password: password,
            security: useTLS ? (port == 465 ? .implicitTLS : .startTLS) : .none
        )
    }

    /// Sends `email`, on a connection opened for it.
    ///
    /// - Throws: ``MailError/invalidHeader(_:)`` before connecting when the
    ///   recipient, the sender or the subject contains CR or LF, or when the
    ///   address of the recipient or the sender, the part inside `<…>` if
    ///   there is one, is empty, isn't ASCII, or contains `<`, `>`, whitespace
    ///   or a control character;
    ///   ``MailError/rejected(code:message:)`` when the server refuses a command.
    public func deliver(_ email: Email) async throws {
        for (field, value) in [("to", email.to), ("from", email.from), ("subject", email.subject)]
        where value.unicodeScalars.contains(where: { $0 == "\r" || $0 == "\n" }) {
            throw MailError.invalidHeader(field)
        }
        // Both go into the attachment's headers.
        for attachment in email.attachments
        where attachment.filename.unicodeScalars.contains(where: { $0.properties.generalCategory == .control })
            || attachment.contentType.wholeMatch(of: #/[A-Za-z0-9!#$&^_.+-]+\/[A-Za-z0-9!#$&^_.+-]+/#) == nil {
            throw MailError.invalidHeader("attachment")
        }
        if let name = roost_invalidCustomHeader(in: email) { throw MailError.invalidHeader(name) }
        // `MAIL FROM:<…>` and `RCPT TO:<…>` interpolate the address: an angle bracket or a
        // space would let it close the path and add an SMTP parameter. Without SMTPUTF8,
        // which the client doesn't use, an address must be ASCII.
        let from = roost_mailAddress(email.from)
        let to = roost_mailAddress(email.to)
        for (field, address) in [("to", to), ("from", from)]
        where address.isEmpty || address.unicodeScalars.contains(where: { scalar in
            !scalar.isASCII || scalar == "<" || scalar == ">" || scalar.properties.isWhitespace
                || scalar.properties.generalCategory == .control
        }) {
            throw MailError.invalidHeader(field)
        }
        let client = SMTPClient(
            host: host, port: port, username: username, password: password, security: security,
            tlsConfiguration: tlsConfiguration, timeout: timeout
        )
        try await client.send(from: from, to: to, message: roost_smtpMessage(email))
    }
}

// MARK: - Mailer Facade

/// Global mailer facade. Configured with a ``MailDelivery`` backend and accessed
/// throughout the application to send emails.
///
/// ```swift
/// // Configure at startup (e.g., in willStart)
/// Mailer.delivery = LoggerDelivery()
///
/// // Send an email from anywhere
/// try await Mailer.deliver(Email(
///     to: "user@example.com",
///     from: "noreply@app.com",
///     subject: "Welcome!",
///     body: "Thanks for signing up."
/// ))
/// ```
public enum Mailer {
    private static let _delivery = Mutex<(any MailDelivery)?>(nil)

    /// The active email delivery backend.
    ///
    /// `RoostApp.main()` sets it to ``RoostApp/mailer``. Until something sets
    /// it, it's a ``LoggerDelivery``. In a request, prefer
    /// ``Nexus/Connection/mailer``, which `TestApp` replaces with its mailbox.
    public static var delivery: any MailDelivery {
        get { _delivery.withLock { $0 ?? LoggerDelivery() } }
        set { _delivery.withLock { $0 = newValue } }
    }

    /// Sends an email through the configured delivery backend.
    /// - Parameter email: The email to send.
    public static func deliver(_ email: Email) async throws {
        try await delivery.deliver(email)
    }
}

// MARK: - Connection

/// The app's mailer on each request, set from ``RoostApp/mailer``.
public enum MailerKey: AssignKey {
    public typealias Value = any MailDelivery
}

extension Connection {
    /// The app's mailer, from ``RoostApp/mailer``. `TestApp` sets it to its
    /// `mailbox`.
    ///
    /// ```swift
    /// try await conn.mailer.deliver(Email(
    ///     to: user.email, from: "noreply@example.com",
    ///     subject: "Confirm your account", body: "Open \(try Roost.url("/confirm/\(token)"))"))
    /// ```
    ///
    /// On a connection that didn't come through a Roost app, it's ``Mailer/delivery``.
    public var mailer: any MailDelivery { self[MailerKey.self] ?? Mailer.delivery }
}
