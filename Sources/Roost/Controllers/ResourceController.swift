import ESW
import Foundation
import HTTPTypes
import Nexus
import Spectro

// MARK: - Macros

/// Makes a struct's methods its actions, like a Rails controller.
///
/// Each instance method that takes no parameters and returns a `Connection`
/// is an action, named after the method, and reads the request from `conn`.
/// Private and static methods aren't actions.
///
/// ```swift
/// @Controller
/// struct PageController {
///     func home() throws -> Connection {
///         try conn.render(HomeView())
///     }
/// }
///
/// GET("/", PageController.self, .home)
/// ```
///
/// The macro writes what a hand-written ``Controller`` declares: an `Action`
/// enum with a case for each action, for routes and for `plugs`' `only:` and
/// `except:`, and the dispatch to the methods. Roost makes the struct for each
/// request, so it holds no other stored properties and no initializer. The
/// macro reads the struct's body: declare actions there, outside `#if`.
@attached(member, names: named(Action), named(action), named(_perform), named(conn), named(init))
@attached(extension, conformances: Controller)
public macro Controller() = #externalMacro(module: "RoostMacros", type: "ControllerMacro")

/// Gives a controller the seven REST actions by convention, like a Rails
/// scaffold that writes no code.
///
/// The controller is named after its resource: `BookmarkController` serves
/// bookmarks through `BookmarksContext`, a ``ResourceContext``, and renders
/// the views roost-cli generates.
///
/// ```swift
/// @Resource
/// struct BookmarkController {}
///
/// resources("/bookmarks", BookmarkController.self)
/// ```
///
/// | Action   | Does                                                                                   |
/// |----------|----------------------------------------------------------------------------------------|
/// | `index`  | Renders `BookmarksIndexView(bookmarks:)` with the context's `list()`                   |
/// | `new`    | Renders `BookmarkNewView(values:errors:)`                                              |
/// | `create` | Creates from the permitted fields, then redirects to the new record                    |
/// | `show`   | Renders `BookmarkShowView(bookmark:)` with the record of `:id`                         |
/// | `edit`   | Renders `BookmarkEditView(bookmark:values:errors:)` with `values: nil`                 |
/// | `update` | Updates the record from the permitted fields, then redirects to it                     |
/// | `delete` | Deletes the record, then redirects to the list                                         |
///
/// When `create` or `update` throws ``ValidationErrors``, the response is a 422.
/// Clients sending or requesting JSON receive the errors as JSON. Browsers
/// see the submitted values and errors in the new or edit view.
/// Redirects are built from the request's path, so the
/// controller works under any scope. The flash after each write comes from
/// ``ResourceController/flash``, and a page's title from a view that conforms
/// to ``TitledView``.
///
/// The macro also writes `path(_:)`, which builds the path of each page the
/// controller serves, with an argument of the context's `ID` for a record's:
///
/// ```swift
/// BookmarkController.path(.index)              // "/bookmarks", where index and create are routed
/// BookmarkController.path(.new)                // "/bookmarks/new"
/// BookmarkController.path(.show(bookmark.id))  // "/bookmarks/<id>", where show, update and delete are
/// BookmarkController.path(.edit(bookmark.id))  // "/bookmarks/<id>/edit"
/// ```
///
/// `Path` has a case only for the pages the controller's actions serve, so a
/// link to an action it leaves out fails to compile. Paths are built under
/// `resourcePath`, `/bookmarks` by convention, as roost-cli routes the
/// resource. A controller routed elsewhere, such as under a scope, declares
/// it: `static let resourcePath = "/admin/bookmarks"`. Nothing checks it
/// against the routes when the app compiles: a test that calls
/// `unroutedLinks(in:)` on the pages it fetches reports a link no route serves.
///
/// Declare a method to replace a convention, and any other method to add an
/// action, as with ``Controller()``. A method can read `id`, the `:id` path
/// parameter, and `context`, the request's ``ResourceContext``:
///
/// ```swift
/// @Resource
/// struct BookmarkController {
///     typealias Context = ReadingQueue  // instead of BookmarksContext
///     static let flash = ResourceFlash(created: "Link saved", updated: "Changes saved", deleted: "Link removed")
///
///     func read() async throws -> Connection {
///         try await context.markRead(id)
///         return conn.redirect(to: "/bookmarks")
///     }
/// }
/// ```
///
/// A convention compiles only when its view exists, so a controller without
/// some of these views leaves those actions out with ``Resource(except:)``,
/// declares them itself, or uses ``Controller()``.
/// Each convention is a method of the controller, so a method of the same name
/// that can't replace it, such as a private `show()` in the struct or a
/// `show()` in an extension, fails to compile instead of being skipped.
@attached(member, names: named(Action), named(action), named(_perform), named(conn), named(init), named(Context), named(flash),
                  named(index), named(new), named(create), named(show), named(edit), named(update), named(delete),
                  named(resourcePath), named(Path), named(path))
