import CryptoKit
import Foundation
import ArchiveCore

// MARK: - 归档内全文检索

public struct ArchiveGrepMatch: Sendable, Hashable {
    public let entryPath: String
    public let lineNumber: Int
    public let line: String

    public init(entryPath: String, lineNumber: Int, line: String) {
        self.entryPath = entryPath
        self.lineNumber = lineNumber
        self.line = line
    }
}

public struct ArchiveGrepOptions: Sendable, Hashable {
    public var pattern: String
    public var isRegularExpression: Bool
    public var isCaseSensitive: Bool
    public var maxMatches: Int
    public var maxScannedBytes: UInt64
    public var maxEntrySize: UInt64
    /// 为空时使用内置文本扩展名集合；传 ["*"] 扫描全部条目。
    public var includedExtensions: [String]

    public init(
        pattern: String,
        isRegularExpression: Bool = false,
        isCaseSensitive: Bool = false,
        maxMatches: Int = 500,
        maxScannedBytes: UInt64 = 16 * 1024 * 1024,
        maxEntrySize: UInt64 = 4 * 1024 * 1024,
        includedExtensions: [String] = []
    ) {
        self.pattern = pattern
        self.isRegularExpression = isRegularExpression
        self.isCaseSensitive = isCaseSensitive
        self.maxMatches = maxMatches
        self.maxScannedBytes = maxScannedBytes
        self.maxEntrySize = maxEntrySize
        self.includedExtensions = includedExtensions
    }
}

public struct ArchiveGrepResult: Sendable {
    public let matches: [ArchiveGrepMatch]
    public let scannedEntries: Int
    public let truncated: Bool

    public init(matches: [ArchiveGrepMatch], scannedEntries: Int, truncated: Bool) {
        self.matches = matches
        self.scannedEntries = scannedEntries
        self.truncated = truncated
    }
}

// MARK: - 条目级哈希清单与跨包差异

public struct ArchiveEntryDigest: Sendable, Hashable {
    public let path: String
    public let size: UInt64
    public let crc32: String?
    public let sha256: String?

    public init(path: String, size: UInt64, crc32: String? = nil, sha256: String? = nil) {
        self.path = path
        self.size = size
        self.crc32 = crc32
        self.sha256 = sha256
    }
}

public struct ArchiveDiffEntry: Sendable, Hashable {
    public enum Change: String, Sendable, Hashable {
        case added, removed, modified, unchanged
    }

    public let path: String
    public let change: Change
    public let leftSize: UInt64?
    public let rightSize: UInt64?

    public init(path: String, change: Change, leftSize: UInt64?, rightSize: UInt64?) {
        self.path = path
        self.change = change
        self.leftSize = leftSize
        self.rightSize = rightSize
    }
}

public struct ArchiveDiffResult: Sendable {
    public let entries: [ArchiveDiffEntry]
    public let addedCount: Int
    public let removedCount: Int
    public let modifiedCount: Int
    public let unchangedCount: Int

    public init(entries: [ArchiveDiffEntry]) {
        self.entries = entries
        self.addedCount = entries.count { $0.change == .added }
        self.removedCount = entries.count { $0.change == .removed }
        self.modifiedCount = entries.count { $0.change == .modified }
        self.unchangedCount = entries.count { $0.change == .unchanged }
    }
}

public struct ArchiveConversionResult: Sendable {
    public let sourceURL: URL
    public let outputURLs: [URL]
    public let format: ArchiveFormat
    public let entryCount: Int

    public init(sourceURL: URL, outputURLs: [URL], format: ArchiveFormat, entryCount: Int) {
        self.sourceURL = sourceURL
        self.outputURLs = outputURLs
        self.format = format
        self.entryCount = entryCount
    }
}

// MARK: - SevenZipEngine 分析能力

