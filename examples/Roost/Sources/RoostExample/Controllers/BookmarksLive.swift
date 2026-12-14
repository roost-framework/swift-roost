import Roost

struct BookmarksLive: LivePage {
    /// A change made in another tab, or through the HTML or JSON controllers.
    typealias Info = BookmarkEvent

    struct State: Sendable {
        let readerID: UUID
        let filter: ReadingFilter
        var bookmarks: [Bookmark]
    }

    func mount(_ conn: Connection, context: LiveContext) async throws -> State {
        let reader = try conn.requireScope(ReaderScope.self)
        return try await State(
            readerID: reader.userID,
            filter: context.parameter("filter", as: ReadingFilter.self) ?? .unread,
            bookmarks: conn.bookmarks().list()
        )
    }

    func handleEvent(_ event: LiveEvent, state: State, conn: Connection) async throws -> State {
        guard try conn.requireScope(ReaderScope.self).userID == state.readerID else { throw LiveError.unauthorized }
        guard event.name == "read", let id = event.value("id", as: UUID.self),
              let read = event.value("read", as: Bool.self) else { throw LiveError.invalidEvent }
        let context = try conn.bookmarks()
        // The same owner-scoped action as the ordinary POST endpoint. Set a value;
        // don't invert it, so repeated intent cannot accidentally undo a change.
        try await context.setRead(id: id, read: read)
        var next = state
        next.bookmarks = try await context.list()
        return next
    }

    func topics(_ conn: Connection, context: LiveContext) throws -> [String] {
        [try conn.bookmarks().topic]
    }

    func handleInfo(_ info: BookmarkEvent, state: State, conn: Connection) async throws -> State {
        guard try conn.requireScope(ReaderScope.self).userID == state.readerID else { throw LiveError.unauthorized }
        var next = state
        next.bookmarks = try await conn.bookmarks().list()
        return next
    }

    func render(_ state: State) -> ESWLiveRender {
        BookmarksLiveView(bookmarks: state.bookmarks, filter: state.filter).render()
    }
}
