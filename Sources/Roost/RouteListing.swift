import Foundation
import Nexus
import NexusRouter

// MARK: - What routes know about their handlers

/// What `App routes --format json` reports about the handler of a route that one of
/// Roost's helpers built. A route built from a closure, as with Nexus's `GET(_:_:)`, has none.
package enum RouteHandler: Sendable, Equatable {
    /// `GET("/", PageController.self, .home)`, or a route of `resources`.
    case controller(String, action: String)
    /// The page that `live(_:_:title:)` serves.
    case live(page: String)
    /// A live page's stream or event endpoint under `<path>/_live/`, or the client
    /// script of a `LiveRoute`, which the page's own JavaScript requests.
    case liveTransport(page: String, endpoint: String)
    /// The ESW client that every page `live(_:_:title:)` serves loads, at `/_live/assets/`.
    case liveClient
}

/// Records the handlers of the routes Roost's helpers build, bound only while
/// `App routes --format json` evaluates the app's routes.
///
/// A `Route` holds only its method, path, and handler closure, and `scope`
/// rebuilds routes from those. So each route a helper builds carries a
/// tag at the end of its path, which a scope's prefix leaves at the end:
/// `/monitors/:id` + `\0` + the index of its handler here. The server never
/// binds a describer, so its routes are built as before and carry no tag.
package final class RouteDescriber: @unchecked Sendable {
    @TaskLocal package static var current: RouteDescriber?

    /// Starts a route's tag. NUL can't appear in a request path.
    static let tag: Character = "\u{0}"

    // `lock` guards `handlers`: a builder may build routes from several tasks.
    private let lock = NSLock()
    private var handlers: [RouteHandler] = []

    package init() {}

    func tagged(_ route: Route, _ handler: RouteHandler) -> Route {
        let index = lock.withLock {
            handlers.append(handler)
            return handlers.count - 1
        }
        return Route(method: route.method, path: route.path + "\(Self.tag)\(index)", handler: route.handler)
    }

    /// A tagged route's path without its tag, and the handler the tag names.
    package func untagged(_ path: String) -> (path: String, handler: RouteHandler?) {
        guard let start = path.firstIndex(of: Self.tag) else { return (path, nil) }
        let digits = path[path.index(after: start)...].prefix(while: \.isASCII).prefix(while: \.isNumber)
        // Something that appended to the path after the tag keeps its addition.
        let rest = path[digits.endIndex...]
        let handler = Int(digits).flatMap { index in lock.withLock { handlers.indices.contains(index) ? handlers[index] : nil } }
        return (String(path[..<start]) + rest, handler)
    }
}

/// `route`, tagged with `handler` while `App routes --format json` describes the routes.
func roost_described(_ route: Route, _ handler: @autoclosure () -> RouteHandler) -> Route {
    RouteDescriber.current?.tagged(route, handler()) ?? route
}

// MARK: - App routes

/// One line of the JSON Lines that `App routes --format json` writes (protocol 1).
///
/// The first line is `{"command":"routes","protocol":1,"type":"begin"}`, then one
/// `route` line per route in the order the app declares them (then the live client's route, if
/// the app has a live page), then a `summary` line with their count.
/// Readers skip a type they don't know and fields they don't read; a later protocol
/// adds fields and types without changing these.
package struct RouteListingLine: Codable, Equatable {
    package static let protocolVersion = 1

    package var type: String
    package var `protocol`: Int?
    package var command: String?
    package var count: Int?
    package var method: String?
    package var path: String?
    /// `controller`, `live`, or `closure`.
    package var handler: String?
    package var controller: String?
    package var action: String?
    /// The live page's type, for its page route and its `_live/` endpoints. The
    /// client every page loads from `/_live/assets/` belongs to no page.
    package var page: String?
    /// Whether only the live page's own JavaScript requests this route.
    package var `internal`: Bool?
    /// `assets`, `stream`, or `event`, for a live page's `_live/` endpoint.
    package var endpoint: String?

    package static func begin() -> Self {
        Self(type: "begin", protocol: protocolVersion, command: "routes")
    }

    package static func summary(count: Int) -> Self {
        Self(type: "summary", command: "routes", count: count)
    }

    package static func route(method: String, path: String, handler: RouteHandler?) -> Self {
        var line = Self(type: "route", method: method, path: path, handler: "closure", internal: false)
        switch handler {
        case .controller(let controller, let action)?:
            line.handler = "controller"
            line.controller = controller
            line.action = action
        case .live(let page)?:
            line.handler = "live"
            line.page = page
        case .liveTransport(let page, let endpoint)?:
            line.handler = "live"
            line.page = page
            line.internal = true
            line.endpoint = endpoint
        case .liveClient?:
            line.handler = "live"
            line.internal = true
            line.endpoint = "assets"
        case nil:
            break
        }
        return line
    }
}

extension RoostApp {
    /// What `App routes --format json` prints: a `begin` line, a line per route
    /// with what is known of its handler, and a `summary` line.
    package var roost_routeListing: String {
        let describer = RouteDescriber()
        let routes = RouteDescriber.$current.withValue(describer) { self.roost_routes }
        let lines = [RouteListingLine.begin()]
            + routes.map { route in
                let (path, handler) = describer.untagged(route.path)
                return RouteListingLine.route(method: route.method.rawValue, path: path, handler: handler)
            }
            + [RouteListingLine.summary(count: routes.count)]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return lines.map { String(decoding: (try? encoder.encode($0)) ?? Data(), as: UTF8.self) }.joined(separator: "\n")
    }

    /// Runs `App routes [--format text|json]`, and returns its exit status.
    ///
    /// Other arguments are ignored, as they were before `--format`.
    package func runRoutesCommand(_ arguments: [String]) -> Int32 {
        var format = "text"
        var remaining = arguments[...]
        while let argument = remaining.popFirst() {
            if argument == "--format" {
                guard let value = remaining.popFirst() else { return routesUsage("--format needs text or json.") }
                format = value
            } else if argument.hasPrefix("--format=") {
                format = String(argument.dropFirst("--format=".count))
            }
        }
        switch format {
        case "text": print(roost_routeTable)
        case "json": print(roost_routeListing)
        default: return routesUsage("Unknown format '\(format)'. Use text or json.")
        }
        return 0
    }

    private func routesUsage(_ problem: String) -> Int32 {
        FileHandle.standardError.write(Data("Error: \(problem)\nUsage: routes [--format text|json]\n".utf8))
        return 64
    }
}
