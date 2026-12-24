import Foundation

/// 某格式可暴露给用户的选项能力。UI 与引擎都以此为准，避免两处判断漂移。
/// 所有开关都经过 7zz 26.06 实测：传了参数要么真正生效，要么明确不支持而不传。
public struct FormatCapabilities: Sendable, Equatable {
    public let format: ArchiveFormat
    /// 压缩级别范围。nil 表示该格式不提供压缩级别（TAR）。
    public let levelRange: ClosedRange<Int>?
    public let supportsSolid: Bool
    /// 字典/块大小档位（字节）。nil 表示该格式不支持 -md。
    /// 7z/xz 是字典大小，bzip2 是块大小；UI 文案由 format 决定。
    public let dictionaryOptions: [UInt64]?
    public let supportsThreads: Bool
    public let supportsVolumes: Bool
    public let supportsPassword: Bool
    /// 支持同时加密文件名（仅 7z 头加密）。
    public let supportsHeaderEncryption: Bool
    public let requiresSingleFile: Bool

    public init(
        format: ArchiveFormat,
        levelRange: ClosedRange<Int>?,
        supportsSolid: Bool,
        dictionaryOptions: [UInt64]?,
        supportsThreads: Bool,
        supportsVolumes: Bool,
        supportsPassword: Bool,
        supportsHeaderEncryption: Bool,
        requiresSingleFile: Bool
    ) {
        self.format = format
        self.levelRange = levelRange
        self.supportsSolid = supportsSolid
        self.dictionaryOptions = dictionaryOptions
        self.supportsThreads = supportsThreads
        self.supportsVolumes = supportsVolumes
        self.supportsPassword = supportsPassword
        self.supportsHeaderEncryption = supportsHeaderEncryption
        self.requiresSingleFile = requiresSingleFile
    }
}

public extension ArchiveFormat {
    /// 用户可调的字典/块大小档位。
    static let dictionaryOptions7z: [UInt64] = [64 * 1024, 1024 * 1024, 4 * 1024 * 1024, 16 * 1024 * 1024, 64 * 1024 * 1024]
    static let dictionaryOptionsXZ: [UInt64] = [64 * 1024, 1024 * 1024, 4 * 1024 * 1024, 16 * 1024 * 1024, 64 * 1024 * 1024]
    /// bzip2 的 -md 是块大小，7zz 接受 100k…900k。
    static let blockSizeOptionsBZIP2: [UInt64] = [100 * 1024, 300 * 1024, 500 * 1024, 700 * 1024, 900 * 1024]

    /// 该格式的选项能力。只读格式返回 nil（它们不出现在创建界面）。
    var capabilities: FormatCapabilities? {
        switch self {
        case .sevenZip:
            return FormatCapabilities(
                format: self,
                levelRange: 0...9,
                supportsSolid: true,
                dictionaryOptions: Self.dictionaryOptions7z,
                supportsThreads: true,
                supportsVolumes: true,
                supportsPassword: true,
                supportsHeaderEncryption: true,
                requiresSingleFile: false
            )
        case .zip:
            // 实测 zip 传 -md 会创建失败，故不暴露字典。
            return FormatCapabilities(
                format: self,
                levelRange: 0...9,
                supportsSolid: false,
                dictionaryOptions: nil,
                supportsThreads: true,
                supportsVolumes: true,
                supportsPassword: true,
                supportsHeaderEncryption: false,
                requiresSingleFile: false
            )
        case .tar:
            // 纯打包，无压缩级别、无加密。
            return FormatCapabilities(
                format: self,
                levelRange: nil,
                supportsSolid: false,
                dictionaryOptions: nil,
                supportsThreads: false,
                supportsVolumes: true,
                supportsPassword: false,
                supportsHeaderEncryption: false,
                requiresSingleFile: false
            )
        case .gzip:
            return FormatCapabilities(
                format: self,
                levelRange: 0...9,
                supportsSolid: false,
                dictionaryOptions: nil,
                supportsThreads: true,
                supportsVolumes: true,
                supportsPassword: false,
                supportsHeaderEncryption: false,
                requiresSingleFile: true
            )
        case .bzip2:
            return FormatCapabilities(
                format: self,
                levelRange: 0...9,
                supportsSolid: false,
                dictionaryOptions: Self.blockSizeOptionsBZIP2,
                supportsThreads: true,
                supportsVolumes: true,
                supportsPassword: false,
                supportsHeaderEncryption: false,
                requiresSingleFile: true
            )
        case .xz:
            return FormatCapabilities(
                format: self,
                levelRange: 0...9,
                supportsSolid: true,
                dictionaryOptions: Self.dictionaryOptionsXZ,
                supportsThreads: true,
                supportsVolumes: true,
                supportsPassword: false,
                supportsHeaderEncryption: false,
                requiresSingleFile: true
            )
        case .zstd, .lz4, .brotli, .lzfse:
            // 内建流式过滤器：无密码、无分卷、无固实，仅提供 0...9 压缩级别。
            return FormatCapabilities(
                format: self,
                levelRange: 0...9,
                supportsSolid: false,
                dictionaryOptions: nil,
                supportsThreads: false,
                supportsVolumes: false,
                supportsPassword: false,
                supportsHeaderEncryption: false,
                requiresSingleFile: true
            )
        default:
            return nil
        }
    }
}
