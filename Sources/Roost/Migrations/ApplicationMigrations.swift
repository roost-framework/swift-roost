import Foundation
import Spectro
import SpectroCommon
import SpectroMigrations

extension RoostApp {
    /// Run migrations with exactly the same database configuration as the server.
    /// Available in a compiled release too: `MyApp migrate up|down|status`.
    ///
    /// `down` rolls back the newest migration, `down --step N` the newest N, and
    /// `down --all` every one. When the app declares ``RoostApp/migrations``,
    /// Spectro's migration command runs the registry and also accepts `plan` and
    /// its options.
    ///
    /// Without a registry, `up`, `down`, and `status` write Spectro's JSON Lines
    /// (protocol 1) instead of text when `SPECTRO_MIGRATION_FORMAT` is `json`.
    ///
    /// - Returns: The process exit status.
    package func runMigrationCommand(
        _ arguments: [String],
        environment: [String: String] = ProcessInfo.processInfo.environment,
        migrationsPath: URL = MigrationGenerator.defaultMigrationsDirectory,
        output: @escaping @Sendable (String) -> Void = writeLine
    ) async throws -> Int32 {
        if let migrations {
            let database = database, app = "\(Self.self)"
            let spectroArguments: [String]
            do {
                spectroArguments = try Self.registryArguments(arguments)
            } catch {
                FileHandle.standardError.write(Data("Error: \(error)\n".utf8))
                return 64  // EX_USAGE
            }
            // Spectro's help names its own `migrations` command and says that `down`
            // without `--step` rolls back everything.
            if Self.asksForHelp(arguments) {
                print("""
                    Run these as `\(app) migrate <subcommand>`. In \(app), `down` without --step rolls back \
                    only the newest migration; `down --all` rolls back every one.

                    """)
            }
            return await MigrationCommand.run(arguments: spectroArguments, migrations: migrations) {
                guard let config = database else { throw MigrationCommandError("No database configured in \(app).") }
                return config.spectroConfiguration()
            }
        }
        let usage = "Usage: \(Self.self) migrate up|status|down [--step N|--all]"
        if Self.asksForHelp(arguments) {
            print(usage)
            return 0
        }
        let steps: Int
        do {
            guard ["up", "down", "status"].contains(arguments[0]), arguments[0] == "down" || arguments.count == 1 else {
                throw MigrationCommandError(usage)
            }
            steps = try Self.rollbackSteps(Array(arguments.dropFirst()))
        } catch {
            FileHandle.standardError.write(Data("Error: \(error)\n".utf8))
            return 64  // EX_USAGE
        }
        let command = arguments[0]
        // Same rule as Spectro's command: only `json` selects the stream, which starts before any work.
        let json = environment[MigrationStreamLine.formatVariable] == "json"
        if json { output(MigrationStreamLine.begin(protocol: MigrationStreamLine.protocolVersion, command: command).jsonLine()) }
        guard let config = database else { throw MigrationCommandError("No database configured in \(Self.self).") }
        let connection = try DatabaseConnection(configuration: config.spectroConfiguration())
        do {
            if command == "status" {
                try await reportSQLMigrationStatus(connection: connection, migrationsPath: migrationsPath,
                                                   json: json, output: output)
            } else {
                try await runSQLMigrations(command, steps: steps, connection: connection, migrationsPath: migrationsPath,
                                           json: json, output: output)
            }
        } catch {
            await connection.shutdown()
            throw error
        }
        await connection.shutdown()
        return 0
    }

    /// `true` when Spectro will print help: no subcommand, `help`, or a help flag.
    package static func asksForHelp(_ arguments: [String]) -> Bool {
        arguments.isEmpty || arguments.first == "help"
            || arguments.contains { ["--help", "-h", "-help"].contains($0) }
    }

    /// How many SQL migrations `down` rolls back: the newest by default, `--step N`,
    /// or every one with `--all` (`Int.max`).
    package static func rollbackSteps(_ options: [String]) throws -> Int {
        if options.isEmpty { return 1 }
        if options == ["--all"] { return .max }
        let value = options.count == 2 && options[0] == "--step" ? options[1]
            : options.count == 1 && options[0].hasPrefix("--step=") ? String(options[0].dropFirst("--step=".count)) : nil
        guard let steps = value.flatMap(Int.init), steps >= 0 else {
            throw MigrationCommandError("down takes --step N, with N 0 or more, or --all.")
        }
        return steps
    }

    /// Spectro's `down` rolls back every migration unless `--step` is given.
    /// `roost migrate down` has always meant the newest one, so keep that, and
    /// turn `down --all` into Spectro's bare `down`.
    package static func registryArguments(_ arguments: [String]) throws -> [String] {
        guard arguments.first == "down" else { return arguments }
        let hasStep = arguments.contains { $0 == "--step" || $0.hasPrefix("--step=") }
        if arguments.contains("--all") {
            guard !hasStep else { throw MigrationCommandError("Pass --step or --all to down, not both.") }
            return arguments.filter { $0 != "--all" }
        }
        guard !hasStep, !asksForHelp(arguments) else { return arguments }
        return arguments + ["--step", "1"]
    }
}

