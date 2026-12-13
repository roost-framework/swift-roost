// swift-tools-version: 6.3

import CompilerPluginSupport
import PackageDescription
import Foundation

// Opt in when developing the four repositories together. Published dependencies
// remain the default and are tested separately in CI.
func ecosystem(_ name: String, from version: Version,
               traits: Set<Package.Dependency.Trait> = [.defaults]) -> Package.Dependency {
    if name == "ESW", let path = ProcessInfo.processInfo.environment["ROOST_ESW_PATH"] {
        return .package(name: "esw", path: path)
    }
    if let root = ProcessInfo.processInfo.environment["ROOST_ECOSYSTEM_PATH"] {
        // Nexus 3 provides Hummingbird through its default trait. Nexus 2 provides it unconditionally.
        let localTraits: Set<Package.Dependency.Trait> = name == "Nexus" ? [.defaults] : traits
        return .package(name: name.lowercased(), path: "\(root)/\(name == "ESW" ? "esw" : name)", traits: localTraits)
    }
    return .package(url: "https://github.com/roost-framework/\(name).git", from: version, traits: traits)
}

// Until Spectro's scoped changesets are released, enable them with the sibling checkout.
// Remove this switch when raising the Spectro minimum and publish Roost before the CLI.
let scopedChangesets: [SwiftSetting] = ProcessInfo.processInfo.environment["ROOST_ECOSYSTEM_PATH"] == nil
    ? [] : [.define("SPECTRO_SCOPED_CHANGESETS")]