@attached(extension, conformances: ResourceController)
public macro Resource() = #externalMacro(module: "RoostMacros", type: "ResourceMacro")

/// ``Resource()`` without the conventions for some actions.
///
/// A convention compiles only when its view exists. A resource whose list is a
/// live page has no index view, so it leaves that action out:
///
/// ```swift
/// @Resource(except: [.index])
/// struct BookmarkController {}
///
/// live("/bookmarks", BookmarksLive())
/// resources("/bookmarks", BookmarkController.self)   // six routes, without the list
/// ```
///
/// The controller's `Action` has no case for an action it leaves out, so
/// ``resources(_:_:only:except:)`` doesn't route it. An action the struct
/// declares itself is kept, as with ``Resource()``. Write the actions as an
/// array literal: the macro reads them from the source.
@attached(member, names: named(Action), named(action), named(_perform), named(conn), named(init), named(Context), named(flash),
                  named(index), named(new), named(create), named(show), named(edit), named(update), named(delete),
                  named(resourcePath), named(Path), named(path))
@attached(extension, conformances: ResourceController)
public macro Resource(except: [RESTAction]) = #externalMacro(module: "RoostMacros", type: "ResourceMacro")

/// A REST action, for ``Resource(except:)``.
public enum RESTAction: String, Sendable, CaseIterable {
    case index, new, create, show, edit, update, delete
}

// MARK: - Resources

/// Where a ``Resource()`` controller reads and writes its records, like a
/// Phoenix context.
///
/// ```swift
/// struct BookmarksContext: ResourceContext {
///     static let permitted = Permitted<Bookmark>(\.title, \.url)
///     let bookmarks: ScopedRepo<Bookmark, UUID>
///
///     init(_ conn: Connection) throws {
///         bookmarks = try conn.repo().scoped(\Bookmark.userId, to: conn.requireScope(ReaderScope.self).userID)
///     }
///
///     func list() async throws -> [Bookmark] { try await bookmarks.query().all() }
///     func get(_ id: UUID) async throws -> Bookmark { try await bookmarks.get(id) }
///     static func changeset(_ changes: Changes<Bookmark>, for record: Bookmark? = nil) throws -> ModelChangeset<Bookmark> {
///         try changes.changeset(for: record).validateRequired(\.title)
///     }
///     func create(_ changes: Changes<Bookmark>) async throws -> Bookmark {
///         try await bookmarks.save(Self.changeset(changes))
///     }
///     func update(_ id: UUID, with changes: Changes<Bookmark>) async throws -> Bookmark {
///         let record = try await get(id)
///         return try await bookmarks.save(Self.changeset(changes, for: record))
///     }
///     func delete(_ id: UUID) async throws { try await bookmarks.delete(id) }
/// }
/// ```
///
/// `get`, `update`, and `delete` throw an error that Roost renders as a 404
/// for a record the request can't reach: `SpectroError.notFound`, which a
/// ``ScopedRepo`` and `repo.getOrFail` throw, or `NexusHTTPError(.notFound)`. `create` and
/// `update` throw ``ValidationErrors`` for invalid changes.
///
/// Records are named by `UUID` primary keys unless the context declares
/// another ``ID``, such as `typealias ID = Int`.
public protocol ResourceOperations: Sendable {
    associatedtype Model: Schema
    /// The type of the primary key that `:id` names.
    associatedtype ID: ResourceID = UUID

    /// The fields a request may set, such as `Permitted<Bookmark>(\.title, \.url)`.
    static var permitted: Permitted<Model> { get }

    func list() async throws -> [Model]
    func get(_ id: ID) async throws -> Model
    func create(_ changes: Changes<Model>) async throws -> Model
    func update(_ id: ID, with changes: Changes<Model>) async throws -> Model
    func delete(_ id: ID) async throws
}

