import Foundation
import HTTPTypes
import Nexus
import NexusRouter
import NexusTest
import Roost

extension TestApp {
    /// The local links, form targets and redirect in `response` that no route
    /// serves for their method, as "METHOD /path". Empty when all resolve.
    ///
    /// It reads `href` of `<a>` elements as GET, `action` of `<form>`
    /// elements with the form's method or its hidden `_method` field, and the
    /// `Location` header as GET. Only paths that start with `/` are checked,
    /// without their query and fragment. A GET no route serves goes through
    /// the app once and counts as routed only when it answers with a 2xx
    /// status, so a file `roost_staticFiles()` serves counts, and a redirect
    /// from a plug that runs before the router, such as `requireAuth()`, doesn't.
    ///
    /// ```swift
    /// let queue = try await browser.get("/bookmarks")
    /// #expect(try await app.unroutedLinks(in: queue) == [])
    /// ```
    public func unroutedLinks(in response: TestResponse) async throws -> [String] {
        let stubs = routes.map { Route(method: $0.method, path: $0.path) { $0.respond(status: .noContent) } }
        let router = Router { stubs }
        var seen = Set<String>()
        var unrouted: [String] = []
        for (method, target) in linkTargets(in: response) {
            guard let path = localPath(target), seen.insert("\(method.rawValue) \(path)").inserted else { continue }
            let conn = TestConnection.build(method: method, path: path, body: .empty, headers: HTTPFields())
            var routed = try await router(conn).response.status == .noContent
            if !routed, method == .get {
                // Only a success counts: a plug that redirects every request, such as
                // `requireAuth()` in `plugs`, would otherwise hide a misspelled link.
                // Read the status alone: a static file's body is a stream `get(_:)` can't buffer.
                let status = try await Roost.$environmentOverride.withValue(.test) { try await plug(conn) }.response.status
                routed = status.kind == .successful
            }
            if !routed { unrouted.append("\(method.rawValue) \(path)") }
        }
        return unrouted
    }
}

/// The targets in a response, in the order they appear: links, forms, then
/// the `Location` header. ESW quotes every attribute with `"`, so patterns
/// read the HTML.
private func linkTargets(in response: TestResponse) -> [(HTTPRequest.Method, String)] {
    let html = response.text
    var targets: [(HTTPRequest.Method, String)] = []
    for link in html.matches(of: #/<a\s[^>]*>/#.ignoresCase()) {
        if let href = attribute("href", in: String(link.0)) { targets.append((.get, href)) }
    }
    for match in html.matches(of: #/<form(\s[^>]*)?>(.*?)</form>/#.ignoresCase().dotMatchesNewlines()) {
        let tag = match.1.map(String.init) ?? ""
        guard let action = attribute("action", in: tag) else { continue }
        var name = attribute("method", in: tag) ?? "GET"
        for input in match.2.matches(of: #/<input\s[^>]*>/#.ignoresCase())
        where attribute("name", in: String(input.0)) == "_method" {
            name = attribute("value", in: String(input.0)) ?? name
        }
        guard let method = HTTPRequest.Method(name.uppercased()) else { continue }
        targets.append((method, action))
    }
    if let location = response.headers[.location] {
        targets.append((.get, location))
    }
    return targets
}

/// The value of a tag's attribute, decoded from `&amp;`.
private func attribute(_ name: String, in tag: String) -> String? {
    for match in tag.matches(of: #/\s([\w:-]+)="([^"]*)"/#) where match.1.lowercased() == name {
        return match.2.replacingOccurrences(of: "&amp;", with: "&")
    }
    return nil
}

/// A target's path on this site, without its query and fragment, or `nil`
/// for another site, an anchor, `mailto:` or a relative path.
private func localPath(_ target: String) -> String? {
    let target = target.replacingOccurrences(of: "&amp;", with: "&")
    guard target.hasPrefix("/"), !target.hasPrefix("//") else { return nil }
    return String(target.prefix { $0 != "?" && $0 != "#" })
}
