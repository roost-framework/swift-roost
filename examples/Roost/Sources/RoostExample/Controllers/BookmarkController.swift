import Roost

/// The reading queue's pages. Every action belongs to the signed-in reader.
///
/// `@Resource` gives the REST actions their conventional behavior, through
/// `BookmarksContext` and the bookmark views. The reading queue and the
/// "mark as read" button are the only actions written here.
@Resource
struct BookmarkController {
    static let plugs: [ActionPlug<Action>] = [.plug(requireAuth())]
    static let flash = ResourceFlash(created: "Link saved", updated: "Changes saved", deleted: "Link removed")

    /// The reading queue is a live page, which loads its bookmarks itself.
    func index() async throws -> Connection {
        try await RoostExample.readingQueue.render(conn, title: "Your reading queue",
            context: LiveContext(parameters: ["filter": conn.queryParams["filter"] ?? ""]))
    }

    /// The "mark as read" button: only the reading state and the list to return to.
    struct ReadParams: Codable, Sendable {
        let read: Bool
        let filter: String?
    }

    func read() async throws -> Connection {
        let params = try conn.permit(ReadParams.self)
        try await context.setRead(id: id, read: params.read)
        let filter = ReadingFilter(rawValue: params.filter ?? "") ?? .unread
        return conn.putFlash(.info, params.read ? "Moved to finished" : "Moved to your reading queue")
            .redirect(to: "/bookmarks?filter=\(filter.rawValue)")
    }
}
