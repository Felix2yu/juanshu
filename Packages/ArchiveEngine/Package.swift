// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "ArchiveEngine",
    platforms: [.macOS(.v27)],
    products: [.library(name: "ArchiveEngine", targets: ["ArchiveEngine"])],
    dependencies: [
        .package(path: "../ArchiveCore")
    ],
    targets: [
        .target(name: "CAcl", publicHeadersPath: "include"),
        .target(name: "ArchiveEngine", dependencies: ["ArchiveCore", "CAcl"]),
        .testTarget(name: "ArchiveEngineTests", dependencies: ["ArchiveEngine", "ArchiveCore"])
    ],
    swiftLanguageModes: [.v6]
)
