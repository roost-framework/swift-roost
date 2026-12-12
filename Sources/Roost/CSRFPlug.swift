import Foundation
import HTTPTypes
import Nexus

// Nexus can mask the browser token. Remember which session issued it for this render.
enum FormCSRFKey: AssignKey {
    typealias Value = (session: String, token: String)
}

/// Roost's CSRF protection plug wrapping Nexus's `csrfProtection(_:)`.
///
/// Adds Roost-specific features on top of Nexus's core CSRF validation:
///
/// - **Explicit API opt-out** — `skipJSON: true` bypasses checks for JSON requests.
///   Only enable it for an API authenticated without cookies. The default protects JSON too.
/// - **Path exclusions** — The `except` parameter lists paths that skip validation
///   entirely (e.g., webhook endpoints).
/// - **Form rendering** — `conn.render(...)` supplies the token to Roost's
///   `<.form>` component automatically, without page-level token properties.
/// - **Multipart forms** — Reads the token from a `multipart/form-data` form
///   that `bodyParser()` parsed, such as a form with a file input. Nexus reads
///   a form's token from a URL-encoded body only.
/// - **Low-level assigns** — Injects `csrfToken` (the browser token) and
///   `csrfTag` (a ready-to-use `<input type="hidden">` element) into
///   `Connection.assigns` for use in templates.
///
/// Requires `session(store:)` earlier in the pipeline, normally installed by
/// configuring `RoostApp.sessionStore`.
///
/// ```swift
/// let sessionStore: (any SessionStore)? = MemorySessionStore()
/// var plugs: [Plug] {
///     [
///         bodyParser(),
///         roost_methodOverride(),
///         roost_csrfProtection(except: ["/webhooks/stripe"]),
///         // ...
///     ]
/// }
/// ```
///
/// In a typed ESW template rendered through `conn.render(...)`:
/// ```html
/// <.form action="/submit" method="post">
///   <input type="text" name="title">
///   <button>Submit</button>
/// </.form>
/// ```
///
/// - Parameters:
///   - except: Paths to skip CSRF validation for (exact match).
///   - skipJSON: Opt out of JSON checks for APIs authenticated without cookies.
///     Defaults to `false`.
/// - Returns: A plug that enforces CSRF protection with Roost conventions.
public func roost_csrfProtection(
    except: [String] = [],
    skipJSON: Bool = false
) -> Plug {
    let config = CSRFConfig()
    let nexusCSRF = csrfProtection(config)
    let exceptSet = Set(except)

    return { conn in
        let path = conn.request.path ?? "/"

        // Skip excluded paths
        if exceptSet.contains(path) {
            return injectCSRFAssigns(conn: conn, config: config)
        }

        // Skip JSON API requests — they use bearer tokens, not cookies
        if skipJSON, let contentType = conn.getReqHeader(.contentType),
           contentType.contains("application/json") {
            return conn
        }

        // Nexus reads a form's token from a URL-encoded body only. Give it the
        // token of a multipart form as the header it reads next, for the check alone.
        var checked = conn
        var multipart = false
        if conn.formParams[config.formParam] == nil,
           let token = conn.bodyParams[config.formParam], !token.isEmpty,
           let header = HTTPField.Name(config.headerName) {
            checked.request.headerFields[header] = token
            multipart = true
        }

        // Run Nexus CSRF validation
        let result = try await nexusCSRF(checked)

        // If halted (e.g. 403 Forbidden), return as-is
        guard !result.isHalted else {
            return result
        }

        // Inject csrfToken and csrfTag into assigns for templates
        // A passed check returns the connection it checked: keep the request as it came.
        return injectCSRFAssigns(conn: multipart ? conn : result, config: config)
    }
}

/// Generates or retrieves the CSRF token and injects it (along with an
/// HTML hidden input tag) into the connection's assigns.
private func injectCSRFAssigns(
    conn: Connection,
    config: CSRFConfig
) -> Connection {
    let (token, updated) = csrfToken(conn: conn, config: config)
    let tag = """
        <input type="hidden" name="\(config.formParam)" value="\(token)">
        """
    guard let session = updated.getSession(config.sessionKey), !session.isEmpty else { return updated }
    return updated
        .assign(FormCSRFKey.self, value: (session: session, token: token))
        .assign(key: "csrfToken", value: token)
        .assign(key: "csrfTag", value: tag)
}
