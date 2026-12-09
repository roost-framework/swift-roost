import Foundation

/// The runtime environment for a Roost application.
public enum Environment: String, Sendable {
    case dev
    case test
    case prod
}

/// Top-level Roost namespace.
public enum Roost {
    /// Task-local override used by in-process tests; does not mutate process globals.
    @TaskLocal public static var environmentOverride: Environment?

    public static var env: Environment { environmentOverride ?? processEnvironment }

    /// Current environment, read once at startup from the `ROOST_ENV`
    /// environment variable. Defaults to `.dev` when unset or unrecognized.
    private static let processEnvironment: Environment = {
        guard let raw = ProcessInfo.processInfo.environment["ROOST_ENV"] else {
            return .dev
        }
        return Environment(rawValue: raw) ?? .dev
    }()

    /// An absolute URL for `path` on the app's public address, for links that
    /// leave the request, such as one in an email.
    ///
    /// ```swift
    /// let link = try Roost.url("/password/reset/\(token)")  // https://example.com/password/reset/…
    /// ```
    ///
    /// The address comes from `ROOST_URL`, such as `https://example.com`, never
    /// from the request's `Host` header, which whoever sends the request
    /// chooses. Outside production, an unset `ROOST_URL` falls back to
    /// `http://ROOST_HOST:ROOST_PORT`, with the defaults of
    /// ``ServerConfig/fromEnvironment(defaultHost:defaultPort:)``.
    ///
    /// - Throws: ``ServerConfigError`` in production when `ROOST_URL` is unset.
    public static func url(_ path: String) throws -> String {
        try url(path, environment: ProcessInfo.processInfo.environment, env: env)
    }

    static func url(_ path: String, environment: [String: String], env: Environment) throws -> String {
        var base: String
        if let url = environment["ROOST_URL"], !url.isEmpty {
            base = url
        } else if env == .prod {
            throw ServerConfigError(messages: [
                "ROOST_URL is unset: set it to the app's public address, such as https://example.com, to build links."
            ])
        } else {
            // The defaults of `ServerConfig.fromEnvironment()`.
            base = "http://\(environment["ROOST_HOST"] ?? "127.0.0.1"):\(environment["ROOST_PORT"] ?? "8080")"
        }
        while base.hasSuffix("/") { base.removeLast() }
        return base + (path.hasPrefix("/") || path.isEmpty ? path : "/" + path)
    }
}
