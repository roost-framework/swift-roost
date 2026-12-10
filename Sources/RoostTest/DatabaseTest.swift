import Roost
import Spectro

private struct TestRollback: Error {}

/// Run a test with a transaction-owned repository and always roll it back.
/// Pass the repository to `TestApp(..., repository: repo)` and to contexts.
/// A transaction that the code under test starts, such as registration's, is a
/// savepoint of this one, so its writes roll back too.
public func withTestRollback(
    repository: any Repo,
    _ body: @escaping @Sendable (any Repo) async throws -> Void
) async throws {
    do {
        try await repository.transaction { transaction in
            try await body(transaction)
            throw TestRollback()
        }
    } catch {
        guard isTestRollback(error) else { throw error }
    }
}

/// The app passed to ``withTestDatabase(_:_:)`` has no database.
public struct MissingTestDatabase: Error, CustomStringConvertible {
    /// The app's type name.
    public let app: String

    public var description: String { "\(app) has no database: its `database` is nil" }
}

/// Run a test against the app's test database: open a client from the app's
/// `database`, run `body` in a transaction that is always rolled back, and
/// close the client.
///
/// The transaction is Spectro's sandbox, like Ecto's: each statement runs in a
/// savepoint of its own, so one that fails, such as an insert a constraint
/// refuses, leaves the rest of the test usable. A transaction the code under
/// test starts is a savepoint too.
///
/// The app's configuration is read as in the test environment, whatever
/// `ROOST_ENV` says, as ``TestApp`` reads it. An app that names its database
/// with `Database.postgres(database: "todo")` gets `todo_test`, so a test
/// can't write to the development database.
///
/// ```swift
/// try await withTestDatabase(TodoApp.self) { repo in
///     let app = try await TestApp(TodoApp.self, repository: repo)
///     let todo = try await TodosContext(repo: repo).create(changes)
///     // Requests and contexts share the transaction.
/// }
/// ```
///
/// - Throws: ``MissingTestDatabase`` when the app's `database` is `nil`.
public func withTestDatabase<App: RoostApp>(
    _ type: App.Type,
    _ body: @escaping @Sendable (any Repo) async throws -> Void
) async throws {
    guard let database = testDatabase(of: type) else { throw MissingTestDatabase(app: String(describing: App.self)) }
    let client = try SpectroClient(configuration: database.spectroConfiguration())
    do {
        try await client.sandbox { repo in try await body(repo) }
    } catch {
        await client.shutdown()
        throw error
    }
    await client.shutdown()
}

/// The app's database configuration, read as in the test environment.
func testDatabase<App: RoostApp>(of type: App.Type) -> Database? {
    Roost.$environmentOverride.withValue(.test) {
        let app = App()
        app.configure(for: .test)
        return app.database
    }
}

private func isTestRollback(_ error: any Error) -> Bool {
    if error is TestRollback { return true }
    if case SpectroError.transactionFailed(let underlying) = error {
        return isTestRollback(underlying)
    }
    return false
}
