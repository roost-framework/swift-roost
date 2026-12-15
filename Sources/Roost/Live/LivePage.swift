import ESWLive
import Nexus

/// An ESW interactive page whose handlers receive the current Roost request.
/// Use its repository and authenticated scope just as in a controller. State
/// should contain page data, never a retained Connection or transaction.
public protocol LivePage<State>: Interactive {
    /// Messages the server sends to open pages with ``RoostPubSub/broadcast(_:to:)``
    /// or ``LiveRoute/broadcast(_:to:)``, like the messages a Phoenix LiveView
    /// receives in `handle_info`.
    associatedtype Info: Sendable = Never

    func mount(_ conn: Connection, context: LiveContext) async throws -> State

    /// Updates the state for an event the browser sends. Default: refuses every
    /// event with `LiveError.invalidEvent`, for a page the browser only displays.
    ///
    /// Implement this overload for browser events. The route dispatches server
    /// broadcasts separately, even if a page also implements ESW's shorter overload.
    func handleEvent(_ event: LiveEvent, state: State, conn: Connection) async throws -> State

    /// Updates the state for the page's URL, like Phoenix's `handle_params`: after
    /// the page mounts, when a link with `esw-patch` or back and forward change
    /// the URL, and after a handler calls `LiveNavigation.patch(to:replace:)`.
    /// Default: the state, unchanged.
    ///
    /// The address bar already shows the URL, so fall back to a default for a
    /// value you can't use rather than throwing.
    func handleParams(_ location: LiveLocation, state: State, conn: Connection) async throws -> State

    // `title(_ state:)` comes from ESW's `Interactive`: the page's title for a
    // state, sent with the first response and every update. Default: `nil`,
    // which keeps the `title:` of `live(_:_:title:)`.

    /// Choose subscriptions after the connected mount, using its state and request.
    /// Reconnecting to an existing session keeps the same subscriptions.
    func topics(_ conn: Connection, context: LiveContext, state: State) async throws -> [String]

    /// For pages whose topics only depend on the request. Default: none.
    func topics(_ conn: Connection, context: LiveContext) throws -> [String]

    /// Updates the state for a message broadcast to one of the page's topics.
    /// `conn` is the request of the page's open stream, with its repository
    /// and authenticated scope. Default: the state, unchanged.
    func handleInfo(_ info: Info, state: State, conn: Connection) async throws -> State
}

extension LivePage {
    public func topics(_ conn: Connection, context: LiveContext, state: State) async throws -> [String] {
        try topics(conn, context: context)
    }

    public func topics(_ conn: Connection, context: LiveContext) throws -> [String] { [] }

    public func handleInfo(_ info: Info, state: State, conn: Connection) async throws -> State { state }

    public func handleEvent(_ event: LiveEvent, state: State, conn: Connection) async throws -> State {
        throw LiveError.invalidEvent
    }

    public func handleParams(_ location: LiveLocation, state: State, conn: Connection) async throws -> State { state }

    public func handleParams(_ location: LiveLocation, state: State) async throws -> State {
        guard let conn = LiveRequest.connection else { throw LiveError.unauthorized }
        return try await handleParams(location, state: state, conn: conn)
    }

    public func mount(_ context: LiveContext) async throws -> State {
        guard let conn = LiveRequest.connection else { throw LiveError.unauthorized }
        return try await mount(conn, context: context)
    }

    public func handleEvent(_ event: LiveEvent, state: State) async throws -> State {
        guard let conn = LiveRequest.connection else { throw LiveError.unauthorized }
        return try await handleEvent(event, state: state, conn: conn)
    }

    fileprivate func receiveBroadcast(state: State) async throws -> State {
        guard let conn = LiveRequest.connection else { throw LiveError.unauthorized }
        // Only broadcast sets the message, so a browser can't send one.
        guard let info = LiveRequest.info as? Info else { throw LiveError.invalidEvent }
        return try await handleInfo(info, state: state, conn: conn)
    }
}