extension SevenZipEngine {
    /// 逐条流式读取归档内文本文件并搜索关键词或正则。
    public func grep(
        at url: URL,
        password: String?,
        entries: [ArchiveEntry]? = nil,
        options: ArchiveGrepOptions,
        onProgress: ArchiveProgressHandler? = nil
    ) async throws -> ArchiveGrepResult {
        guard !options.pattern.isEmpty else {
            throw ArchiveError.unsupportedOperation("搜索关键词不能为空")
        }
        let resolvedURL = try Self.resolveVolumeSet(for: url)
        let regex: NSRegularExpression? = options.isRegularExpression
            ? try NSRegularExpression(pattern: options.pattern, options: options.isCaseSensitive ? [] : [.caseInsensitive])
            : nil
        let listedEntries: [ArchiveEntry]
        if let entries { listedEntries = entries }
        else { listedEntries = try await listArchive(at: resolvedURL, password: password) }
        let candidateEntries = listedEntries
            .filter { !$0.isDirectory && !$0.isMetadata && !$0.isSymbolicLink }
        let total = max(1, candidateEntries.count)
        var matches: [ArchiveGrepMatch] = []
        var scannedEntries = 0
        var scannedBytes: UInt64 = 0
        var truncated = false

        for (index, entry) in candidateEntries.enumerated() {
            try Task.checkCancellation()
            guard Self.isTextCandidate(entry, includedExtensions: options.includedExtensions) else { continue }
            guard entry.size <= options.maxEntrySize, scannedBytes + entry.size <= options.maxScannedBytes else {
                truncated = true
                continue
            }
            let data = try await readEntryData(
                entry,
                from: resolvedURL,
                password: password,
                maximumSize: min(options.maxEntrySize, options.maxScannedBytes - scannedBytes)
            )
            scannedBytes += UInt64(data.count)
            scannedEntries += 1
            let text = String(decoding: data, as: UTF8.self)
            for (lineIndex, line) in text.components(separatedBy: .newlines).enumerated() {
                let found: Bool
                if let regex {
                    let range = NSRange(line.startIndex..<line.endIndex, in: line)
                    found = regex.firstMatch(in: line, options: [], range: range) != nil
                } else {
                    found = line.range(
                        of: options.pattern,
                        options: options.isCaseSensitive ? [] : [.caseInsensitive]
                    ) != nil
                }
                guard found else { continue }
                let cleanLine = line.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
                matches.append(ArchiveGrepMatch(entryPath: entry.path, lineNumber: lineIndex + 1, line: cleanLine))
                if matches.count >= options.maxMatches {
                    truncated = true
                    break
                }
            }
            onProgress?(ArchiveProgress(fractionCompleted: Double(index + 1) / Double(total)))
            if truncated { break }
        }
        onProgress?(ArchiveProgress(fractionCompleted: 1))
        return ArchiveGrepResult(matches: matches, scannedEntries: scannedEntries, truncated: truncated)
    }

    /// 条目级哈希清单：CRC32 直接取自列表，SHA-256 按需读取。
    /// 用有界并发进程池（最多 4 个 7zz 子进程）替代逐条串行启动，避免大归档条目多时卡顿，
    /// 同时避免一次拉起过量子进程；结果仍按归档条目顺序返回。
    public func entryDigests(
        at url: URL,
        password: String?,
        entries: [ArchiveEntry]? = nil,
        includeSHA256: Bool = true,
        maximumEntrySize: UInt64 = 256 * 1024 * 1024,
        onProgress: ArchiveProgressHandler? = nil
    ) async throws -> [ArchiveEntryDigest] {
        let resolvedURL = try Self.resolveVolumeSet(for: url)
        let listing: [ArchiveEntry]
        if let entries { listing = entries }
        else { listing = try await listArchive(at: resolvedURL, password: password) }
        let files = listing.filter { !$0.isDirectory && !$0.isMetadata && !$0.isSymbolicLink }
        guard !files.isEmpty else { return [] }

        let maxConcurrent = 4
        var digests = [ArchiveEntryDigest?](repeating: nil, count: files.count)
        var nextIndex = 0
        var completed = 0
        let total = files.count

        try await withThrowingTaskGroup(of: (Int, ArchiveEntryDigest).self) { group in
            let seeded = min(maxConcurrent, total)
            while nextIndex < seeded {
                let index = nextIndex
                let entry = files[index]
                group.addTask {
                    var sha256: String?
                    if includeSHA256, entry.size <= maximumEntrySize {
                        let data = try await self.readEntryData(
                            entry, from: resolvedURL, password: password, maximumSize: maximumEntrySize
                        )
                        sha256 = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                    }
                    return (index, ArchiveEntryDigest(
                        path: entry.path, size: entry.size, crc32: entry.crc32, sha256: sha256
                    ))
                }
                nextIndex += 1
            }
            while let (index, digest) = try await group.next() {
                digests[index] = digest
                completed += 1
                onProgress?(ArchiveProgress(fractionCompleted: Double(completed) / Double(max(1, total))))
                if nextIndex < total {
                    let next = nextIndex
                    let entry = files[next]
                    group.addTask {
                        var sha256: String?
                        if includeSHA256, entry.size <= maximumEntrySize {
                            let data = try await self.readEntryData(
                                entry, from: resolvedURL, password: password, maximumSize: maximumEntrySize
                            )
                            sha256 = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                        }
                        return (next, ArchiveEntryDigest(
                            path: entry.path, size: entry.size, crc32: entry.crc32, sha256: sha256
                        ))
                    }
                    nextIndex += 1
                }
            }
        }
        return digests.compactMap { $0 }
    }

