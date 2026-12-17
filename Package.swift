// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "GhostBoard",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "GhostBoard", targets: ["GhostBoard"])],
    targets: [
        .target(name: "BoardCore", linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(name: "GhostBoard", dependencies: ["BoardCore"]),
        .testTarget(name: "BoardCoreTests", dependencies: ["BoardCore"])
    ]
)
