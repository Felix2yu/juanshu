import Foundation

public enum ArchiveFormat: String, Codable, Sendable, CaseIterable, Identifiable {
    // 可创建格式（界面 Picker 仅暴露前三项）
    case zip
    case tar
    case sevenZip
    case rar
    // 只读格式：7zz 可列出并解压，但本应用不提供创建界面
    case gzip
    case bzip2
    case xz
    case zstd
    case lzma
    case cab
    case ar
    case rpm
    case lzh
    case iso
    case dmg
    case xar
    case wim
    case chm
    case cpio
    case arj
    case z
    case msi

    public var id: String { rawValue }

    /// 本应用界面是否提供创建该格式。只读格式即使 7zz 能写也不暴露。
    public var isCreatable: Bool {
        switch self {
        case .zip, .tar, .sevenZip, .gzip, .bzip2, .xz: true
        default: false
        }
    }

    /// 单流压缩格式：只能处理一个文件，不支持密码与目录。
    public var isSingleStream: Bool {
        switch self {
        case .gzip, .bzip2, .xz: true
        default: false
        }
    }

    public var displayName: String {
        switch self {
        case .zip: "ZIP"
        case .tar: "TAR"
        case .sevenZip: "7z"
        case .rar: "RAR"
        case .gzip: "Gzip"
        case .bzip2: "Bzip2"
        case .xz: "XZ"
        case .zstd: "Zstandard"
        case .lzma: "LZMA"
        case .cab: "CAB"
        case .ar: "AR / DEB"
        case .rpm: "RPM"
        case .lzh: "LZH"
        case .iso: "ISO"
        case .dmg: "DMG"
        case .xar: "XAR / PKG"
        case .wim: "WIM"
        case .chm: "CHM"
        case .cpio: "CPIO"
        case .arj: "ARJ"
        case .z: "Z"
        case .msi: "MSI"
        }
    }

    public var fileExtension: String {
        switch self {
        case .zip: "zip"
        case .tar: "tar"
        case .sevenZip: "7z"
        case .rar: "rar"
        case .gzip: "gz"
        case .bzip2: "bz2"
        case .xz: "xz"
        case .zstd: "zst"
        case .lzma: "lzma"
        case .cab: "cab"
        case .ar: "a"
        case .rpm: "rpm"
        case .lzh: "lzh"
        case .iso: "iso"
        case .dmg: "dmg"
        case .xar: "xar"
        case .wim: "wim"
        case .chm: "chm"
        case .cpio: "cpio"
        case .arj: "arj"
        case .z: "Z"
        case .msi: "msi"
        }
    }

    /// 该格式可被识别的全部文件扩展名（小写比较）。
    public var pathExtensions: [String] {
        switch self {
        case .zip: ["zip", "zipx"]
        // 复合 tar 后缀统一归在 tar 名下，与 detect 的优先判定保持一致。
        case .tar: ["tar", "ova", "tar.gz", "tgz", "tar.bz2", "tbz2", "tar.xz", "txz", "tar.zst", "tzst"]
        case .sevenZip: ["7z"]
        case .rar: ["rar", "r00"]
        case .gzip: ["gz", "gzip"]
        case .bzip2: ["bz2", "bzip2"]
        case .xz: ["xz"]
        case .zstd: ["zst", "zstd"]
        case .lzma: ["lzma", "lzma86"]
        case .cab: ["cab"]
        case .ar: ["a", "deb", "udeb", "lib"]
        case .rpm: ["rpm"]
        case .lzh: ["lzh", "lha"]
        case .iso: ["iso"]
        case .dmg: ["dmg"]
        case .xar: ["xar", "pkg", "xip"]
        case .wim: ["wim", "swm", "esd"]
        case .chm: ["chm", "chi", "chq", "chw"]
        case .cpio: ["cpio"]
        case .arj: ["arj"]
        case .z: ["z"]
        case .msi: ["msi", "msp", "msm"]
        }
    }

    /// 复合 tar 后缀：外层是压缩流，内层是 tar（如 .tar.gz、.tgz）。
    /// 7zz 处理这类文件时只解外层，应用需要再展开一层，浏览与解压才能一次到位。
    public static let compoundTarSuffixes = [
        ".tar.gz", ".tgz", ".tar.bz2", ".tbz2", ".tar.xz", ".txz", ".tar.zst", ".tzst"
    ]

    /// 是否为复合 tar 归档（扩展名判定，与 `detect` 保持一致）。
    public static func isCompoundTar(at url: URL) -> Bool {
        let path = url.path.lowercased()
        return compoundTarSuffixes.contains { path.hasSuffix($0) }
    }

    public static func detect(from url: URL) -> ArchiveFormat? {
        let path = url.path.lowercased()
        // 复合 tar 优先：本质是 tar 归档，按 tar 展示，解压链路相同。
        if compoundTarSuffixes.contains(where: { path.hasSuffix($0) }) {
            return .tar
        }
        for format in allCases {
            if format.pathExtensions.contains(where: { path.hasSuffix(".\($0.lowercased())") }) {
                return format
            }
        }
        // 分卷首片：.7z.001 / .zip.001 / .tar.001 等，去掉 .001 后再判一次。
        if let stem = path.split(separator: "/").last, stem.hasSuffix(".001") {
            let base = String(stem.dropLast(4))
            if let inner = allCases.first(where: { format in
                format.pathExtensions.contains { base.hasSuffix(".\($0.lowercased())") }
            }) {
                return inner
            }
        }
        return nil
    }
}

