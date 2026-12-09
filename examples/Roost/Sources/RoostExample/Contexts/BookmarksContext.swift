import Roost

/// What `BookmarksContext` broadcasts after a write, to the reader's open reading queues.
enum BookmarkEvent: Codable, Sendable { case changed }

/// One reader's bookmarks. Every query and write goes through `bookmarks`,
/// which only reaches rows the reader owns, including in tests that pass a
/// transaction repository.
struct BookmarksContext: ResourceContext {
    static let permitted = Bookmark.editable
    let bookmarks: ScopedRepo<Bookmark, UUID>
    /// The reader's open reading queues listen here, in every tab.
    let topic: String
    let pubSub: any RoostPubSub

    init(repo: any Repo, reader: ReaderScope, pubSub: any RoostPubSub) {
        bookmarks = repo.scoped(\Bookmark.userId, to: reader.userID)
        topic = "bookmarks:\(reader.userID)"
        self.pubSub = pubSub
    }

    /// The signed-in reader's bookmarks. A request without a reader is a 401.
    init(_ conn: Connection) throws {
        try self.init(repo: conn.repo(), reader: conn.requireScope(ReaderScope.self), pubSub: conn.pubSub)
    }

    func list() async throws -> [Bookmark] {
        try await bookmarks.query().orderBy(\.createdAt, .asc).all()
    }

    func get(_ id: UUID) async throws -> Bookmark {
        try await bookmarks.get(id)
    }

    func create(_ changes: Changes<Bookmark>) async throws -> Bookmark {
        let bookmark = try await bookmarks.insert(Bookmark.validate(changes))
        await changed()
        return bookmark
    }

    func update(_ id: UUID, with changes: Changes<Bookmark>) async throws -> Bookmark {
        let bookmark = try await bookmarks.update(id, Bookmark.validate(changes))
        await changed()
        return bookmark
    }

    func delete(_ id: UUID) async throws {
        try await bookmarks.delete(id)
        await changed()
    }

    /// A separate domain action keeps a reading-state change from replacing the saved link.
    func setRead(id: UUID, read: Bool) async throws {
        _ = try await bookmarks.update(id, Changes().setting(\.read, to: read))
        await changed()
    }

    /// Updates the reader's other open reading queues, as a Phoenix context
    /// broadcasts after a write, without knowing which pages listen.
    private func changed() async {
        await pubSub.broadcast(BookmarkEvent.changed, to: topic)
    }
}

extension Bookmark {
    /// The fields a reader edits, in the HTML form and the JSON API.
    static let editable = Permitted<Bookmark>(\.title, \.url, \.note, \.read)

    /// Trims the submitted text and checks it before it is saved.
    static func validate(_ changes: Changes<Bookmark>) async throws -> Changes<Bookmark> {
        try await changes.trimmingWhitespace().validated(using: [
            .required(\.title),
            .length(\.title, max: 160),
            .length(\.note, max: 2000),
            .custom(\.url) { isWebLink($0) ? nil : "Enter a complete http:// or https:// link" },
        ])
    }

    /// A complete http:// or https:// link, without credentials or spaces.
    private static func isWebLink(_ link: String) -> Bool {
        guard let url = URLComponents(string: link),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host, !host.isEmpty else { return false }
        return url.user == nil && url.password == nil && !link.contains(where: { $0.isWhitespace })
    }
}

extension Connection {
    /// The signed-in reader's bookmarks. A request without a reader is a 401.
    func bookmarks() throws -> BookmarksContext {
        try BookmarksContext(self)
    }
}
