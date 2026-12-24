import Foundation

public struct CompressionPreset: Identifiable, Sendable, Hashable {
    public let id: String
    public let displayName: String
    public let detail: String
    public let compressionLevel: Int
    public let solid: Bool
    public let dictionarySizeBytes: UInt64
    public let threadCount: Int
    public let volumeSizeBytes: UInt64

    public init(
        id: String,
        displayName: String,
        detail: String,
        compressionLevel: Int,
        solid: Bool = false,
        dictionarySizeBytes: UInt64 = 0,
        threadCount: Int = 0,
        volumeSizeBytes: UInt64 = 0
    ) {
        self.id = id
        self.displayName = displayName
        self.detail = detail
        self.compressionLevel = compressionLevel
        self.solid = solid
        self.dictionarySizeBytes = dictionarySizeBytes
        self.threadCount = threadCount
        self.volumeSizeBytes = volumeSizeBytes
    }

    public static let custom = CompressionPreset(
        id: "custom",
        displayName: "自定义",
        detail: "手动调整压缩参数",
        compressionLevel: 6
    )

    public static func presets(for format: ArchiveFormat) -> [CompressionPreset] {
        switch format {
        case .zip:
            return [
                CompressionPreset(id: "zip-store", displayName: "仅存储", detail: "速度最快，不压缩", compressionLevel: 0),
                CompressionPreset(id: "zip-recommended", displayName: "日常分享", detail: "推荐的速度与体积平衡", compressionLevel: 6),
                CompressionPreset(id: "zip-maximum", displayName: "最大压缩", detail: "更小体积，创建更慢", compressionLevel: 9)
            ]
        case .tar:
            return [
                CompressionPreset(id: "tar-standard", displayName: "标准 TAR", detail: "保留目录结构，不压缩", compressionLevel: 0)
            ]
        case .sevenZip:
            return [
                CompressionPreset(id: "7z-fast", displayName: "快速", detail: "关闭固实，适合频繁读取", compressionLevel: 1, solid: false, dictionarySizeBytes: 1024 * 1024),
                CompressionPreset(id: "7z-recommended", displayName: "推荐", detail: "固实压缩，体积与速度平衡", compressionLevel: 5, solid: true, dictionarySizeBytes: 16 * 1024 * 1024),
                CompressionPreset(id: "7z-maximum", displayName: "最大压缩", detail: "更大字典，适合长期归档", compressionLevel: 9, solid: true, dictionarySizeBytes: 64 * 1024 * 1024),
                CompressionPreset(id: "7z-split", displayName: "4 GiB 分卷", detail: "推荐参数，每卷 4 GiB", compressionLevel: 5, solid: true, dictionarySizeBytes: 16 * 1024 * 1024, volumeSizeBytes: 4 * 1024 * 1024 * 1024)
            ]
        case .gzip, .bzip2, .xz, .zstd, .lz4, .brotli, .lzfse:
            // 单流压缩仅一个级别档位可调，无固实/字典概念。
            return [
                CompressionPreset(id: "\(format.rawValue)-recommended", displayName: "推荐", detail: "单个文件的标准压缩", compressionLevel: 6)
            ]
        // RAR 与其余只读格式不提供创建预设。
        default:
            return []
        }
    }
}

public struct ArchiveCreationOptions: Sendable {
    public var compressionLevel: Int
    public var password: String?
    public var encryptHeaders: Bool
    public var solid: Bool
    public var dictionarySizeBytes: UInt64
    public var threadCount: Int
    public var volumeSizeBytes: UInt64
    public var filters: ArchiveFilterRuleSet
    public var testAfterCreation: Bool

    public init(
        compressionLevel: Int = 6,
        password: String? = nil,
        encryptHeaders: Bool = true,
        solid: Bool = false,
        dictionarySizeBytes: UInt64 = 0,
        threadCount: Int = 0,
        volumeSizeBytes: UInt64 = 0,
        filters: ArchiveFilterRuleSet = .privacyDefaults,
        testAfterCreation: Bool = true
    ) {
        self.compressionLevel = min(9, max(0, compressionLevel))
        self.password = password
        self.encryptHeaders = encryptHeaders
        self.solid = solid
        self.dictionarySizeBytes = dictionarySizeBytes
        self.threadCount = max(0, threadCount)
        self.volumeSizeBytes = volumeSizeBytes
        self.filters = filters
        self.testAfterCreation = testAfterCreation
    }

    public static let `default` = ArchiveCreationOptions()
}

public struct ArchiveExtractionOptions: Sendable, Hashable {
    public var skipEmptyDirectories: Bool
    public var flattenDirectories: Bool
    public var windowsSafeNames: Bool
    /// 抢救模式：归档部分损坏时保留已成功解压的文件，并报告失败的条目。
    public var keepBroken: Bool

    public init(
        skipEmptyDirectories: Bool = false,
        flattenDirectories: Bool = false,
        windowsSafeNames: Bool = false,
        keepBroken: Bool = false
    ) {
        self.skipEmptyDirectories = skipEmptyDirectories
        self.flattenDirectories = flattenDirectories
        self.windowsSafeNames = windowsSafeNames
        self.keepBroken = keepBroken
    }

    public static let `default` = ArchiveExtractionOptions()
}

public struct ArchiveProgress: Sendable {
    public let fractionCompleted: Double
    public let estimatedSecondsRemaining: TimeInterval?

    public init(fractionCompleted: Double, estimatedSecondsRemaining: TimeInterval? = nil) {
        self.fractionCompleted = min(1, max(0, fractionCompleted))
        self.estimatedSecondsRemaining = estimatedSecondsRemaining
    }
}
