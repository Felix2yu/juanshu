import Foundation

/// 与 TAR 组合或独立使用的流式压缩过滤器。
/// `gzip/bzip2/xz` 由 7zz 处理；`zstd/lz4/brotli/lzfse` 由 ArchiveEngine 的流式过滤器处理。
public enum StreamFilterKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case gzip
    case bzip2
    case xz
    case zstd
    case lz4
    case brotli
    case lzfse

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .gzip: "Gzip"
        case .bzip2: "Bzip2"
        case .xz: "XZ"
        case .zstd: "Zstandard"
        case .lz4: "LZ4"
        case .brotli: "Brotli"
        case .lzfse: "LZFSE"
        }
    }

    public var fileExtension: String {
        switch self {
        case .gzip: "gz"
        case .bzip2: "bz2"
        case .xz: "xz"
        case .zstd: "zst"
        case .lz4: "lz4"
        case .brotli: "br"
        case .lzfse: "lzfse"
        }
    }

    public var shortTarSuffix: String {
        switch self {
        case .gzip: "tgz"
        case .bzip2: "tbz2"
        case .xz: "txz"
        case .zstd: "tzst"
        case .lz4: "tlz4"
        case .brotli: "tbr"
        case .lzfse: "tlzfse"
        }
    }

    /// 复合 tar 的完整后缀，例如 `tar.zst`。
    public var tarSuffix: String { ".tar.\(fileExtension)" }

    public var singleStreamFormat: ArchiveFormat {
        switch self {
        case .gzip: .gzip
        case .bzip2: .bzip2
        case .xz: .xz
        case .zstd: .zstd
        case .lz4: .lz4
        case .brotli: .brotli
        case .lzfse: .lzfse
        }
    }

    /// 是否由内建流式过滤器（而非 7zz）负责压缩/解压。
    public var usesStreamEngine: Bool {
        switch self {
        case .zstd, .lz4, .brotli, .lzfse: true
        case .gzip, .bzip2, .xz: false
        }
    }

    /// 由复合 tar 文件名后缀识别外层过滤器。
    public static func detectCompoundTarFilter(in fileName: String) -> StreamFilterKind? {
        let lower = fileName.lowercased()
        for kind in allCases {
            if lower.hasSuffix(kind.tarSuffix) || lower.hasSuffix("." + kind.shortTarSuffix) {
                return kind
            }
        }
        return nil
    }
}
