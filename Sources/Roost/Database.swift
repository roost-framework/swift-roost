import Foundation
import NIOSSL
import Spectro

/// Database connection configuration.
public struct Database: Sendable {
    /// Whether the connection to PostgreSQL is encrypted, and how much of the
    /// server's certificate is checked. The cases are libpq's `sslmode` values.
    public enum TLS: String, Sendable {
        /// No encryption.
        case disable
        /// Encrypted, without checking the server's certificate.
        case require
        /// Encrypted, and a trusted authority must have signed the certificate.
        case verifyCA = "verify-ca"
        /// Encrypted, and the certificate must also name the host.
        case verifyFull = "verify-full"
    }

    /// Limits for one application's Spectro pool, shared by requests and live pages.
    public struct Pool: Sendable {
        public let maxConnections: Int
        public let acquireTimeout: Duration

        /// The timeout applies only while waiting for a connection.
        public init(maxConnections: Int, acquireTimeout: Duration = .seconds(10)) {
            precondition(maxConnections > 0 && acquireTimeout > .zero)
            self.maxConnections = maxConnections
            self.acquireTimeout = acquireTimeout
        }
    }

    /// When omitted, Spectro uses its own defaults.
    public let pool: Pool?
    public let hostname: String
    public let port: Int
    public let username: String
    public let password: String
    public let database: String
    public let tls: TLS

    public init(
        hostname: String,
        port: Int,
        username: String,
        password: String,
        database: String,
        tls: TLS = .disable,
        pool: Pool? = nil
    ) {
        self.hostname = hostname
        self.port = port
        self.username = username
        self.password = password
        self.database = database
        self.pool = pool
        self.tls = tls
    }

    /// Creates a Postgres configuration from the environment, with defaults
    /// for local development.
    ///
    /// `DATABASE_URL`, when set, supplies every part it contains:
    /// `postgres://user:password@host:port/database?sslmode=require`. Its
    /// `sslmode` is `disable`, `require`, `verify-ca`, or `verify-full`, and
    /// the connection is unencrypted without one. Percent-encode reserved
    /// characters in the username and password. The process stops at launch
    /// when the URL can't be read.
    ///
    /// `DB_HOST`, `DB_PORT`, `DB_USER`, `DB_PASSWORD`, and `DB_NAME` supply
    /// the parts the URL leaves out, or all of them without a URL. An argument
    /// other than `database` takes precedence over both.
    ///
    /// `database` is a base name. In `.dev` and `.test` it gets a `_dev` or
    /// `_test` suffix, and `.prod` uses it unchanged. A name in `DATABASE_URL`
    /// or `DB_NAME` replaces it in development and production. Tests read
    /// `ROOST_TEST_DATABASE_URL` and `ROOST_TEST_DB_NAME` instead, so a
    /// development or deployment URL cannot redirect test migrations.
    /// Production stops at launch without an explicit name.
    public static func postgres(
        hostname: String? = nil,
        port: Int? = nil,
        username: String? = nil,
        password: String? = nil,
        database: String? = nil,
        tls: TLS? = nil,
        pool: Pool? = nil
    ) -> Database {
        postgres(
            hostname: hostname, port: port, username: username, password: password, database: database, tls: tls,
            pool: pool, environment: ProcessInfo.processInfo.environment)
    }

    static func postgres(
        hostname: String? = nil,
        port: Int? = nil,
        username: String? = nil,
        password: String? = nil,
        database: String? = nil,
        tls: TLS? = nil,
        pool: Pool? = nil,
        environment env: [String: String]
    ) -> Database {
        let testing = Roost.env == .test
        let url = env[testing ? "ROOST_TEST_DATABASE_URL" : "DATABASE_URL"].map { value in
            guard let url = DatabaseURL(value) else { fatalError(DatabaseURL.requirements) }
            return url
        }

        let resolvedDatabase: String = {
            if let explicit = url?.database ?? env[testing ? "ROOST_TEST_DB_NAME" : "DB_NAME"] {
                return explicit
            }
            guard let base = database else {
                if Roost.env == .prod {
                    fatalError("DATABASE_URL or the DB_NAME environment variable is required in production")
                }
                return "roost_\(Roost.env.rawValue)"
            }
            switch Roost.env {
            case .dev:
                return "\(base)_dev"
            case .test:
                return "\(base)_test"
            case .prod:
                return base
            }
        }()

        return Database(
            hostname: hostname ?? url?.hostname ?? env["DB_HOST"] ?? "localhost",
            port: port ?? url?.port ?? env["DB_PORT"].flatMap(Int.init) ?? 5432,
            username: username ?? url?.username ?? env["DB_USER"] ?? "postgres",
            password: password ?? url?.password ?? env["DB_PASSWORD"] ?? "postgres",
            database: resolvedDatabase,
            tls: tls ?? url?.tls ?? .disable,
            pool: pool
        )
    }

    /// NIOSSL's configuration for ``tls``, or `nil` for an unencrypted connection.
    var tlsConfiguration: TLSConfiguration? {
        var configuration = TLSConfiguration.makeClientConfiguration()
        switch tls {
        case .disable: return nil
        case .require: configuration.certificateVerification = .none
        case .verifyCA: configuration.certificateVerification = .noHostnameVerification
        case .verifyFull: break
        }
        return configuration
    }

    /// Spectro's configuration for this database, or for `database` on the same server.
    package func spectroConfiguration(database: String? = nil) -> DatabaseConfiguration {
        if let pool {
            // Spectro multiplies the two factors to set a single, process-wide limit.
            return DatabaseConfiguration(
                hostname: hostname, port: port, username: username, password: password,
                database: database ?? self.database, maxConnectionsPerEventLoop: pool.maxConnections,
                numberOfThreads: 1, tlsConfiguration: tlsConfiguration, connectionAcquireTimeout: pool.acquireTimeout)
        }
        return DatabaseConfiguration(
            hostname: hostname, port: port, username: username, password: password,
            database: database ?? self.database, tlsConfiguration: tlsConfiguration)
    }
}

/// The parts of a `DATABASE_URL`.
struct DatabaseURL {
    /// What the URL has to look like. It leaves the URL out, because the URL holds the password.
    static let requirements =
        "DATABASE_URL must be postgres://user:password@host:port/database, "
        + "with an optional sslmode of disable, require, verify-ca, or verify-full"

    let hostname: String
    let port: Int?
    let username: String?
    let password: String?
    let database: String?
    let tls: Database.TLS?

    /// `nil` for another scheme, a URL without a host, an `sslmode` Roost
    /// doesn't support, or a URL that can't be parsed. Other query items are ignored.
    init?(_ string: String) {
        guard let components = URLComponents(string: string),
            ["postgres", "postgresql"].contains(components.scheme?.lowercased() ?? ""),
            let host = components.host, !host.isEmpty
        else { return nil }
        var tls: Database.TLS?
        if let mode = components.queryItems?.first(where: { $0.name == "sslmode" })?.value {
            guard let supported = Database.TLS(rawValue: mode) else { return nil }
            tls = supported
        }
        let name = String(components.path.drop(while: { $0 == "/" }))
        self.hostname = host
        self.port = components.port
        self.username = components.user
        self.password = components.password
        self.database = name.isEmpty ? nil : name
        self.tls = tls
    }
}
