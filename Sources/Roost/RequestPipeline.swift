import Nexus
import NexusRouter
import Spectro
import ServiceLifecycle
import Synchronization

/// Runs last in the group so it stops admitting work before app services shut down.
/// Requests that already passed this check can finish on the server's normal drain.
package final class RequestAdmission: Service {
    private let accepting = Mutex(true)
    var isOpen: Bool { accepting.withLock { $0 } }

    package func run() async throws {
        defer { accepting.withLock { $0 = false } }
        try await gracefulShutdown()
    }
}

/// The app's request handler, and what it was built from.
package struct RoostPipeline: Sendable {
    /// The app's full pipeline, as the server runs it.
    package let plug: Plug
    /// The app's routes, evaluated once.
    package let routes: [Route]
    /// The app's PubSub, or the in-memory one the pipeline uses when the app has none.
    package let pubSub: any RoostPubSub
    /// The live pages the routes serve. Run it, or shut it down, with the pipeline.
    package let live: LiveRegistry
    package let admission: RequestAdmission
}

/// Compose the application identically for HTTP serving and in-process requests.
package func roost_applicationPipeline<App: RoostApp>(
    _ app: App,
    spectro: SpectroClient?,
    repository: (any Repo)? = nil,
    store: any KeyValueStore,
    mailer: any MailDelivery,
    channels: ChannelRegistry,
    jobs: (any RoostJobQueue)?,
    pubSub: (any RoostPubSub)?
) -> RoostPipeline {
    // `conn.pubSub` works in every app, and live broadcasts need one.
    let pubSub = pubSub ?? InMemoryPubSub()
    let live = LiveRegistry(pubSub: pubSub)
    let routes = LiveRegistry.$current.withValue(live) { app.roost_routes }
    let router = Router { roost_recordingMatches(roost_mostSpecificFirst(routes)) }
    let plugs = roost_routerInputs(
        app, spectro: spectro, repository: repository, store: store, mailer: mailer, channels: channels, jobs: jobs,
        pubSub: pubSub, live: live
    ) + [{ conn in
        let routed = try await router(conn)
        // An API's 404 is JSON too, rendered as the errors its routes throw.
        if routed.response.status == .notFound, routed.roost_forcesJSONErrors,
           routed.matchedRoute.pattern == nil {
            throw NexusHTTPError(.notFound)
        }
        return routed
    }]
    let handle = roost_liveReload(roost_requestPipeline(plugs, customErrorPage: app.customErrorPage))
    // `KeyValueSessionStore()` has no connection, wherever it's installed, so it reads the store from the task.
    let admission = RequestAdmission()
    let plug: Plug = { conn in
        guard admission.isOpen else {
            return conn.respond(status: .serviceUnavailable).putRespHeader(.cacheControl, "no-store")
        }
        return try await RequestKeyValueStore.$current.withValue(store) { try await handle(conn) }
    }
    return RoostPipeline(plug: plug, routes: routes, pubSub: pubSub, live: live, admission: admission)
}

/// `routes` in the order the router should try them: where two patterns first
/// differ, a fixed segment comes before a parameter, and a parameter before a
/// wildcard; otherwise, as declared.
///
/// NexusRouter takes the first route that matches, so `/monitors/new` wins over
/// `/monitors/:id` whichever the app declares first, as in Hummingbird's and
/// Vapor's routers. In declaration order, a live page at `/monitors/:id` above
/// `resources("/monitors", …)` received `/monitors/new` and read "new" as an id.
func roost_mostSpecificFirst(_ routes: [Route]) -> [Route] {
    func ranks(_ path: String) -> [Int] {
        path.split(separator: "/").map { $0.hasPrefix(":") ? 1 : $0.hasPrefix("*") ? 2 : 0 }
    }
    return routes.enumerated()
        .map { (ranks: ranks($0.element.path), index: $0.offset, route: $0.element) }
        .sorted { $0.ranks == $1.ranks ? $0.index < $1.index : $0.ranks.lexicographicallyPrecedes($1.ranks) }
        .map(\.route)
}

