import Foundation
import HTTPTypes
import Nexus

// MARK: - HTTPS Redirect Plug

/// A plug that redirects HTTP requests to HTTPS.
///
/// Returns a 308 Permanent Redirect to the HTTPS equivalent of the
/// original URL. Skips requests that already arrived via HTTPS.
///
/// A request arrived via HTTPS when (in order):
/// 1. the app serves TLS itself, with `ServerConfig(tls:)`
/// 2. the `X-Forwarded-Proto` header equals `"https"`
/// 3. the `X-Forwarded-Ssl` header equals `"on"`
///
/// Otherwise the request is assumed to be plaintext HTTP and is redirected.
/// Behind a proxy that ends TLS, the proxy must send `X-Forwarded-Proto`.
///
/// ```swift
/// var plugs: [Plug] {
///     [httpsRedirect(), roost_requestLogger()]
/// }
/// ```
///
/// The plug constructs the redirect URL by swapping the scheme to
/// `https://` while preserving the original host, path, and query string.
/// If the `Host` header is unavailable, falls back to `localhost`.
public func httpsRedirect() -> Plug {
    { conn in
        guard !conn.roost_isHTTPS else {
            return conn
        }

        let hostHeader = HTTPField.Name("Host")!
        let host = conn.request.headerFields[hostHeader] ?? "localhost"
        let pathAndQuery = conn.request.path ?? "/"
        let httpsURL = "https://\(host)\(pathAndQuery)"

        var result = conn
        result.isHalted = true
        result.response.status = .permanentRedirect
        result.response.headerFields[.location] = httpsURL
        return result
    }
}

// MARK: - HTTPS Detection

/// Set by the request pipeline when the app serves TLS itself (`ServerConfig(tls:)`).
/// Hummingbird reports `http` as the scheme of an HTTP/1.1 request it received
/// over TLS, so the request's scheme can't tell.
enum ServesTLSKey: AssignKey {
    typealias Value = Bool
}

extension Connection {
    /// Whether the client reached the app over HTTPS: the app served the request
    /// over its own TLS, or a proxy that ended TLS says so in `X-Forwarded-Proto`
    /// or `X-Forwarded-SSL`.
    var roost_isHTTPS: Bool {
        if self[ServesTLSKey.self] == true { return true }
        if let proto = request.headerFields[.xForwardedProto] {
            return proto.lowercased() == "https"
        }
        if let ssl = request.headerFields[.xForwardedSsl] {
            return ssl.lowercased() == "on"
        }
        return false
    }
}

// MARK: - Forwarded headers

extension HTTPField.Name {
    static let xForwardedProto = Self("X-Forwarded-Proto")!
    static let xForwardedSsl = Self("X-Forwarded-SSL")!
}