/// Applies the pending migrations of `registry`, or of the SQL files in
/// `migrationsPath` without one, as `migrate up` does but without output.
/// An app with neither has nothing to apply. `withTestDatabase` runs it.
package func roost_applyPendingMigrations(
    to database: Database, registry: MigrationRegistry?,
    migrationsPath: URL = MigrationGenerator.defaultMigrationsDirectory
) async throws {
    let sources: [MigrationSource]
    if let registry {
        sources = try registry.sources()
    } else {
        guard FileManager.default.fileExists(atPath: migrationsPath.path) else { return }
        sources = [.sqlDirectory(migrationsPath)]
    }
    let connection = try DatabaseConnection(configuration: database.spectroConfiguration())
    do {
        try await MigrationRunner(connection: connection, sources: sources).runMigrations()
    } catch {
        await connection.shutdown()
        throw error
    }
    await connection.shutdown()
}

/// Writes one line to standard output at once, so progress shows through a pipe too.
package let writeLine: @Sendable (String) -> Void = { line in
    print(line)
    fflush(nil)
}

/// Applies or rolls back SQL files, writing a line as each migration commits, as
/// Spectro's migration command does for a registry. `MigrationManager` reports no
/// progress, so this drives `MigrationRunner` over the same directory and ledger.
private func runSQLMigrations(
    _ command: String, steps: Int, connection: DatabaseConnection, migrationsPath: URL,
    json: Bool, output: @escaping @Sendable (String) -> Void
) async throws {
    let runner = MigrationRunner(connection: connection, sources: [.sqlDirectory(migrationsPath)])
    let isUp = command == "up"
    let verb = isUp ? "Applied" : "Rolled back"
    let report: @Sendable (MigrationEvent) -> Void = { event in
        switch event {
        case .started(let id, let direction):
            if json { output(MigrationStreamLine.started(id: id, direction: direction).jsonLine()) }
        case .finished(let outcome):
            output(json
                ? MigrationStreamLine.finished(id: outcome.id, direction: outcome.direction,
                                               durationMs: milliseconds(outcome.duration)).jsonLine()
                : "\(verb) \(outcome.id) (\(formatDuration(outcome.duration)))")
        }
    }
    let clock = ContinuousClock()
    let start = clock.now
    let outcomes = isUp
        ? try await runner.runMigrations(onEvent: report)
        : try await runner.runRollback(steps: steps, onEvent: report)
    let elapsed = clock.now - start
    if json {
        output(MigrationStreamLine.summary(command: command, count: outcomes.count,
                                           durationMs: milliseconds(elapsed)).jsonLine())
    } else if outcomes.isEmpty {
        output(isUp ? "No pending migrations." : "No migrations to roll back.")
    } else {
        let count = outcomes.count == 1 ? "1 migration" : "\(outcomes.count) migrations"
        output("\(verb) \(count) in \(formatDuration(elapsed)).")
    }
}

/// Lists each SQL file with its ledger status, then applied IDs that have no file.
private func reportSQLMigrationStatus(
    connection: DatabaseConnection, migrationsPath: URL, json: Bool, output: @Sendable (String) -> Void
) async throws {
    let start = ContinuousClock.now
    let manager = MigrationManager(connection: connection, migrationsPath: migrationsPath)
    let files = try manager.discoverMigrations()
    let records = try await manager.getMigrationStatus()
    let byVersion = Dictionary(uniqueKeysWithValues: records.map { ($0.version, $0) })
    let known = Set(files.map(\.version))
    let missing = records.filter { !known.contains($0.version) }
    if json {
        for file in files {
            let record = byVersion[file.version]
            let status = record?.status ?? .pending
            output(MigrationStreamLine.migration(id: file.version, status: status, registered: true,
                                                 appliedAt: status == .completed ? record?.appliedAt : nil).jsonLine())
        }
        for record in missing {
            output(MigrationStreamLine.migration(id: record.version, status: record.status, registered: false,
                                                 appliedAt: record.status == .completed ? record.appliedAt : nil).jsonLine())
        }
        // Only a status that succeeded ends with a summary, so a reader draws no table for one that failed.
        output(MigrationStreamLine.summary(command: "status", count: files.count + missing.count,
                                           durationMs: milliseconds(ContinuousClock.now - start)).jsonLine())
        return
    }
    let rows = files.map { [$0.version, byVersion[$0.version]?.status.rawValue ?? "pending"] }
        + missing.map { [$0.version, $0.status.rawValue, "no migration file"] }
    guard !rows.isEmpty else { return output("No migrations found or applied.") }
    // Two spaces between columns; the last cell of a row isn't padded.
    let table = [["ID", "STATUS"]] + rows
    let widths = (0..<3).map { column in table.map { column < $0.count ? $0[column].count : 0 }.max() ?? 0 }
    for row in table {
        output(row.enumerated().map { index, cell in
            index == row.count - 1 ? cell : cell.padding(toLength: widths[index], withPad: " ", startingAt: 0)
        }.joined(separator: "  "))
    }
}

/// Whole milliseconds, rounded down, as the JSON stream reports them.
private func milliseconds(_ duration: Duration) -> Int {
    let (seconds, attoseconds) = duration.components
    return Int(seconds * 1000 + attoseconds / 1_000_000_000_000_000)
}

/// Milliseconds below a second, else tenths of seconds, as Spectro's text output.
private func formatDuration(_ duration: Duration) -> String {
    let ms = milliseconds(duration)
    return ms < 1000 ? "\(ms) ms" : String(format: "%.1f s", Double(ms) / 1000)
}

private struct MigrationCommandError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