/// The app's channel socket, or `nil` for an app without channels. An upgrade
/// request runs the app's plugs, as other requests do before the router, then
/// `authenticateSocket(_:)`.
package func roost_channelSockets<App: RoostApp>(
    _ app: App,
    spectro: SpectroClient?,
    store: any KeyValueStore,
    channels: ChannelRegistry,
    jobs: (any RoostJobQueue)?,
    pubSub: (any RoostPubSub)?,
    admission: RequestAdmission? = nil
) -> ChannelSocketServer? {
    guard !channels.router.routes.isEmpty else { return nil }
    // No mailer: `conn.mailer` falls back to `Mailer.delivery`, which `main()` sets to the app's.
    let handle = pipeline(roost_routerInputs(
        app, spectro: spectro, repository: nil, store: store, mailer: nil, channels: channels, jobs: jobs,
        pubSub: pubSub, live: nil))
    // `RoostApp` isn't `Sendable`, but its requirements read configuration, as `main()` does from every task.
    nonisolated(unsafe) let app: any RoostApp = app
    return ChannelSocketServer(path: channels.router.path + "/websocket", registry: channels) { conn in
        guard admission?.isOpen != false else { throw ChannelError.unauthorized("Server shutting down") }
        let conn = try await RequestKeyValueStore.$current.withValue(store) { try await handle(conn) }
        guard !conn.isHalted else { throw ChannelError.unauthorized("A plug halted the socket's request") }
        return try await app.authenticateSocket(conn)
    }
}

/// The plugs that run before the router: services, the session, then the app's plugs.
private func roost_routerInputs<App: RoostApp>(
    _ app: App,
    spectro: SpectroClient?,
    repository: (any Repo)?,
    store: any KeyValueStore,
    mailer: (any MailDelivery)?,
    channels: ChannelRegistry,
    jobs: (any RoostJobQueue)?,
    pubSub: (any RoostPubSub)?,
    live: LiveRegistry?
) -> [Plug] {
    let layout = app.layout
    let signedInPath = app.signedInPath
    let servesTLS = app.server.tls != nil
    var plugs: [Plug] = [{ conn in
        var result = conn.roost_recordingMatchedRoute()
            .assign(ChannelRegistryKey.self, value: channels)
            .assign(KeyValueStoreKey.self, value: store)
            .assign(SignedInPathKey.self, value: signedInPath)
        if servesTLS { result = result.assign(ServesTLSKey.self, value: true) }
        if let layout { result = result.assign(HTMLLayoutKey.self, value: layout) }
        if let spectro { result = result.assign(SpectroKey.self, value: spectro) }
        if let repository { result = result.assign(RepositoryKey.self, value: repository) }
        if let mailer { result = result.assign(MailerKey.self, value: mailer) }
        if let jobs { result = result.assign(JobQueueKey.self, value: jobs) }
        if let pubSub { result = result.assign(PubSubKey.self, value: pubSub) }
        if let live { result = result.assign(LiveRegistryKey.self, value: live) }
        return result
    }]
    if let sessions = app.sessionStore { plugs.append(session(store: sessions)) }
    return plugs + app.plugs
}

/// The response lifecycle shared by the server and the in-process test harness.
/// Rescue each plug at its input so errors retain state from completed plugs.
/// Session persistence finishes before the adapter runs response hooks.
package func roost_requestPipeline(
    _ plugs: [Plug],
    customErrorPage: ErrorPageRenderer? = nil
) -> Plug {
    let handle = pipeline(plugs.map {
        roost_rescueErrors($0, customErrorPage: customErrorPage)
    })

    return { conn in
        let result = try await handle(conn)
        do {
            try await result.flushSession()
            return result
        } catch {
            return roost_errorResponse(
                error,
                conn: result.suppressSessionCookie(),
                customErrorPage: customErrorPage
            )
        }
    }
}