    /// 比较两个归档的条目差异；CRC32 不可用（缺失或 AE-2 加密 ZIP 常见全零）时回退到内容比较。
    public func diffArchives(
        left leftURL: URL,
        right rightURL: URL,
        leftPassword: String? = nil,
        rightPassword: String? = nil,
        verifyContent: Bool = true,
        onProgress: ArchiveProgressHandler? = nil
    ) async throws -> ArchiveDiffResult {
        let leftResolved = try Self.resolveVolumeSet(for: leftURL)
        let rightResolved = try Self.resolveVolumeSet(for: rightURL)
        let leftEntries = try await listArchive(at: leftResolved, password: leftPassword)
            .filter { !$0.isDirectory && !$0.isMetadata }
        let rightEntries = try await listArchive(at: rightResolved, password: rightPassword)
            .filter { !$0.isDirectory && !$0.isMetadata }
        let leftMap = Dictionary(uniqueKeysWithValues: leftEntries.map { ($0.path, $0) })
        let rightMap = Dictionary(uniqueKeysWithValues: rightEntries.map { ($0.path, $0) })
        let allPaths = Set(leftMap.keys).union(rightMap.keys).sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }

        var results: [ArchiveDiffEntry] = []
        results.reserveCapacity(allPaths.count)
        for (index, path) in allPaths.enumerated() {
            try Task.checkCancellation()
            let left = leftMap[path]
            let right = rightMap[path]
            let change: ArchiveDiffEntry.Change
            switch (left, right) {
            case (nil, _):
                change = .added
            case (_?, nil):
                change = .removed
            case (let l?, let r?):
                if l.size != r.size {
                    change = .modified
                } else if ArchiveChecksum.isUsableCRC32(l.crc32),
                          ArchiveChecksum.isUsableCRC32(r.crc32) {
                    change = l.crc32!.uppercased() == r.crc32!.uppercased() ? .unchanged : .modified
                } else if verifyContent {
                    // AE-2 加密 ZIP 的 CRC 为 00000000，必须解密后逐字节比较，否则同大小不同内容会被误判为未变。
                    let limit = max(UInt64(64 * 1024 * 1024), l.size)
                    guard limit <= 512 * 1024 * 1024 else {
                        throw ArchiveError.unsupportedOperation("文件过大且缺少可用 CRC，无法逐字节比较：\(path)")
                    }
                    let lData = try await readEntryData(l, from: leftResolved, password: leftPassword, maximumSize: limit)
                    let rData = try await readEntryData(r, from: rightResolved, password: rightPassword, maximumSize: limit)
                    change = lData == rData ? .unchanged : .modified
                } else {
                    change = .unchanged
                }
            }
            results.append(ArchiveDiffEntry(path: path, change: change, leftSize: left?.size, rightSize: right?.size))
            onProgress?(ArchiveProgress(fractionCompleted: Double(index + 1) / Double(max(1, allPaths.count))))
        }
        return ArchiveDiffResult(entries: results)
    }

    /// 将可读归档转换为另一种可创建格式：先安全解压到临时目录，再原子创建目标归档。
    public func convertArchive(
        at sourceURL: URL,
        to format: ArchiveFormat,
        outputURL: URL,
        password: String? = nil,
        creationOptions: ArchiveCreationOptions = .default,
        onProgress: ArchiveProgressHandler? = nil
    ) async throws -> ArchiveConversionResult {
        guard format.isCreatable else { throw ArchiveError.unsupportedFormat }
        let resolvedSource = try Self.resolveVolumeSet(for: sourceURL)
        let sourceValues = try? resolvedSource.resourceValues(forKeys: [.isRegularFileKey])
        guard sourceValues?.isRegularFile == true else { throw ArchiveError.fileNotFound }
        guard sourceURL.standardizedFileURL != outputURL.standardizedFileURL else {
            throw ArchiveError.collision(outputURL.lastPathComponent)
        }
        let entries = try await listArchive(at: resolvedSource, password: password)
        let outputDirectory = outputURL.standardizedFileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

        let stagingRoot = outputDirectory.appendingPathComponent(
            ".JuanshuConvert-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString)",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stagingRoot) }

        let extracted = try await ArchiveExtractor(engine: self).extract(
            archiveURL: resolvedSource,
            entries: entries,
            password: password,
            destinationDirectory: stagingRoot,
            options: .default,
            onProgress: onProgress
        )
        let fileManager = FileManager.default
        let isSingleFile = try extracted.finalURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
        let children: [URL]
        if isSingleFile {
            children = [extracted.finalURL]
        } else {
            children = try fileManager.contentsOfDirectory(at: extracted.finalURL, includingPropertiesForKeys: nil)
                .filter { !$0.lastPathComponent.hasPrefix(".") }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        }
        guard !children.isEmpty else { throw ArchiveError.emptyArchive }

        let inputs: [URL]
        if isSingleFile || children.count == 1 {
            inputs = children
        } else {
            // 多顶层项时直接把解压根目录作为输入，保持完整目录结构。
            inputs = [extracted.finalURL]
        }
        let created = try await createArchive(
            format: format,
            inputURLs: inputs,
            outputURL: outputURL,
            options: creationOptions,
            onProgress: onProgress
        )
        return ArchiveConversionResult(
            sourceURL: sourceURL,
            outputURLs: created.outputURLs,
            format: format,
            entryCount: entries.filter { !$0.isDirectory && !$0.isMetadata }.count
        )
    }

    /// 将单个条目流式读到内存，附带上限保护。
    private func readEntryData(
        _ entry: ArchiveEntry,
        from archiveURL: URL,
        password: String?,
        maximumSize: UInt64
    ) async throws -> Data {
        let collector = EntryDataCollector(maximumSize: maximumSize)
        if StreamFilterEngine.context(for: archiveURL) != nil {
            let target = FileManager.default.temporaryDirectory
                .appendingPathComponent("juanshu-entry-\(UUID().uuidString)", isDirectory: false)
            defer { try? FileManager.default.removeItem(at: target) }
            try await filterEngine.extractEntry(
                entry, from: archiveURL, password: password, to: target, maximumSize: maximumSize
            )
            return try Data(contentsOf: target)
        }
        if ArchiveFormat.isCompoundTar(at: archiveURL) {
            let pipeline = try await runCompoundTar(
                at: archiveURL,
                innerArguments: ["x", "-so", "-spd", "-si", "-ttar", "--", entry.enginePath]
            ) { collector.append($0) }
            try Task.checkCancellation()
            let data = try collector.finish()
            guard pipeline.exitCode == 0 else { throw Self.mapFailure(Self.failureResult(pipeline)) }
            return data
        }
        let result = try await processRunner.run(
            executableURL: executableURL,
            arguments: ["x", "-so", "-spd", "--", archiveURL.path, entry.enginePath],
            standardInput: Self.passwordInput(password),
            captureStandardOutput: false,
            onStandardOutput: { collector.append($0) }
        )
        try Task.checkCancellation()
        let data = try collector.finish()
        guard result.exitCode == 0 else { throw Self.mapFailure(result) }
        return data
    }

    private static func isTextCandidate(_ entry: ArchiveEntry, includedExtensions: [String]) -> Bool {
        if includedExtensions.contains("*") { return true }
        if !includedExtensions.isEmpty {
            return includedExtensions.contains(entry.pathExtension.lowercased())
        }
        if entry.pathExtension.isEmpty { return false }
        return ArchiveGrepOptions.defaultTextExtensions.contains(entry.pathExtension)
    }
}

