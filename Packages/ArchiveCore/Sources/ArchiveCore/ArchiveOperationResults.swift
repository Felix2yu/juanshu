import Foundation

public struct ArchiveCreationResult: Sendable {
    public let outputURLs: [URL]
    public let manifest: ArchiveCreationManifest
    public let tested: Bool

    public init(outputURLs: [URL], manifest: ArchiveCreationManifest, tested: Bool) {
        self.outputURLs = outputURLs
        self.manifest = manifest
        self.tested = tested
    }
}

public struct ArchiveChecksumResult: Sendable, Hashable {
    public let byteCount: UInt64
    public let sha256: String
    public let crc32: String

    public init(byteCount: UInt64, sha256: String, crc32: String) {
        self.byteCount = byteCount
        self.sha256 = sha256
        self.crc32 = crc32
    }

    public var sha256Display: String { sha256.uppercased() }
    public var crc32Display: String { crc32.uppercased() }
}
