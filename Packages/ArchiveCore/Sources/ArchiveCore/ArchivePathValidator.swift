import Darwin
import Foundation

public enum ArchivePathValidator {
    public static let defaultLimits = SecurityLimits()

    public static func validate(_ entries: [ArchiveEntry], limits: SecurityLimits = .default) throws {
        let visibleEntries = entries.filter { !$0.isMetadata }
        guard !visibleEntries.isEmpty else { throw ArchiveError.emptyArchive }
        guard visibleEntries.count <= limits.maximumEntryCount else { throw ArchiveError.entryLimitExceeded }

        var foldedPaths = Set<String>()
        var totalSize: UInt64 = 0

        for entry in visibleEntries {
            let components = entry.pathComponents
            guard !entry.path.hasPrefix("/"), !entry.path.contains("\\"), !entry.path.contains("\0"), !entry.path.contains("//") else {
                throw ArchiveError.unsafePath(entry.path)
            }
            guard !components.isEmpty, components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
                throw ArchiveError.unsafePath(entry.path)
            }
            guard !entry.path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
                throw ArchiveError.unsafePath(entry.path)
            }
            // 7zz 的 -slt 列表只给出 `lrwxr-xr-x`，不含链接目标；目标在解压后的目录树里校验。

            let folded = entry.path.precomposedStringWithCanonicalMapping.lowercased()
            guard foldedPaths.insert(folded).inserted else {
                throw ArchiveError.caseInsensitiveCollision(entry.path)
            }