private final class EntryDataCollector: @unchecked Sendable {
    private let lock = NSLock()
    private let maximumSize: UInt64
    private var data = Data()
    private var exceeded = false

    init(maximumSize: UInt64) { self.maximumSize = maximumSize }

    func append(_ chunk: Data) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !exceeded else { return false }
        guard UInt64(chunk.count) <= maximumSize - UInt64(data.count) else {
            exceeded = true
            return false
        }
        data.append(chunk)
        return true
    }

    func finish() throws -> Data {
        lock.lock()
        defer { lock.unlock() }
        if exceeded { throw ArchiveError.sizeLimitExceeded }
        return data
    }
}

public extension ArchiveGrepOptions {
    static let defaultTextExtensions: Set<String> = [
        "txt", "md", "markdown", "text", "log", "csv", "tsv", "json", "jsonl",
        "xml", "plist", "yaml", "yml", "toml", "ini", "conf", "cfg", "properties",
        "html", "htm", "css", "scss", "js", "mjs", "cjs", "ts", "tsx", "jsx",
        "swift", "m", "mm", "h", "c", "cc", "cpp", "hpp", "java", "kt", "go",
        "rs", "py", "rb", "php", "sh", "bash", "zsh", "sql", "gradle", "cmake",
        "dockerfile", "gitignore", "editorconfig", "env", "rtf"
    ]
}
