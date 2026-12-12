import Foundation
import PostgresNIO
import SpectroCommon
import Testing

@testable import Roost

/// An app with only SQL migration files, so `migrate` runs them without a registry.
private struct SQLMigrationApp: RoostApp {
    var database: Database? = Database(hostname: "127.0.0.1", port: 1, username: "postgres", password: "",
                                       database: "sql_migration_app")
    @RouteBuilder var routes: [Route] { GET("/") { $0 } }
}

/// The lines a command wrote.
private final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []
    var all: [String] { lock.withLock { values } }
    func append(_ line: String) { lock.withLock { values.append(line) } }
}

private let json = [MigrationStreamLine.formatVariable: "json"]

@Suite("SQL migration command output")
struct SQLMigrationCommandTests {
    @Test("JSON mode writes begin before connecting, and nothing else when the run fails")
    func jsonBeginsBeforeWork() async throws {
        let lines = Lines()
        await #expect(throws: (any Error).self) {
            try await SQLMigrationApp().runMigrationCommand(["up"], environment: json, output: lines.append)
        }
        #expect(lines.all == [#"{"type":"begin","protocol":1,"command":"up"}"#])
    }

    @Test(.timeLimit(.minutes(1)), .enabled(if: PostgresTestDatabase.database != nil))
    func redoReplaysOnlyTheLastAppliedMigration() async throws {
        try await withMigrations { app, directory in
            let database = try #require(app.database)
            let client = try SpectroClient(configuration: database.spectroConfiguration())
            do {
                let migrator = RoostMigrator(database: client, migrationsPath: directory)
                try await migrator.redo()
                #expect(try await migrator.pending().count == 2)
                try await migrator.migrate()
                try await migrator.rollback()
                let repo = client.repository()
                try await repo.executeRawSQL("INSERT INTO widgets DEFAULT VALUES")
                try await migrator.redo()
                let rows = try await repo.executeRawQuery(sql: "SELECT id FROM widgets")
                #expect(rows.isEmpty)
                #expect(try await migrator.pending().map(\.name) == ["add_widget_size"])
                try FileManager.default.removeItem(at: directory.appendingPathComponent("1700000000_create_widgets.sql"))
                await #expect(throws: MigrationError.self) { try await migrator.redo() }
            } catch {
                await client.shutdown()
                throw error
            }
            await client.shutdown()
        }
    }

    @Test(.timeLimit(.minutes(1)), .enabled(if: PostgresTestDatabase.database != nil))
    func textOutput() async throws {
        try await withMigrations { app, directory in
            let up = try await run(app, ["up"], directory)
            #expect(up.count == 3)
            #expect(up[0].wholeMatch(of: /Applied 1700000000_create_widgets \(\d+ ms\)/) != nil, "\(up)")
            #expect(up[1].wholeMatch(of: /Applied 1700000001_add_widget_size \(\d+ ms\)/) != nil, "\(up)")
            #expect(up[2].wholeMatch(of: /Applied 2 migrations in \d+ ms\./) != nil, "\(up)")
            #expect(try await run(app, ["up"], directory) == ["No pending migrations."])

            #expect(try await run(app, ["status"], directory) == [
                "ID                          STATUS",
                "1700000000_create_widgets   completed",
                "1700000001_add_widget_size  completed",
            ])
            let down = try await run(app, ["down"], directory)
            #expect(down.count == 2)
            #expect(down[0].wholeMatch(of: /Rolled back 1700000001_add_widget_size \(\d+ ms\)/) != nil, "\(down)")
            #expect(down[1].wholeMatch(of: /Rolled back 1 migration in \d+ ms\./) != nil, "\(down)")
            #expect(try await run(app, ["status"], directory).last == "1700000001_add_widget_size  pending")

            // An applied migration whose file is gone is listed, and stops a rollback rather than being skipped.
            try FileManager.default.removeItem(at: directory.appendingPathComponent("1700000000_create_widgets.sql"))
            #expect(try await run(app, ["status"], directory) == [
                "ID                          STATUS",
                "1700000001_add_widget_size  pending",
                "1700000000_create_widgets   completed  no migration file",
            ])
            await #expect(throws: (any Error).self) { try await run(app, ["down"], directory) }
        }
    }

    @Test(.timeLimit(.minutes(1)), .enabled(if: PostgresTestDatabase.database != nil))
    func jsonOutput() async throws {
        try await withMigrations { app, directory in
            let up = try await run(app, ["up"], directory, environment: json).map(MigrationStreamLine.init(jsonLine:))
            #expect(up.count == 6)
            #expect(up.first == .begin(protocol: 1, command: "up"))
            #expect(up[1] == .started(id: "1700000000_create_widgets", direction: .up))
            guard case .finished("1700000000_create_widgets", .up, _) = up[2],
                  case .started("1700000001_add_widget_size", .up) = up[3],
                  case .finished("1700000001_add_widget_size", .up, _) = up[4],
                  case .summary("up", 2, _) = up[5] else {
                Issue.record("Unexpected stream: \(up)")
                return
            }

            let status = try await run(app, ["status"], directory, environment: json).map(MigrationStreamLine.init(jsonLine:))
            #expect(status.count == 4)
            #expect(status.first == .begin(protocol: 1, command: "status"))
            if case .summary("status", 2, _)? = status.last {} else { Issue.record("Unexpected last line: \(String(describing: status.last))") }
            for (line, id) in zip(status.dropFirst(), ["1700000000_create_widgets", "1700000001_add_widget_size"]) {
                guard case .migration(id, .completed, true, .some) = line else {
                    Issue.record("Unexpected status line: \(line)")
                    continue
                }
            }

            let down = try await run(app, ["down", "--all"], directory, environment: json)
                .map(MigrationStreamLine.init(jsonLine:))
            #expect(down.count == 6)
            #expect(down.first == .begin(protocol: 1, command: "down"))
            #expect(down[1] == .started(id: "1700000001_add_widget_size", direction: .down))
            guard case .summary("down", 2, _) = down.last else {
                Issue.record("Unexpected stream: \(down)")
                return
            }
            let empty = try await run(app, ["down"], directory, environment: json).map(MigrationStreamLine.init(jsonLine:))
            guard case .summary("down", 0, _) = empty.last, empty.count == 2 else {
                Issue.record("Unexpected stream: \(empty)")
                return
            }
        }
    }

    private func run(_ app: SQLMigrationApp, _ arguments: [String], _ directory: URL,
                     environment: [String: String] = [:]) async throws -> [String] {
        let lines = Lines()
        let status = try await app.runMigrationCommand(arguments, environment: environment, migrationsPath: directory,
                                                       output: lines.append)
        #expect(status == 0)
        return lines.all
    }

    /// Two SQL files in a temporary directory, and an app on a new database.
    private func withMigrations(_ body: (SQLMigrationApp, URL) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("roost-sql-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try """
            -- migrate:up
            CREATE TABLE widgets (id serial PRIMARY KEY);
            -- migrate:down
            DROP TABLE widgets;
            """.write(to: directory.appendingPathComponent("1700000000_create_widgets.sql"), atomically: true, encoding: .utf8)
        try """
            -- migrate:up
            ALTER TABLE widgets ADD COLUMN size integer;
            -- migrate:down
            ALTER TABLE widgets DROP COLUMN size;
            """.write(to: directory.appendingPathComponent("1700000001_add_widget_size.sql"), atomically: true, encoding: .utf8)

        let base = try #require(PostgresTestDatabase.database)
        let name = "roost_sql_\(UUID().uuidString.prefix(8).lowercased())"
        let admin = PostgresClient(configuration: .init(
            host: base.hostname, port: base.port, username: base.username, password: base.password,
            database: base.database, tls: .disable))
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { await admin.run() }
            defer { group.cancelAll() }
            try await admin.query("CREATE DATABASE \(unescaped: name)")
            do {
                var app = SQLMigrationApp()
                app.database = Database(hostname: base.hostname, port: base.port, username: base.username,
                                        password: base.password, database: name)
                try await body(app, directory)
            } catch {
                _ = try? await admin.query("DROP DATABASE \(unescaped: name) WITH (FORCE)")
                throw error
            }
            try await admin.query("DROP DATABASE \(unescaped: name) WITH (FORCE)")
        }
    }
}