public struct ArchiveEntry: Identifiable, Hashable, Sendable {
    public let path: String
    public let isDirectory: Bool
    public let size: UInt64
    public let compressedSize: UInt64?
    public let modifiedDate: Date?
    public let isEncrypted: Bool
    public let method: String?
    public let attributes: String?

    public init(
        path: String,
        isDirectory: Bool,
        size: UInt64,
        compressedSize: UInt64? = nil,
        modifiedDate: Date? = nil,
        isEncrypted: Bool = false,
        method: String? = nil,
        attributes: String? = nil
    ) {
        self.path = path
        self.isDirectory = isDirectory
        self.size = size
        self.compressedSize = compressedSize
        self.modifiedDate = modifiedDate
        self.isEncrypted = isEncrypted
        self.method = method
        self.attributes = attributes
    }

    public var id: String { path }

    public var name: String {
        ArchiveEntry.name(for: path)
    }

    public var pathExtension: String {
        (name as NSString).pathExtension.lowercased()
    }

    public var parentPath: String? {
        guard let index = path.lastIndex(of: "/"), index > path.startIndex else { return nil }
        return String(path[..<index])
    }

    public var pathComponents: [String] {
        path.split(separator: "/").map(String.init)
    }

    public var isSymbolicLink: Bool {
        guard let attributes else { return false }
        let trimmed = attributes.trimmingCharacters(in: .whitespaces)
        let permissions = trimmed.hasPrefix("A ") ? String(trimmed.dropFirst(2)) : trimmed
        return permissions.first == "l"
    }

    public var isMetadata: Bool {
        ArchiveFilterRuleSet.isPrivacyMetadata(path)
    }

    public static func name(for path: String) -> String {
        let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
        return trimmed.split(separator: "/").last.map(String.init) ?? trimmed
    }
}

public struct ArchiveSnapshot: Sendable {
    public let url: URL
    public let format: ArchiveFormat
    public let entries: [ArchiveEntry]

    public init(url: URL, format: ArchiveFormat, entries: [ArchiveEntry]) {
        self.url = url
        self.format = format
        self.entries = entries
    }

    public var visibleEntries: [ArchiveEntry] {
        entries.filter { !$0.isMetadata }
    }

    public var fileCount: Int {
        visibleEntries.filter { !$0.isDirectory }.count
    }

    public var directoryCount: Int {
        visibleEntries.filter(\.isDirectory).count
    }

    public var uncompressedSize: UInt64 {
        visibleEntries.reduce(0) { $0 + $1.size }
    }

    public var compressedSize: UInt64? {
        let sizes = visibleEntries.compactMap(\.compressedSize)
        return sizes.isEmpty ? nil : sizes.reduce(0, +)
    }

    public var isEncrypted: Bool {
        visibleEntries.contains { $0.isEncrypted }
    }
}

public enum ArchiveError: LocalizedError, Sendable, Equatable {
    case unsupportedFormat
    case emptyArchive
    case invalidListing
    case unsafePath(String)
    case duplicatePath(String)
    case caseInsensitiveCollision(String)
    case unsupportedEntryType(String)
    case unsafeSymbolicLink(String)
    case entryLimitExceeded
    case sizeLimitExceeded
    case compressionRatioExceeded
    case insufficientDiskSpace
    case passwordRequired
    case incorrectPassword
    case corruptedArchive
    case processFailed(Int32, String)
    case cancelled
    case fileNotFound
    case collision(String)
    case sanitizationFailed(String)
    case allFilesFiltered
    case archiveTestFailed
    case unsupportedOperation(String)
    case singleStreamRequiresSingleFile(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedFormat:
            "不支持的归档格式"
        case .emptyArchive:
            "归档中没有可处理的文件"
        case .invalidListing:
            "无法解析归档目录"
        case .unsafePath(let path):
            "归档包含不安全路径：\(path)"
        case .duplicatePath(let path):
            "归档包含重复路径：\(path)"
        case .caseInsensitiveCollision(let path):
            "归档包含大小写冲突路径：\(path)"
        case .unsupportedEntryType(let path):
            "归档包含不支持的特殊文件：\(path)"
        case .unsafeSymbolicLink(let path):
            "归档包含不安全的链接：\(path)"
        case .entryLimitExceeded:
            "归档条目数量超过安全限制"
        case .sizeLimitExceeded:
            "归档解压后的大小超过安全限制"
        case .compressionRatioExceeded:
            "归档压缩比异常，已停止处理"
        case .insufficientDiskSpace:
            "目标磁盘空间不足"
        case .passwordRequired:
            "此归档需要密码"
        case .incorrectPassword:
            "密码错误"
        case .corruptedArchive:
            "归档已损坏或无法读取"
        case .processFailed(let code, let message):
            "归档引擎执行失败（\(code)）\(message)"
        case .cancelled:
            "操作已取消"
        case .fileNotFound:
            "文件不存在"
        case .collision(let name):
            "目标位置已存在：\(name)"
        case .sanitizationFailed(let message):
            "无法清理解压文件的安全属性：\(message)"
        case .allFilesFiltered:
            "所有文件都被过滤规则排除，没有可创建的内容"
        case .archiveTestFailed:
            "归档完整性测试失败"
        case .unsupportedOperation(let message):
            message
        case .singleStreamRequiresSingleFile(let name):
            "\(name) 是单流压缩格式，只能压缩一个文件。如需打包多个文件或文件夹，请改用 ZIP、TAR 或 7z。"
        }
    }
}
