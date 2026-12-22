// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MaruWorkbench",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "MaruWorkbench", path: "Sources/App"),
        .testTarget(name: "MaruWorkbenchTests", dependencies: ["MaruWorkbench"]),
    ],
    swiftLanguageModes: [.v5]
)
