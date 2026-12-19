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

/// 归档局部修改：直接在原归档上删除、重命名或添加/更新条目。
/// 添加时 `paths` 与 `files` 一一对应；传空数组表示使用各输入文件自己的名称。
public enum ArchiveMutation: Sendable {
    case delete(paths: [String])
    case rename(path: String, to: String)
    case add(files: [URL], paths: [String])
}

public struct ArchiveMutationResult: Sendable {
    public let url: URL
    public let entries: [ArchiveEntry]

    public init(url: URL, entries: [ArchiveEntry]) {
        self.url = url
        self.entries = entries
    }
}

/// 7zz 26.06 `h -scrc*` 支持的全部哈希算法，顺序即校验面板的展示顺序。
public enum ArchiveHashAlgorithm: String, CaseIterable, Sendable, Hashable, Identifiable {
    case crc32
    case crc64
    case sha256
    case sha1
    case blake2sp
    case md5
    case xxh64
    case sha384
    case sha512
    case sha3_256

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .crc32: "CRC32"
        case .crc64: "CRC64"
        case .sha256: "SHA-256"
        case .sha1: "SHA-1"
        case .blake2sp: "BLAKE2sp"
        case .md5: "MD5"
        case .xxh64: "XXH64"
        case .sha384: "SHA-384"
        case .sha512: "SHA-512"
        case .sha3_256: "SHA3-256"
        }
    }

    /// 7zz `-scrc` 输出中的名称（大小写不敏感匹配）。
    public var sevenZipName: String {
        switch self {
        case .crc32: "CRC32"
        case .crc64: "CRC64"
        case .sha256: "SHA256"
        case .sha1: "SHA1"
        case .blake2sp: "BLAKE2SP"
        case .md5: "MD5"
        case .xxh64: "XXH64"
        case .sha384: "SHA384"
        case .sha512: "SHA512"
        case .sha3_256: "SHA3-256"
        }
    }

    public static func parse(_ name: String) -> ArchiveHashAlgorithm? {
        let needle = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return allCases.first { $0.rawValue.lowercased() == needle || $0.displayName.lowercased() == needle || $0.sevenZipName.lowercased() == needle }
    }
}

public struct ArchiveChecksumResult: Sendable, Hashable {
    public let byteCount: UInt64
    public let sha256: String
    public let crc32: String
    /// 本次实际计算出的算法与十六进制摘要；默认构造只包含 SHA-256 与 CRC32。
    public let values: [ArchiveHashAlgorithm: String]

    public init(
        byteCount: UInt64,
        sha256: String,
        crc32: String,
        values: [ArchiveHashAlgorithm: String]? = nil
    ) {
        self.byteCount = byteCount
        self.sha256 = sha256
        self.crc32 = crc32
        self.values = values ?? [.sha256: sha256, .crc32: crc32]
    }

    public var sha256Display: String { sha256.uppercased() }
    public var crc32Display: String { crc32.uppercased() }

    /// 按固定算法顺序返回已计算的值，供界面稳定展示。
    public var orderedValues: [(ArchiveHashAlgorithm, String)] {
        ArchiveHashAlgorithm.allCases.compactMap { algorithm in
            values[algorithm].map { (algorithm, $0) }
        }
    }
}
