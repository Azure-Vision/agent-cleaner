// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "CleanMaster",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "CleanCore"),
        .executableTarget(name: "CleanMaster", dependencies: ["CleanCore"]),
        .testTarget(name: "CleanCoreTests", dependencies: ["CleanCore"]),
    ]
)
