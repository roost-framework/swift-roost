import ESWLive
import Foundation
import Logging
import Nexus
import NexusRouter
import ServiceLifecycle

/// Serves a live page at `path`, with its stream and events under
/// `path/_live/`, like Phoenix's `live "/path", Module`.
///
/// ```swift
/// scope("/", through: [requireAuth()]) {
///     live("/bookmarks", BookmarksLive(), title: "Your reading queue")
/// }
/// ```
///
/// The page's URLs come from the request's own path, so a `scope` prefix
/// applies to all three routes and the scope's plugs run on every request.
/// The page's `LiveContext` holds the query parameters and the path
/// parameters, which win, and the request's URL, which
/// ``LivePage/handleParams(_:state:conn:)`` receives after the page mounts.
/// `authorize` runs on all three routes.
///
/// Every live page loads ESW's client from one path for the whole app,
/// `/_live/assets/esw-live.js`, which the app serves once it has a live page.
/// Pages then share one instance of the module, so an app's script can
/// `import { registerHooks } from "/_live/assets/esw-live.js"` for all of them.
/// The client is the same public file for everyone: no scope plug or
/// `authorize` runs for it.
///
/// `title` names every page the route serves. A page whose title depends on
/// its state, such as the record it shows, returns it from `title(_:)` instead,
/// like Phoenix's `page_title`: the first response and every update use it.
///
/// The app runs the page's host and stops it with the server, `TestApp`
/// stops it in `shutdown()`, and broadcasts sent with
/// ``RoostPubSub/broadcast(_:to:)`` reach it. Outside ``RoostApp/routes``,
/// such as in a `Router` built by hand, the page is served but nothing stops
/// its host and no broadcast reaches it.
///
/// - Precondition: `path` has no wildcard.
public func live<Page: LivePage>(
    _ path: String, _ page: Page, title: String = "",
    capacity: Int = 1_000, lifetime: Duration = .seconds(3_600),
    authorize: @escaping @Sendable (Connection) async throws -> Void = { _ in }
) -> [Route] where Page.Info: Codable {
    precondition(path.hasPrefix("/") && !path.contains("*"), "A live page's path starts with / and has no wildcard: \(path)")
    let base = (path.hasSuffix("/") ? String(path.dropLast()) : path) + "/_live"
    let route = LiveRoute(page, path: base, capacity: capacity, lifetime: lifetime, relay: nil, authorize: authorize)
    LiveRegistry.current?.register(route)
    LiveClientDemand.current?.record()
    let page = GET(path) { conn in
        // The request's path carries the scope's prefix and the page's parameters.
        let own = "/" + conn.pathInfo.joined(separator: "/")
        let context = LiveContext(parameters: conn.queryParams.merging(conn.params) { $1 },
                                  location: LiveLocation(url: conn.request.path ?? "/"))
        return try await route.render(conn, title: title, context: context,
                                      transport: (own == "/" ? "" : own) + "/_live", client: liveClientPath)
    }
    return [roost_described(page, .live(page: String(describing: Page.self)))] + route.transportRoutes(at: base, id: "live_id")
}

/// Where every page that ``live(_:_:title:capacity:lifetime:authorize:)`` serves loads ESW's client.
let liveClientPath = "/_live/assets/esw-live.js"

/// `GET <base>/assets/:<asset>`, which serves ESW's client scripts, whatever
/// the request's session.
func roost_liveClient(at base: String, asset: String) -> Route {
    GET("\(base)/assets/:\(asset)") { conn in
        guard let name = conn.params[asset], let source = LiveAssets.javascript(named: name) else {
            return conn.respond(status: .notFound, body: .empty)
        }
        return conn.respond(status: .ok, body: .string(source))
            .putRespHeader(.contentType, "text/javascript; charset=utf-8")
            .putRespHeader(.cacheControl, "no-cache")
    }
}

/// Records whether the app's routes declare a live page, while
/// ``RoostApp/roost_routes`` evaluates them.
final class LiveClientDemand: @unchecked Sendable {
    @TaskLocal static var current: LiveClientDemand?

    // `lock` guards `recorded`: a builder may build routes from several tasks.
    private let lock = NSLock()
    private var recorded = false

