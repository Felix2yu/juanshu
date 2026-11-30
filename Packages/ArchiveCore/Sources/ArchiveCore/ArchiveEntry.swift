import Foundation

public enum ArchiveFormat: String, Codable, Sendable, CaseIterable, Identifiable {
    case zip
    case tar
    case sevenZip
    case rar

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .zip: "ZIP"
        case .tar: "TAR"
        case .sevenZip: "7z"
        case .rar: "RAR"
        }
    }

    public var fileExtension: String {
        switch self {
        case .zip: "zip"
        case .tar: "tar"
        case .sevenZip: "7z"
        case .rar: "rar"
        }
    }

    public static func detect(from url: URL) -> ArchiveFormat? {
        let path = url.path.lowercased()
        if path.hasSuffix(".tar.gz") || path.hasSuffix(".tgz") || path.hasSuffix(".tar.bz2") || path.hasSuffix(".tbz2") || path.hasSuffix(".tar.xz") || path.hasSuffix(".txz") {
            return .tar
        }
        return allCases.first { path.hasSuffix(".\($0.fileExtension)") }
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
            "首版不支持归档中的链接或特殊文件：\(path)"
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
        }
    }
}