            totalSize = try adding(totalSize, entry.size, limit: limits.maximumUncompressedSize)
            if let compressed = entry.compressedSize, compressed > 0 {
                let ratio = Double(entry.size) / Double(compressed)
                guard ratio <= limits.maximumCompressionRatio else {
                    throw ArchiveError.compressionRatioExceeded
                }
            }
        }
    }

    /// 校验链接目标：必须是相对路径，且规范化后仍落在归档根内。
    /// `parentComponents` 是链接所在目录相对于归档根的路径分量，`path` 用于报错。
    public static func validateSymbolicLinkTarget(
        _ target: String,
        relativeToParent parentComponents: [String],
        path: String
    ) throws {
        guard !target.isEmpty, !target.hasPrefix("/"), !target.contains("\\"),
              !target.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw ArchiveError.unsafeSymbolicLink(path)
        }
        var components = parentComponents
        for part in target.split(separator: "/", omittingEmptySubsequences: false) {
            if part.isEmpty || part == "." { continue }
            if part == ".." {
                guard !components.isEmpty else { throw ArchiveError.unsafeSymbolicLink(path) }
                components.removeLast()
            } else {
                components.append(String(part))
            }
        }
        guard !components.isEmpty else { throw ArchiveError.unsafeSymbolicLink(path) }
    }

    /// 规范化展示路径：Windows 工具生成的 ZIP 可能使用反斜杠分隔，部分 TAR 条目带 `./` 前缀。
    /// 仅做展示层归一（`\` → `/`、去掉 `.` 分量与重复斜杠），不折叠 `..`、不剥离前导 `/`，
    /// 非法路径仍交给 `validate` 拒绝。传回 7zz 的原始路径由 `ArchiveEntry.rawPath` 保留。
    public static func normalizedDisplayPath(_ path: String) -> String {
        guard !path.isEmpty else { return path }
        let replaced = path.replacingOccurrences(of: "\\", with: "/")
        let isAbsolute = replaced.hasPrefix("/")
        let parts = replaced
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)
            .filter { $0 != "." }
        guard !parts.isEmpty else { return path }
        let joined = parts.joined(separator: "/")
        return isAbsolute ? "/" + joined : joined
    }

    /// 规范化用户在删除/重命名/添加时传入的归档内路径：去掉 `./` 与重复斜杠，
    /// 但绝不把 `..` 折叠成合法路径，避免把修改命令变成路径穿越。
    public static func normalizedArchivePath(_ path: String) throws -> String {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\"), !path.contains("\0"),
              !path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw ArchiveError.unsafePath(path)
        }
        var components: [String] = []
        for part in path.split(separator: "/", omittingEmptySubsequences: false) {
            if part.isEmpty || part == "." { continue }
            guard part != ".." else { throw ArchiveError.unsafePath(path) }
            components.append(String(part))
        }
        guard !components.isEmpty else { throw ArchiveError.unsafePath(path) }
        let normalized = components.joined(separator: "/")
        try validate([ArchiveEntry(path: normalized, isDirectory: false, size: 0)])
        return normalized
    }

    public static func validateExtractedTree(at root: URL, limits: SecurityLimits = .default) throws {
        var enumerationError: (any Error)?
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .fileSizeKey],
            options: [],
            errorHandler: { _, error in
                enumerationError = error
                return false
            }
        ) else {
            throw ArchiveError.corruptedArchive
        }

        var count = 0
        var totalSize: UInt64 = 0
        var fileIDs = Set<String>()
        for case let url as URL in enumerator {
            count += 1
            guard count <= limits.maximumEntryCount else { throw ArchiveError.entryLimitExceeded }
            var info = stat()
            let fileType = url.path.withCString { path -> mode_t? in
                guard lstat(path, &info) == 0 else { return nil }
                return info.st_mode & S_IFMT
            }
            if fileType == S_IFLNK {
                // 解压过程中目标可能还没落地，用目标字符串做词法校验，避免误判未完成链接。
                let relativePath = Self.relativePath(of: url, under: root)
                let parent = relativePath.split(separator: "/").dropLast().map(String.init)
                let target = try FileManager.default.destinationOfSymbolicLink(atPath: url.path)
                try Self.validateSymbolicLinkTarget(target, relativeToParent: parent, path: url.lastPathComponent)
                continue
            }
            guard fileType == S_IFREG || fileType == S_IFDIR else {
                throw ArchiveError.unsupportedEntryType(url.lastPathComponent)
            }
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .fileSizeKey])
            if fileType == S_IFDIR {
                guard info.st_mode & 0o500 == 0o500 else { throw ArchiveError.corruptedArchive }
            }
            if fileType == S_IFREG {
                guard info.st_nlink == 1 else { throw ArchiveError.unsupportedEntryType(url.lastPathComponent) }
                let fileID = "\(info.st_dev):\(info.st_ino)"
                guard fileIDs.insert(fileID).inserted else { throw ArchiveError.unsupportedEntryType(url.lastPathComponent) }
                totalSize = try adding(totalSize, UInt64(values.fileSize ?? 0), limit: limits.maximumUncompressedSize)
            }
        }
        if let enumerationError { throw enumerationError }
    }

    /// 枚举器可能返回 `/private/var/...` 而传入的根是 `/var/...`，两种前缀都要能算出归档内相对路径。
    private static func relativePath(of url: URL, under root: URL) -> String {
        let rootParts = root.pathComponents.filter { $0 != "/" }
        let urlParts = url.pathComponents.filter { $0 != "/" }
        for prefix in [rootParts, ["private"] + rootParts] where urlParts.starts(with: prefix) {
            return urlParts.dropFirst(prefix.count).joined(separator: "/")
        }
        return url.lastPathComponent
    }

    private static func adding(_ lhs: UInt64, _ rhs: UInt64, limit: UInt64) throws -> UInt64 {
        let result = lhs.addingReportingOverflow(rhs)
        guard !result.overflow, result.partialValue <= limit else { throw ArchiveError.sizeLimitExceeded }
        return result.partialValue
    }
}

public struct SecurityLimits: Sendable {
    public let maximumEntryCount: Int
    public let maximumUncompressedSize: UInt64
    public let maximumCompressionRatio: Double

    public init(
        maximumEntryCount: Int = 100_000,
        maximumUncompressedSize: UInt64 = 20 * 1024 * 1024 * 1024,
        maximumCompressionRatio: Double = 200
    ) {
        self.maximumEntryCount = maximumEntryCount
        self.maximumUncompressedSize = maximumUncompressedSize
        self.maximumCompressionRatio = maximumCompressionRatio
    }

    public static let `default` = SecurityLimits()
}