    func record() { lock.withLock { recorded = true } }
    var isRecorded: Bool { lock.withLock { recorded } }
}

extension RoostApp {
    /// The app's `routes`, then, once they declare a live page, the route that
    /// serves ESW's client at `/_live/assets/`. The server, `TestApp`, and
    /// `App routes` all read the routes from here.
    package var roost_routes: [Route] {
        let demand = LiveClientDemand()
        let routes = LiveClientDemand.$current.withValue(demand) { self.routes }
        guard demand.isRecorded else { return routes }
        return routes + [roost_described(roost_liveClient(at: "/_live", asset: "live_asset"), .liveClient)]
    }
}

extension Connection {
    /// Closes this session's live pages. Call it before login and logout.
    ///
    /// It closes the pages that ``live(_:_:title:capacity:lifetime:authorize:)``
    /// serves, including their open streams. A ``LiveRoute`` created by hand
    /// needs its own ``LiveRoute/invalidate(_:)``.
    public func invalidateLivePages() async {
        await self[LiveRegistryKey.self]?.invalidate(self)
    }
}

/// The live pages one app pipeline serves. It delivers the broadcasts of its
/// PubSub to them, closes a session's pages, and stops their hosts.
package final class LiveRegistry: Service, @unchecked Sendable {
    /// The registry that ``live(_:_:title:capacity:lifetime:authorize:)`` adds its
    /// page to, bound while the pipeline evaluates the app's routes.
    @TaskLocal static var current: LiveRegistry?

    private struct Page: Sendable {
        /// The full name of the page's `Info`, which a broadcast's tag must match.
        let type: String
        let deliver: @Sendable (_ json: Data, _ topic: String, _ sender: String) -> Void
        let invalidate: @Sendable (Connection) async -> Void
        let shutdown: @Sendable () async -> Void
    }

    private let pubSub: any RoostPubSub
    private let lock = NSLock()
    private var pages: [Page] = []
    private var subscription: SubscriptionToken?

    package init(pubSub: any RoostPubSub) {
        self.pubSub = pubSub
        let token = pubSub.subscribe(liveBroadcastTopic) { [weak self] message in self?.receive(message) }
        lock.withLock { subscription = token }
    }

    func register<View: LivePage>(_ route: LiveRoute<View>) where View.Info: Codable {
        let type = liveBroadcastName(View.Info.self)
        if pubSub is ValkeyPubSub, type.contains("(unknown context at $") {
            Logger(label: "roost.live").warning(
                "Private live Info on \(route.path) needs a LiveBroadcastMessage.broadcastName across replicas.")
        }
        let page = Page(type: type, deliver: { json, topic, sender in
            guard let info = try? JSONDecoder().decode(View.Info.self, from: json) else {
                Logger(label: "roost.live").error("Live page couldn't decode a broadcast", metadata: ["topic": .string(topic)])
                return
            }
            route.deliver(info, to: topic, except: sender)
        }, invalidate: { await route.invalidate($0) }, shutdown: { await route.shutdown() })
        lock.withLock { pages.append(page) }
    }

    private func receive(_ message: PubSubMessage) {
        guard let topic = message.payload["topic"] as? String, let type = message.payload["type"] as? String,
              let json = message.payload["info"] as? String, let sender = message.payload["sender"] as? String else { return }
        for page in lock.withLock({ pages }) where page.type == type {
            page.deliver(Data(json.utf8), topic, sender)
        }
    }

    /// Closes the pages the session of `conn` opened, including their streams.
    func invalidate(_ conn: Connection) async {
        for page in lock.withLock({ pages }) { await page.invalidate(conn) }
    }

    package func shutdown() async {
        if let subscription = lock.withLock({ subscription }) { pubSub.unsubscribe(subscription) }
        for page in lock.withLock({ pages }) { await page.shutdown() }
    }

    package func run() async throws {
        do { try await gracefulShutdown() }
        catch { await shutdown(); throw error }
        await shutdown()
    }
}

/// The registry of the app's pipeline, which ``Nexus/Connection/invalidateLivePages()`` reaches.
enum LiveRegistryKey: AssignKey {
    typealias Value = LiveRegistry
}
