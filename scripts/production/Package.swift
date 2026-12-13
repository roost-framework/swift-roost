// swift-tools-version: 6.3
import PackageDescription

let package = Package(
    name: "RoostProbe",
    platforms: [.macOS(.v15)],
    dependencies: [.package(name: "swift-roost", path: "../..", traits: [.defaults, "Valkey"])],
    targets: [
        .executableTarget(name: "RoostProbe", dependencies: [.product(name: "Roost", package: "swift-roost")])
    ]
)
