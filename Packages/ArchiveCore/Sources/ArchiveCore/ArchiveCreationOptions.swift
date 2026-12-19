import Darwin
import Foundation

public struct ArchiveFileItem: Sendable, Hashable {
    public let url: URL
    public let relativePath: String
    public let isDirectory: Bool
    public let size: UInt64
    public let modifiedDate: Date?
    public let isSymbolicLink: Bool
    public let symbolicLinkTarget: String?

    public init(
        url: URL,
        relativePath: String,
        isDirectory: Bool,
        size: UInt64,
        modifiedDate: Date?,
        isSymbolicLink: Bool = false,
        symbolicLinkTarget: String? = nil
    ) {
        self.url = url
        self.relativePath = relativePath
        self.isDirectory = isDirectory
        self.size = size
        self.modifiedDate = modifiedDate
        self.isSymbolicLink = isSymbolicLink
        self.symbolicLinkTarget = symbolicLinkTarget
    }

    public var name: String { url.lastPathComponent }
    public var pathExtension: String { url.pathExtension.lowercased() }
}

public struct ArchiveFilterRule: Identifiable, Codable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable, CaseIterable, Identifiable {
        case nameContains
        case pathContains
        case pathExtension
        case maximumSize
        case minimumSize
        case modifiedBefore
        case modifiedAfter

        public var id: String { rawValue }

        public var displayName: String {
            switch self {
            case .nameContains: "名称包含"
            case .pathContains: "路径包含"
            case .pathExtension: "扩展名"
            case .maximumSize: "大于大小"
            case .minimumSize: "小于大小"
            case .modifiedBefore: "修改早于"
            case .modifiedAfter: "修改晚于"
            }
        }

        public var usesSize: Bool { self == .maximumSize || self == .minimumSize }
        public var usesDate: Bool { self == .modifiedBefore || self == .modifiedAfter }
        public var usesText: Bool { !usesSize && !usesDate }
    }

    public var id: UUID
    public var kind: Kind
    public var value: String
    public var isEnabled: Bool

    public init(id: UUID = UUID(), kind: Kind, value: String = "", isEnabled: Bool = true) {
        self.id = id
        self.kind = kind
        self.value = value
        self.isEnabled = isEnabled
    }

    public func matches(_ item: ArchiveFileItem) -> Bool {
        guard isEnabled else { return false }
        let needle = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return false }

        switch kind {
        case .nameContains:
            return item.name.localizedCaseInsensitiveContains(needle)
        case .pathContains:
            return item.relativePath.localizedCaseInsensitiveContains(needle)
        case .pathExtension:
            let normalized = needle.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            return item.pathExtension == normalized
        case .maximumSize:
            guard let threshold = Self.bytes(from: needle) else { return false }
            return item.size > threshold
        case .minimumSize:
            guard let threshold = Self.bytes(from: needle) else { return false }
            return item.size < threshold
        case .modifiedBefore:
            guard let date = Self.date(from: needle), let modifiedDate = item.modifiedDate else { return false }
            return modifiedDate < date
        case .modifiedAfter:
            guard let date = Self.date(from: needle), let modifiedDate = item.modifiedDate else { return false }
            return modifiedDate > date
        }
    }

    private static func bytes(from value: String) -> UInt64? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let suffixes: [(String, Double)] = [("gib", 1024 * 1024 * 1024), ("mib", 1024 * 1024), ("kib", 1024), ("gb", 1_000_000_000), ("mb", 1_000_000), ("kb", 1000), ("g", 1024 * 1024 * 1024), ("m", 1024 * 1024), ("k", 1024)]
        for (suffix, multiplier) in suffixes where trimmed.hasSuffix(suffix) {
            let number = trimmed.dropLast(suffix.count).trimmingCharacters(in: .whitespaces)
            guard let parsed = Double(number), parsed.isFinite, parsed >= 0, parsed * multiplier < Double(UInt64.max) else { return nil }
            return UInt64(parsed * multiplier)
        }
        guard let parsed = Double(trimmed), parsed.isFinite, parsed >= 0, parsed < Double(UInt64.max) else { return nil }
        return UInt64(parsed)
    }

    private static func date(from value: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        if let date = formatter.date(from: value) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: value)
    }
}

public struct ArchiveFilterRuleSet: Codable, Sendable, Hashable {
    public var rules: [ArchiveFilterRule]
    public var excludeMetadata: Bool

    public init(rules: [ArchiveFilterRule] = [], excludeMetadata: Bool = true) {
        self.rules = rules
        self.excludeMetadata = excludeMetadata
    }

    public static let privacyDefaults = ArchiveFilterRuleSet()

    public func excludes(_ item: ArchiveFileItem) -> Bool {
        if excludeMetadata && Self.isPrivacyMetadata(item.relativePath) { return true }
        return rules.contains { $0.matches(item) }
    }

