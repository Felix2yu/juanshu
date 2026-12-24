import Foundation

/// 分卷归档集合的描述。支持从任意一卷定位整组，并报告缺失的卷。
public struct ArchiveVolumeSet: Sendable, Equatable {
    /// 用户选择的原始路径。
    public let entryURL: URL
    /// 应当交给 7zz 打开的首卷/主卷路径。
    public let archiveURL: URL
    /// 归档格式。
    public let format: ArchiveFormat
    /// 已存在的卷，按编号顺序排列（主卷在前）。
    public let volumes: [URL]
    /// 在已有卷编号范围内缺失的卷文件名。
    public let missingVolumes: [String]
    /// 是否确实属于分卷集合。
    public let isVolumeSet: Bool

    public var isComplete: Bool { missingVolumes.isEmpty }

    public init(
        entryURL: URL,
        archiveURL: URL,
        format: ArchiveFormat,
        volumes: [URL],
        missingVolumes: [String],
        isVolumeSet: Bool
    ) {
        self.entryURL = entryURL
        self.archiveURL = archiveURL
        self.format = format
        self.volumes = volumes
        self.missingVolumes = missingVolumes
        self.isVolumeSet = isVolumeSet
    }

    /// 从任意一卷（或主卷）解析出整组卷信息；非分卷返回 nil。
    public static func detect(for url: URL) -> ArchiveVolumeSet? {
        let directory = url.deletingLastPathComponent()
        let lower = url.lastPathComponent.lowercased()
        guard let pattern = parsePattern(lower) else { return nil }

        let format: ArchiveFormat
        switch pattern {
        case .numbered(let ext, _, _):
            format = ArchiveFormat.detectFromExtensionHint(ext) ?? .sevenZip
        case .zipOldStyle:
            format = .zip
        case .rarOldStyle:
            format = .rar
        }

        let mainURL = directory.appendingPathComponent(pattern.mainName)
        let contents = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        let lowerContents = Set(contents.map { $0.lowercased() })
        let prefix = pattern.volumePrefix

        var known: [(Int, URL)] = []
        let mainIndex = pattern.isNumbered ? 1 : 0
        if lowerContents.contains(mainURL.lastPathComponent.lowercased()) {
            known.append((mainIndex, mainURL))
        }
        for file in contents {
            guard let index = pattern.volumeIndex(of: file.lowercased(), prefix: prefix) else { continue }
            known.append((index, directory.appendingPathComponent(file)))
        }
        let unique = Dictionary(known, uniquingKeysWith: { first, _ in first })
        let sorted = unique.keys.sorted().map { unique[$0]! }
        guard !sorted.isEmpty else { return nil }

        let maxIndex = unique.keys.max() ?? mainIndex
        var missingSet = Set<String>()
        if !lowerContents.contains(mainURL.lastPathComponent.lowercased()) {
            missingSet.insert(mainURL.lastPathComponent)
        }
        // 只有存在更高编号的卷时，才检查中间是否跳号；单个 .001 也是合法的单卷包。
        let firstAdditionalIndex = pattern.isNumbered ? 2 : 1
        if maxIndex >= firstAdditionalIndex {
            for index in firstAdditionalIndex...maxIndex {
                let expected = pattern.nameForIndex(index)
                if !lowerContents.contains(expected.lowercased()) {
                    missingSet.insert(expected)
                }
            }
        }
        let missing = missingSet.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return ArchiveVolumeSet(
            entryURL: url,
            archiveURL: mainURL,
            format: format,
            volumes: sorted,
            missingVolumes: missing,
            isVolumeSet: sorted.count > 1 || pattern.isNumbered
        )
    }

    /// 把任意分卷路径归一到首卷/主卷；非分卷返回原路径。
    public static func canonicalURL(for url: URL) -> URL {
        detect(for: url)?.archiveURL ?? url
    }

    private enum Pattern {
        case numbered(ext: String, stem: String, digits: Int)
        case zipOldStyle(stem: String)
        case rarOldStyle(stem: String)

        var isNumbered: Bool {
            if case .numbered = self { return true }
            return false
        }

        var mainName: String {
            switch self {
            case .numbered(let ext, let stem, let digits):
                String(format: "%@.%@.%0\(digits)d", stem, ext, 1)
            case .zipOldStyle(let stem): "\(stem).zip"
            case .rarOldStyle(let stem): "\(stem).rar"
            }
        }

        var volumePrefix: String {
            switch self {
            case .numbered(let ext, let stem, _): "\(stem).\(ext)."
            case .zipOldStyle(let stem): "\(stem).z"
            case .rarOldStyle(let stem): "\(stem).r"
            }
        }

        func nameForIndex(_ index: Int) -> String {
            switch self {
            case .numbered(let ext, let stem, let digits):
                String(format: "%@.%@.%0\(digits)d", stem, ext, index)
            case .zipOldStyle(let stem):
                String(format: "%@.z%02d", stem, index)
            case .rarOldStyle(let stem):
                String(format: "%@.r%02d", stem, index)
            }
        }

        func volumeIndex(of fileName: String, prefix: String) -> Int? {
            guard fileName.hasPrefix(prefix) else { return nil }
            let suffix = String(fileName.dropFirst(prefix.count))
            switch self {
            case .numbered:
                guard suffix.count == 3, suffix.allSatisfy(\.isNumber), let value = Int(suffix), value > 0 else { return nil }
                return value
            case .zipOldStyle, .rarOldStyle:
                guard suffix.count == 2, suffix.allSatisfy(\.isNumber), let value = Int(suffix), value >= 1 else { return nil }
                return value
            }
        }
    }

    private static func parsePattern(_ lowerName: String) -> Pattern? {
        // 编号分卷：archive.7z.001 / archive.zip.001 / archive.tar.002
        let parts = lowerName.split(separator: ".")
        if parts.count >= 3 {
            let last = String(parts.last!)
            if last.count == 3, last.allSatisfy(\.isNumber), let index = Int(last), index > 0 {
                let ext = String(parts[parts.count - 2])
                let stem = parts.dropLast(2).joined(separator: ".")
                if ArchiveFormat.detectFromExtensionHint(ext) != nil, !stem.isEmpty {
                    return .numbered(ext: ext, stem: stem, digits: last.count)
                }
            }
        }
        // 旧式 ZIP 分卷：archive.z01 / archive.z02
        if lowerName.count > 4, lowerName.suffix(2).allSatisfy(\.isNumber), lowerName.dropLast(3).hasSuffix(".z") {
            let stem = String(lowerName.dropLast(4))
            guard !stem.isEmpty else { return nil }
            return .zipOldStyle(stem: stem)
        }
        // RAR 分卷：archive.r00 / archive.r01
        if lowerName.count > 4, lowerName.suffix(2).allSatisfy(\.isNumber), lowerName.dropLast(3).hasSuffix(".r") {
            let stem = String(lowerName.dropLast(4))
            guard !stem.isEmpty else { return nil }
            return .rarOldStyle(stem: stem)
        }
        // 主卷本身：archive.zip 且同目录存在 .z01，或 archive.rar 且存在 .r00
        if lowerName.hasSuffix(".zip") {
            return .zipOldStyle(stem: String(lowerName.dropLast(4)))
        }
        if lowerName.hasSuffix(".rar") {
            return .rarOldStyle(stem: String(lowerName.dropLast(4)))
        }
        return nil
    }
}