/// A resource that builds its own context from the request. For a domain
/// context independent of HTTP, implement ResourceOperations and provide
/// makeContext(_:) on its controller.
public protocol ResourceContext: ResourceOperations {
    /// The context for one request, such as the signed-in user's records. It
    /// can load what the request's records belong to, such as the list a
    /// nested resource's items are in.
    init(_ conn: Connection) async throws
}

/// A primary key a path parameter can name: `UUID`, `Int`, or `String`.
public protocol ResourceID: PrimaryKeyType {
    /// The key a path parameter names, or `nil` when it names none.
    init?(pathParameter: String)
}

extension UUID: ResourceID {
    public init?(pathParameter: String) { self.init(uuidString: pathParameter) }
}

extension Int: ResourceID {
    public init?(pathParameter: String) { self.init(pathParameter) }
}

extension String: ResourceID {
    public init?(pathParameter: String) { self = pathParameter }
}

extension ResourceController {
    /// The path of a page under `base`, for the `path(_:)` that ``Resource()`` writes.
    public static func _path(_ base: String, _ suffix: String? = nil) -> String {
        let trimmed = base.hasSuffix("/") ? String(base.dropLast()) : base
        guard let suffix else { return trimmed.isEmpty ? "/" : trimmed }
        return trimmed + "/" + suffix
    }

    /// The path of a record's page under `base`: the key, percent-encoded as
    /// one path segment, then `suffix`.
    public static func _path(_ base: String, id: Context.ID, _ suffix: String? = nil) -> String {
        let segment = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/;"))
        let key = String(describing: id).addingPercentEncoding(withAllowedCharacters: segment) ?? ""
        return _path(_path(base, key), suffix)
    }
}

/// A controller whose REST actions follow Roost's conventions. Declare one
/// with ``Resource()``.
public protocol ResourceController: Controller, SendableMetatype {
    associatedtype Context: ResourceOperations

    /// Translate the request into the repository and scope the domain needs.
    static func makeContext(_ conn: Connection) async throws -> Context
    typealias Model = Context.Model

    /// The request the action handles.
    var conn: Connection { get }

    /// The flash messages after `create`, `update`, and `delete`.
    /// ``Resource()`` declares "Bookmark created", "Bookmark updated", and
    /// "Bookmark deleted" unless the controller declares its own.
    static var flash: ResourceFlash { get }
}

/// The flash messages a ``ResourceController`` shows after each write.
public struct ResourceFlash: Sendable {
    public var created: String
    public var updated: String
    public var deleted: String

    public init(created: String, updated: String, deleted: String) {
        self.created = created
        self.updated = updated
        self.deleted = deleted
    }
}

/// A view that names its page, such as a record's title. ``Nexus/Connection/render(_:title:status:)``
/// uses it when no title is passed, and so do ``Resource()``'s actions.
public protocol TitledView {
    var title: String { get }
}

extension ResourceController {
    /// The record the `:id` path parameter names.
    ///
    /// - Throws: `NexusHTTPError(.badRequest)` when it names no record of `Context.ID`.
    public var id: Context.ID {
        get throws { try Self.recordID(conn) }
    }

    /// The request's context.
    nonisolated(nonsending) public var context: Context {
        get async throws { try await Self.makeContext(conn) }
    }
}

extension ResourceController where Context: ResourceContext {
    public static func makeContext(_ conn: Connection) async throws -> Context {
        try await Context(conn)
    }
}

// MARK: - Conventions

// The actions @Resource writes call these, with the views it names.
extension ResourceController {
    nonisolated(nonsending) public static func _index<View: ESWView>(
        _ conn: Connection, title: String, view: ([Model]) -> View
    ) async throws -> Connection where View.Output == String {
        let records = try await Self.makeContext(conn).list()
        return try render(conn, view(records), title: title)
    }

    public static func _new<View: ESWView>(
        _ conn: Connection, title: String, view: ([String: String], ValidationErrors) -> View
    ) throws -> Connection where View.Output == String {
        try render(conn, view([:], ValidationErrors()), title: title)
    }

