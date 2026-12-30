// swift-tools-version: 6.2
import PackageDescription
let package = Package(
    name: "SyncLab",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "SyncLab", targets: ["SyncLab"])],
    targets: [
        .target(name: "SyncCore"),
        .executableTarget(name: "SyncLab", dependencies: ["SyncCore"]),
        .testTarget(name: "SyncCoreTests", dependencies: ["SyncCore"])
    ]
)
