// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "PhotoSyncMac",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(name: "PhotoSyncMac", path: "Sources/PhotoSyncMac"),
        .testTarget(name: "PhotoSyncMacTests", dependencies: ["PhotoSyncMac"], path: "Tests/PhotoSyncMacTests"),
    ]
)
