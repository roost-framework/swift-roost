import Roost

/// What `BookmarksContext` broadcasts after a write, to the reader's open reading queues.
enum BookmarkEvent: Codable, Sendable { case changed }

/// One reader's bookmarks. Every query and write goes through `bookmarks`,
/// which only reaches rows the reader owns, including in tests that pass a
/// transaction repository.
struct BookmarksContext: ResourceContext {
    static let permitted = Permitted<Bookmark>(\.title, \.url, \.note, \.read)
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
        let bookmark = try await bookmarks.save(Self.changeset(changes))
        await changed()
        return bookmark
    }

    func update(_ id: UUID, with changes: Changes<Bookmark>) async throws -> Bookmark {
        let record = try await bookmarks.get(id)
        let bookmark = try await bookmarks.save(Self.changeset(changes, for: record))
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

    static func changeset(_ changes: Changes<Bookmark>, for record: Bookmark? = nil) throws -> ModelChangeset<Bookmark> {
        let write = try changes.trimmingWhitespace().changeset(for: record)
            .validateRequired(\.title)
            .validateLength(\.title, max: 160)
            .validateLength(\.note, max: 2000)
        guard let url = write.getField(\.url), isWebLink(url) else {
            return write.addError(\.url, message: "Enter a complete http:// or https:// link")
        }
        return write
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