/// Keep transport messages out of the application's browser event handler.
struct RoutedLiveView<Base: Interactive>: Interactive {
    // LiveRoute.deliver creates a fresh event per broadcast and never retries
    // it. Keep the 128 reply slots for browser requests, including lost POSTs.
    static var cachesServerEventReplies: Bool { false }

    struct State: Sendable {
        var value: Base.State
        // Kept during reconnects, released with the session, even on a failed mount.
        let registration: LiveListeners.Registration?
        let forms = FormRenderContext.current?.inputs
    }

    let base: Base

    // Background loads update only the application state. Keep the listener
    // registration and the latest verified form inputs across these renders.
    static var assignmentState: WritableKeyPath<State, Base.State> & Sendable { \.value }

    func withAsyncRenderContext(
        _ state: State, render: () throws -> ESWLiveRender
    ) throws -> ESWLiveRender {
        guard let inputs = state.forms else { return try render() }
        let forms = FormRenderContext(inputs: inputs)
        let output = try FormRenderContext.$current.withValue(forms, operation: render)
        if let error = forms.error { throw error }
        return output
    }

    func mount(_ context: LiveContext) async throws -> State {
        let value = try await base.mount(context)
        var registration: LiveListeners.Registration?
        if let page = base as? any LivePage<Base.State>, let conn = LiveRequest.connection {
            if !context.isConnected {
                // Older pages can throw here to deny the initial HTML request.
                _ = try page.topics(conn, context: context)
            } else if let register = LiveRequest.current?.registerTopics {
                registration = register(try await page.topics(conn, context: context, state: value))
            }
        }
        return State(value: value, registration: registration)
    }

    func handleEvent(_ event: LiveEvent, state: State) async throws -> State {
        let next: Base.State
        if event.name == LiveRequest.infoEvent, let page = base as? any LivePage<Base.State> {
            next = try await page.receiveBroadcast(state: state.value)
        } else {
            next = try await base.handleEvent(event, state: state.value)
        }
        return State(value: next, registration: state.registration)
    }

    func handleParams(_ location: LiveLocation, state: State) async throws -> State {
        let next = try await base.handleParams(location, state: state.value)
        return State(value: next, registration: state.registration)
    }

    func render(_ state: State) -> ESWLiveRender { base.render(state.value) }
    func title(_ state: State) -> String? { base.title(state.value) }
}

// ESW checks the hosted type for cached rendering, including duplicate fragment IDs.
extension RoutedLiveView: CachedInteractive where Base: CachedInteractive {
    func render(_ state: State, cache: inout LiveRenderCache) -> ESWLiveRender {
        base.render(state.value, cache: &cache)
    }
}

struct LiveRequest: Sendable {
    let conn: Connection
    let registerTopics: (@Sendable ([String]) -> LiveListeners.Registration?)?

    @TaskLocal static var current: LiveRequest?
    static var connection: Connection? { current?.conn }
    @TaskLocal static var info: (any Sendable)?
    /// The instance whose handler is running. Its own broadcasts skip it.
    @TaskLocal static var instance: String?

    /// The event name that carries a broadcast message to ``LivePage/handleInfo(_:state:conn:)``.
    static let infoEvent = "_roost_info"

    /// ESW's queued operations inherit these task locals from the submitting
    /// request, including when they wait for a previous event to finish.
    static func withConnection<T>(
        _ conn: Connection, registerTopics: (@Sendable ([String]) -> LiveListeners.Registration?)? = nil,
        operation: () async throws -> T
    ) async throws -> T {
        let forms = FormRenderContext(connection: conn)
        let request = LiveRequest(conn: conn, registerTopics: registerTopics)
        return try await $current.withValue(request) {
            try await FormRenderContext.$current.withValue(forms) {
                let result = try await operation()
                if let error = forms.error { throw error }
                return result
            }
        }
    }
}
