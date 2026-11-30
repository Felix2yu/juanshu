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
            guard !entry.isSymbolicLink else {
                throw ArchiveError.unsupportedEntryType(entry.path)
            }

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
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .fileSizeKey])
            var info = stat()
            let fileType = url.path.withCString { path -> mode_t? in
                guard lstat(path, &info) == 0 else { return nil }
                return info.st_mode & S_IFMT
            }
            guard fileType == S_IFREG || fileType == S_IFDIR else {
                throw ArchiveError.unsupportedEntryType(url.lastPathComponent)
            }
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