    public static func isPrivacyMetadata(_ relativePath: String) -> Bool {
        relativePath.split(separator: "/").contains { component in
            component == "__MACOSX" || component == ".DS_Store" || component.hasPrefix("._") ||
            component == "Thumbs.db" || component == "desktop.ini" || component == ".Spotlight-V100" ||
            component == ".Trashes" || component == ".fseventsd"
        }
    }
}

public struct ArchiveCreationManifest: Sendable {
    public let included: [ArchiveFileItem]
    public let excluded: [ArchiveFileItem]

    public init(included: [ArchiveFileItem], excluded: [ArchiveFileItem]) {
        self.included = included
        self.excluded = excluded
    }

    public var includedBytes: UInt64 { included.filter { !$0.isDirectory }.reduce(0) { $0 + $1.size } }
    public var excludedBytes: UInt64 { excluded.filter { !$0.isDirectory }.reduce(0) { $0 + $1.size } }
    public var includedFileCount: Int { included.filter { !$0.isDirectory }.count }
    public var excludedFileCount: Int { excluded.filter { !$0.isDirectory }.count }
}

public enum ArchiveCreationEnumerator {
    public static func enumerate(
        inputURLs: [URL],
        rules: ArchiveFilterRuleSet,
        ignoredURLs: [URL] = [],
        limits: SecurityLimits = .default
    ) throws -> ArchiveCreationManifest {
        let fileManager = FileManager.default
        var included: [ArchiveFileItem] = []
        var excluded: [ArchiveFileItem] = []
        var seenPaths = Set<String>()
        let ignored = ignoredURLs.map { $0.standardizedFileURL.resolvingSymlinksInPath() }

        func isIgnored(_ url: URL) -> Bool {
            let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
            return ignored.contains { candidate in
                resolved == candidate || resolved.path.hasPrefix(candidate.path + "/")
            }
        }

        func add(_ url: URL, relativePath: String, inheritedExclusion: Bool) throws {
            try Task.checkCancellation()
            if isIgnored(url) { return }
            let values = try url.resourceValues(forKeys: [
                .isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey,
                .fileSizeKey, .contentModificationDateKey
            ])
            let isSymbolicLink = values.isSymbolicLink == true
            var linkTarget: String?
            if isSymbolicLink {
                // 只打包相对且不越出归档根的链接；绝对路径和向上一级逃逸的链接会拒绝整次创建。
                let target = try FileManager.default.destinationOfSymbolicLink(atPath: url.path)
                let parent = relativePath.split(separator: "/").dropLast().map(String.init)
                try ArchivePathValidator.validateSymbolicLinkTarget(
                    target,
                    relativeToParent: parent,
                    path: relativePath
                )
                linkTarget = target
            }
            let item = ArchiveFileItem(
                url: url,
                relativePath: relativePath,
                isDirectory: values.isDirectory == true,
                size: UInt64(max(0, values.fileSize ?? 0)),
                modifiedDate: values.contentModificationDate,
                isSymbolicLink: isSymbolicLink,
                symbolicLinkTarget: linkTarget
            )
            let isExcluded = inheritedExclusion || rules.excludes(item)
            if isExcluded {
                excluded.append(item)
                guard values.isDirectory == true else { return }
                let childNames = try Self.contentsOfDirectoryIncludingAppleDouble(at: url)
                for childName in childNames.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
                    try add(url.appendingPathComponent(childName), relativePath: relativePath + "/" + childName, inheritedExclusion: true)
                }
                return
            }

            let folded = relativePath.precomposedStringWithCanonicalMapping.lowercased()
            guard seenPaths.insert(folded).inserted else {
                throw ArchiveError.caseInsensitiveCollision(relativePath)
            }
            included.append(item)

            guard values.isDirectory == true else { return }
            guard included.count <= limits.maximumEntryCount else { throw ArchiveError.entryLimitExceeded }
            let childNames = try Self.contentsOfDirectoryIncludingAppleDouble(at: url)
            for childName in childNames.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
                try add(url.appendingPathComponent(childName), relativePath: relativePath + "/" + childName, inheritedExclusion: false)
            }
        }

        for input in inputURLs {
            let standardized = input.standardizedFileURL
            guard fileManager.fileExists(atPath: standardized.path) else { throw ArchiveError.fileNotFound }
            try add(standardized, relativePath: standardized.lastPathComponent, inheritedExclusion: false)
        }

        guard included.count <= limits.maximumEntryCount else { throw ArchiveError.entryLimitExceeded }
        let total = included.filter { !$0.isDirectory }.reduce(UInt64(0)) { $0 + $1.size }
        guard total <= limits.maximumUncompressedSize else { throw ArchiveError.sizeLimitExceeded }
        return ArchiveCreationManifest(
            included: included.sorted { $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending },
            excluded: excluded.sorted { $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending }
        )
    }

    private static func contentsOfDirectoryIncludingAppleDouble(at url: URL) throws -> [String] {
        guard let directory = opendir(url.path) else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { closedir(directory) }
        var names: [String] = []
        while let entry = readdir(directory) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: 1024) { String(cString: $0) }
            }
            if name != "." && name != ".." { names.append(name) }
        }
        return names
    }
}
