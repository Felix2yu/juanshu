// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "ArchiveCore",
    platforms: [.macOS(.v27)],
    products: [.library(name: "ArchiveCore", targets: ["ArchiveCore"])],
    targets: [
        .target(name: "ArchiveCore"),
        .testTarget(name: "ArchiveCoreTests", dependencies: ["ArchiveCore"])
    ],
    swiftLanguageModes: [.v6]
)