let package = Package(
    name: "swift-roost",
    platforms: [
        .macOS(.v15),
    ],
    products: [
        .library(name: "Roost", targets: ["Roost"]),
        .library(name: "RoostTest", targets: ["RoostTest"]),
    ],
    traits: [
        // No effect since roost-cli dropped `roost spectro`. Declared so apps that enable
        // it, as `roost new` used to write, still resolve.
        .trait(name: "RichTerminal", description: "No effect; kept for apps that enable it."),
        // Off by default, so apps without a Valkey store don't fetch valkey-swift.
        .trait(name: "Valkey",
               description: "A Valkey or Redis server as the app's key-value store: `ROOST_STORE_URL=valkey://…`."),
        .default(enabledTraits: []),
    ],
    dependencies: [
        // `Migrations` gives `App migrate` Spectro's migration command. Without `CLI`,
        // apps don't build the spectro executable or fetch Noora.
        ecosystem("Spectro", from: "4.1.0", traits: ["Migrations"]),
        // Roost doesn't use Nexus's Vapor adapter.
        ecosystem("Nexus", from: "2.1.0", traits: []),
        // From 1.13.0 a live view keeps its state in the page's URL (`handleParams`),
        // and from 1.14.0 it sets the page's title (`title(_:)`).
        ecosystem("ESW", from: "1.14.0"),
        .package(url: "https://github.com/swift-server/swift-service-lifecycle", from: "2.12.1"),
        .package(
            url: "https://github.com/hummingbird-project/hummingbird.git",
            from: "2.0.0"
        ),
        // Channel sockets.
        .package(url: "https://github.com/hummingbird-project/hummingbird-websocket.git", from: "2.8.1"),
        .package(
            url: "https://github.com/apple/swift-crypto.git",
            from: "3.0.0"
        ),
        .package(
            url: "https://github.com/apple/swift-metrics.git",
            from: "2.0.0"
        ),
        .package(
            url: "https://github.com/apple/swift-distributed-tracing.git",
            from: "1.3.0"
        ),
        .package(
            url: "https://github.com/apple/swift-log.git",
            from: "1.0.0"
        ),
        // Used only with the `Valkey` trait. Its other dependencies are already in Roost's graph.
        .package(
            url: "https://github.com/valkey-io/valkey-swift.git",
            from: "1.5.0"
        ),
        // SMTP delivery. Already in the graph through Hummingbird.
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.98.0"),
        .package(
            url: "https://github.com/apple/swift-nio-ssl.git",
            from: "2.29.0"
        ),
        // Background jobs, kept in the app's PostgreSQL database.
        .package(url: "https://github.com/hummingbird-project/swift-jobs.git", from: "1.4.0"),
        .package(url: "https://github.com/hummingbird-project/swift-jobs-postgres.git", from: "1.5.0"),
        .package(url: "https://github.com/hummingbird-project/postgres-migrations.git", from: "1.1.0"),
        .package(url: "https://github.com/vapor/postgres-nio.git", from: "1.30.1"),
        // The @Controller and @Resource macros. ESW's macros already put it in apps' graphs.
        .package(url: "https://github.com/swiftlang/swift-syntax.git", "600.0.0"..<"700.0.0"),
    ],
    targets: [
        .macro(
            name: "RoostMacros",
            dependencies: [
                .product(name: "SwiftSyntax", package: "swift-syntax"),
                .product(name: "SwiftSyntaxBuilder", package: "swift-syntax"),
                .product(name: "SwiftSyntaxMacros", package: "swift-syntax"),
                .product(name: "SwiftDiagnostics", package: "swift-syntax"),
                .product(name: "SwiftCompilerPlugin", package: "swift-syntax"),
            ]
        ),
        .target(
            name: "Roost",
            dependencies: [
                "RoostMacros",
                .product(name: "SpectroKit", package: "Spectro"),
                .product(name: "SpectroMigrations", package: "Spectro"),
                .product(name: "SpectroCommon", package: "Spectro"),
                .product(name: "Nexus", package: "Nexus"),
                .product(name: "NexusRouter", package: "Nexus"),
                .product(name: "NexusHummingbird", package: "Nexus"),
                .product(name: "ESW", package: "esw"),
                .product(name: "ESWLive", package: "esw"),
                .product(name: "ServiceLifecycle", package: "swift-service-lifecycle"),
                .product(name: "Hummingbird", package: "hummingbird"),
                .product(name: "HummingbirdCore", package: "hummingbird"),
                .product(name: "HummingbirdHTTP2", package: "hummingbird"),
                .product(name: "HummingbirdTLS", package: "hummingbird"),
                .product(name: "HummingbirdWebSocket", package: "hummingbird-websocket"),
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "Metrics", package: "swift-metrics"),
                .product(name: "Tracing", package: "swift-distributed-tracing"),
                .product(name: "Logging", package: "swift-log"),
                .product(name: "Valkey", package: "valkey-swift", condition: .when(traits: ["Valkey"])),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOSSL", package: "swift-nio-ssl"),
                .product(name: "Jobs", package: "swift-jobs"),
                .product(name: "JobsPostgres", package: "swift-jobs-postgres"),
                .product(name: "PostgresMigrations", package: "postgres-migrations"),
                .product(name: "PostgresNIO", package: "postgres-nio"),
            ],
            swiftSettings: scopedChangesets
        ),
        .target(
            name: "RoostTest",
            dependencies: [
                "Roost",
                .product(name: "NexusTest", package: "Nexus"),
            ]
        ),
        .testTarget(
            name: "RoostTests",
            dependencies: [
                "Roost",
                "RoostTest",
                .product(name: "NexusTest", package: "Nexus"),
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "InMemoryTracing", package: "swift-distributed-tracing"),
                .product(name: "HummingbirdTesting", package: "hummingbird"),
                .product(name: "HummingbirdWSTesting", package: "hummingbird-websocket"),
                .product(name: "HummingbirdWSClient", package: "hummingbird-websocket"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOSSL", package: "swift-nio-ssl"),
                .product(name: "PostgresNIO", package: "postgres-nio"),
                .product(name: "Logging", package: "swift-log"),
            ],
            swiftSettings: scopedChangesets
        ),
        .testTarget(
            name: "RoostMacrosTests",
            dependencies: [
                "RoostMacros",
                .product(name: "SwiftParser", package: "swift-syntax"),
                .product(name: "SwiftSyntaxMacroExpansion", package: "swift-syntax"),
                .product(name: "SwiftSyntaxMacrosGenericTestSupport", package: "swift-syntax"),
            ]
        ),
    ]
)
