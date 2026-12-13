import Foundation
import PackagePlugin

/// Generates `MigrationRegistry.discovered` from the files in the target's `Migrations/` directory,
/// so that an app's `var migrations: MigrationRegistry? { .discovered }` lists every migration
/// without anyone maintaining the list.
@main
struct RoostMigrations: BuildToolPlugin {
    func createBuildCommands(context: PluginContext, target: Target) throws -> [Command] {
        guard let target = target as? SourceModuleTarget else { return [] }
        let directory = target.directoryURL.appending(path: "Migrations").standardizedFileURL.path
        let sqlDirectory = directory + "/SQL"
        // Only the files directly in Migrations/: a subdirectory can hold helpers and SQL history.
        let migrations = target.sourceFiles(withSuffix: "swift").map(\.url)
            .filter { $0.deletingLastPathComponent().standardizedFileURL.path == directory }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        // `.copy("Migrations/SQL")` bundles the directory as one resource, named SQL in the bundle.
        let bundlesSQL = target.sourceFiles.contains {
            $0.type == .resource && $0.url.standardizedFileURL.path == sqlDirectory
        }
        let sqlFiles = (try? FileManager.default.contentsOfDirectory(atPath: sqlDirectory))?
            .filter { $0.hasSuffix(".sql") } ?? []
        let output = context.pluginWorkDirectoryURL.appending(path: "RoostDiscoveredMigrations.swift")
        return [.buildCommand(
            displayName: "Listing the migrations of \(target.name)",
            executable: try context.tool(named: "RoostMigrationsTool").url,
            arguments: ["--output", output.path]
                + (bundlesSQL ? ["--sql", "SQL"] : sqlFiles.isEmpty ? [] : ["--unbundled-sql", sqlDirectory])
                + migrations.map(\.path),
            inputFiles: migrations,
            outputFiles: [output]
        )]
    }
}
