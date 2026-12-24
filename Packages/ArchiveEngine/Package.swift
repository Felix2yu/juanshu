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
        // 固定版本的轻量流式压缩过滤器，静态编译链接，不引入运行时动态库。
        .target(
            name: "CZstd",
            publicHeadersPath: ".",
            cSettings: [.headerSearchPath("."), .define("ZSTD_DISABLE_ASM")]
        ),
        .target(
            name: "CLz4",
            publicHeadersPath: "include",
            cSettings: [.headerSearchPath("include")]
        ),
        .target(
            name: "CBrotli",
            publicHeadersPath: "include",
            cSettings: [.headerSearchPath("include")]
        ),
        .target(
            name: "CStreamFilters",
            dependencies: ["CZstd", "CLz4", "CBrotli"],
            publicHeadersPath: "include",
            cSettings: [.headerSearchPath("include")],
            linkerSettings: [.linkedLibrary("compression")]
        ),
        .target(name: "ArchiveEngine", dependencies: ["ArchiveCore", "CAcl", "CStreamFilters"]),
        .testTarget(name: "ArchiveEngineTests", dependencies: ["ArchiveEngine", "ArchiveCore"])
    ],
    swiftLanguageModes: [.v6]
)
