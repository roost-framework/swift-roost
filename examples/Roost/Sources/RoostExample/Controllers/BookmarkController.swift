import Roost

/// The reading queue's pages. Every action belongs to the signed-in reader.
///
/// `@Resource` gives the REST actions their conventional behavior, through
/// `BookmarksContext` and the bookmark views. The reading queue is the live
/// page `BookmarksLive`, so the controller has no `index`, and the "mark as
/// read" button is the only action written here.
@Resource(except: [.index])
struct BookmarkController {
    static let plugs: [ActionPlug<Action>] = [.plug(requireAuth())]
    static let flash = ResourceFlash(created: "Link saved", updated: "Changes saved", deleted: "Link removed")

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
