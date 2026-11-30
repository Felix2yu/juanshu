// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "PreviewKit",
    platforms: [.macOS(.v27)],
    products: [.library(name: "PreviewKit", targets: ["PreviewKit"])],
    dependencies: [
        .package(path: "../ArchiveCore"),
        .package(path: "../ArchiveEngine")
    ],
    targets: [
        .target(name: "PreviewKit", dependencies: ["ArchiveCore", "ArchiveEngine"]),
        .testTarget(name: "PreviewKitTests", dependencies: ["PreviewKit"])
    ],
    swiftLanguageModes: [.v6]
)
