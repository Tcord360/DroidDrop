// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "DroidDropMac",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(name: "DroidDropMac", path: "Sources/DroidDropMac"),
        .testTarget(name: "DroidDropMacTests", dependencies: ["DroidDropMac"], path: "Tests/DroidDropMacTests"),
    ]
)
