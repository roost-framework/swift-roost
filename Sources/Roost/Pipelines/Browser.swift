import Nexus
import Foundation

/// The standard browser middleware. Configure `RoostApp.sessionStore` as well.
/// JSON requests are protected too. For a bearer-token API, leave its prefix
/// out of the CSRF check with `except:`, and mark it with ``acceptsJSON(under:)``:
///
/// ```swift
/// var plugs: [Plug] {
///     [requestId(), roost_requestLogger(), acceptsJSON(under: ["/api"])] + browserPlugs(except: ["/api"])
/// }
/// ```
///
/// Routes that take uploads get a larger limit by path prefix, which works
/// before routing, as `RoostApp.plugs` runs:
///
/// ```swift
/// var plugs: [Plug] { [requestId(), roost_requestLogger()] + browserPlugs(maxBodySizes: ["/photos": 20 << 20]) }
/// var maxRequestBodySize: Int { 20 << 20 }
/// ```
///
/// - Parameters:
///   - maxBodySize: The largest request body, in bytes, the routes accept; a
///     larger one is a 413. Default: 1 MiB.
///   - maxBodySizes: Limits for the routes under a path prefix, which take
///     the place of `maxBodySize` there. `"/photos"` covers `/photos` and
///     `/photos/new`, not `/photosets`; the longest prefix that covers a path
///     decides. None can exceed ``RoostApp/maxRequestBodySize``, beyond which
///     the server stops reading.
///   - except: Path prefixes the CSRF check leaves out, such as `"/api"` for
///     routes that authenticate with a bearer token rather than a cookie.
///     `"/api"` covers `/api` and `/api/v1/monitors`, not `/apis`. Their
///     requests still get a body parser, `_method` and the flash.
public func browserPlugs(
    maxBodySize: Int = 1_048_576, maxBodySizes: [String: Int] = [:], except: [String] = []
) -> [Plug] {
    let parsers = maxBodySizes.mapValues { bodyParser(.init(maxBodySize: $0)) }
    let fallback = bodyParser(.init(maxBodySize: maxBodySize))
    // Longest first, so the first prefix that covers a path is the most specific.
    let prefixes = parsers.keys.map { $0.count > 1 && $0.hasSuffix("/") ? String($0.dropLast()) : $0 }
        .sorted { $0.count > $1.count }
    let parse: Plug = { conn in
        let path = conn.request.path.map { String($0.prefix { $0 != "?" }) } ?? "/"
        let prefix = prefixes.first { $0 == "/" || path == $0 || path.hasPrefix($0 + "/") }
        let parser = prefix.flatMap { parsers[$0] ?? parsers[$0 + "/"] } ?? fallback
        return try await parser(conn)
    }
    let csrf = roost_csrfProtection()
    let unprotected = except.map(roost_normalizedPrefix)
    let protect: Plug = { conn in
        unprotected.isEmpty || !roost_path(conn, isUnder: unprotected) ? try await csrf(conn) : conn
    }
    return [parse, roost_methodOverride(), flashPlug(), protect]
}

/// Nexus's `methodOverride()`, which also reads `_method` from a
/// `multipart/form-data` form that `bodyParser()` parsed, such as an edit form
/// with a file input. Nexus reads a form's fields from a URL-encoded body only.
///
/// A POST whose form, or else query string, sets `_method` to `PUT`, `PATCH`
/// or `DELETE`, in any case, is routed as that method.
public func roost_methodOverride() -> Plug {
    { conn in
        guard conn.request.method == .post,
              let override = conn.bodyParams["_method"] ?? conn.formParams["_method"] ?? conn.queryParams["_method"]
        else { return conn }
        let method: HTTPRequest.Method? = switch override.uppercased() {
        case "PUT": .put
        case "PATCH": .patch
        case "DELETE": .delete
        default: nil
        }
        guard let method else { return conn }
        var copy = conn
        copy.request.method = method
        return copy
    }
}

extension Connection {
    public var csrfToken: String { assigns["csrfToken"] as? String ?? "" }
}