    nonisolated(nonsending) public static func _create<View: ESWView>(
        _ conn: Connection, title: String, id: KeyPath<Model, Context.ID>,
        view: ([String: String], ValidationErrors) -> View
    ) async throws -> Connection where View.Output == String {
        do {
            let record = try await Self.makeContext(conn).create(conn.permit(Context.permitted))
            return conn.putFlash(.info, flash.created).redirect(to: path(segments(conn) + segment(record[keyPath: id])))
        } catch {
            guard let errors = ValidationErrors(writeError: error) else { throw error }
            if conn.roost_wantsJSONErrors { throw errors }
            return try render(conn, view(conn.bodyParams, errors), title: title, status: .unprocessableContent)
        }
    }

    nonisolated(nonsending) public static func _show<View: ESWView>(
        _ conn: Connection, title: String, view: (Model) -> View
    ) async throws -> Connection where View.Output == String {
        let record = try await Self.makeContext(conn).get(recordID(conn))
        return try render(conn, view(record), title: title)
    }

    nonisolated(nonsending) public static func _edit<View: ESWView>(
        _ conn: Connection, title: String, view: (Model, [String: String]?, ValidationErrors) throws -> View
    ) async throws -> Connection where View.Output == String {
        let record = try await Self.makeContext(conn).get(recordID(conn))
        return try render(conn, view(record, nil, ValidationErrors()), title: title)
    }

    nonisolated(nonsending) public static func _update<View: ESWView>(
        _ conn: Connection, title: String, view: (Model, [String: String]?, ValidationErrors) throws -> View
    ) async throws -> Connection where View.Output == String {
        let context = try await Self.makeContext(conn)
        let id = try recordID(conn)
        do {
            _ = try await context.update(id, with: conn.permit(Context.permitted))
            return conn.putFlash(.info, flash.updated).redirect(to: path(recordSegments(conn)))
        } catch {
            guard let errors = ValidationErrors(writeError: error) else { throw error }
            // Loading the record keeps another owner's record a 404 when the update is invalid.
            let record = try await context.get(id)
            if conn.roost_wantsJSONErrors { throw errors }
            return try render(conn, view(record, conn.bodyParams, errors), title: title, status: .unprocessableContent)
        }
    }

    nonisolated(nonsending) public static func _delete(_ conn: Connection) async throws -> Connection {
        let id = try recordID(conn)
        try await Self.makeContext(conn).delete(id)
        return conn.putFlash(.info, flash.deleted).redirect(to: path(recordSegments(conn).dropLast()))
    }

    private static func render<View: ESWView>(
        _ conn: Connection, _ view: View, title: String, status: HTTPResponse.Status = .ok
    ) throws -> Connection where View.Output == String {
        try conn.render(view, title: (view as? any TitledView)?.title ?? title, status: status)
    }

    /// The request path's segments, which redirects are built from. The router
    /// skips empty segments, so `//bookmarks` reaches this controller, and
    /// redirecting to it as is would leave the site for a host named bookmarks.
    private static func segments(_ conn: Connection) -> [Substring] {
        conn.requestPath.split(separator: "/")
    }

    /// The request path's segments up to the record's key, which sits where
    /// the route's pattern puts `:id`, so `/bookmarks/:id/remove` leads back
    /// to `/bookmarks/:id` whatever the key is.
    private static func recordSegments(_ conn: Connection) -> ArraySlice<Substring> {
        let segments = segments(conn)
        guard let index = conn.matchedRoute.pattern?.split(separator: "/").firstIndex(of: ":id"),
              index < segments.count else { return segments[...] }
        return segments[...index]
    }

    /// A record's key as a path segment. A `String` key can hold any
    /// character, so everything but unreserved characters is percent-encoded,
    /// and `.` and `..`, which a browser resolves as dot segments, name no
    /// segment, so the redirect goes to the list.
    private static func segment(_ id: Context.ID) -> [Substring] {
        let text = "\(id)"
        guard text != ".", text != ".." else { return [] }
        let unreserved = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        return [Substring(text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? text)]
    }

    static func recordID(_ conn: Connection) throws -> Context.ID {
        guard let id = conn.params["id"].flatMap(Context.ID.init(pathParameter:)) else {
            throw NexusHTTPError(.badRequest, message: "Invalid id")
        }
        return id
    }

    private static func path(_ segments: some Sequence<Substring>) -> String {
        "/" + segments.joined(separator: "/")
    }
}
