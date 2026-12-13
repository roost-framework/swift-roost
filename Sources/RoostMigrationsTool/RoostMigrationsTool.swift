import Foundation

/// Writes `MigrationRegistry.discovered` for the RoostMigrations plugin.
///
/// `RoostMigrationsTool --output <file> [--sql <directory>] [--unbundled-sql <path>] <migration>…`
///
/// - `--sql`: the name of the SQL directory that the target bundles with `.copy("Migrations/SQL")`.
/// - `--unbundled-sql`: a `Migrations/SQL` directory with SQL files that the target doesn't bundle.
///   Reported as an error, because the app's migrations would otherwise skip those files.
@main
struct RoostMigrationsTool {
    static func main() {
        var arguments = CommandLine.arguments.dropFirst()
        var output: String?
        var sqlDirectory: String?
        var problems: [MigrationDiscovery.Problem] = []
        var files: [String] = []
        while let argument = arguments.popFirst() {
            switch argument {
            case "--output": output = arguments.popFirst()
            case "--sql": sqlDirectory = arguments.popFirst()
            case "--unbundled-sql":
                let path = arguments.popFirst() ?? "Migrations/SQL"
                problems.append(.init(
                    path: path, line: 1,
                    message: "Migrations/SQL holds SQL migrations that the target doesn't bundle. "
                        + "Add resources: [.copy(\"Migrations/SQL\")] to the target in Package.swift."
                ))
            default: files.append(argument)
            }
        }
        guard let output else {
            FileHandle.standardError.write(Data("RoostMigrationsTool: missing --output\n".utf8))
            exit(2)
        }
        var migrations: [MigrationDiscovery.Migration] = []
        for path in files.sorted(by: { ($0 as NSString).lastPathComponent < ($1 as NSString).lastPathComponent }) {
            do {
                let source = try String(contentsOfFile: path, encoding: .utf8)
                switch MigrationDiscovery.migration(at: path, source: source) {
                case .success(let migration): migrations.append(migration)
                case .failure(let problem): problems.append(problem)
                }
            } catch {
                problems.append(.init(path: path, line: 1, message: "Can't read this migration: \(error)"))
            }
        }
        guard problems.isEmpty else {
            FileHandle.standardError.write(Data(problems.map { "\($0)\n" }.joined().utf8))
            exit(1)
        }
        do {
            try MigrationDiscovery.registry(migrations, sqlDirectory: sqlDirectory)
                .write(toFile: output, atomically: true, encoding: .utf8)
        } catch {
            FileHandle.standardError.write(Data("RoostMigrationsTool: can't write \(output): \(error)\n".utf8))
            exit(1)
        }
    }
}
