import Darwin
import Foundation
import ArchiveCore
import ArchiveEngine

/// Shared, UI-independent operations for App Intents and the command-line tool.
enum JuanshuAutomationSupport {
    static func fileURL(_ value: String, label: String = "路径") throws -> URL {
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !value.utf8.contains(0) else {
            throw ArchiveError.unsupportedOperation("\(label)不能为空或包含空字符")
        }
        let expanded = (value as NSString).expandingTildeInPath
        let url: URL
        if let parsed = URL(string: expanded), parsed.scheme != nil {
            guard parsed.isFileURL else {
                throw ArchiveError.unsupportedOperation("\(label)必须是本地文件路径或 file:// URL")
            }
            url = parsed
        } else {
            url = URL(fileURLWithPath: expanded, relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath))
        }
        return url.standardizedFileURL
    }

    static func existingFileURL(_ value: String, label: String = "文件") throws -> URL {
        let url = try fileURL(value, label: label)
        return try withSecurityScope(url) {
            try requireFile(at: url, label: label)
            return url
        }
    }

    static func inputURLs(_ values: [String]) throws -> [URL] {
        guard !values.isEmpty else { throw ArchiveError.fileNotFound }
        return try values.map { try fileURL($0, label: "输入路径") }
    }

    static func requireFile(at url: URL, label: String = "文件") throws {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey])
        guard values.isRegularFile == true else {
            throw ArchiveError.unsupportedOperation("\(label)不存在或不是普通文件：\(url.path)")
        }
    }

    static func format(named value: String) throws -> ArchiveFormat {
        let normalized = Self.normalizeFormatName(value)
        switch normalized {
        case "zip": return .zip
        case "tar": return .tar
        case "7z", "sevenzip", "seven-zip": return .sevenZip
        case "gzip", "gz": return .gzip
        case "bzip2", "bz2": return .bzip2
        case "xz": return .xz
        case "zstd", "zst", "zstandard": return .zstd
        case "lz4": return .lz4
        case "brotli", "br": return .brotli
        case "lzfse": return .lzfse
        case "rar": return .rar
        default:
            if StreamFilterKind.detectCompoundTarFilter(in: "." + normalized) != nil {
                return .tar
            }
            throw ArchiveError.unsupportedOperation(
                "不支持的格式“\(value)”；可用：zip、tar、7z、gzip、bzip2、xz、zstd、lz4、brotli、lzfse 及 tar.<过滤器> 创建；rar 仅支持读取"
            )
        }
    }

    /// 将 `--format tar.zst` 等复合 tar 名称映射到实际输出扩展名。
    static func creationExtension(for formatName: String, format: ArchiveFormat) -> String {
        let needle = normalizeFormatName(formatName)
        if format == .tar, let filter = StreamFilterKind.detectCompoundTarFilter(in: "." + needle) {
            return String(filter.tarSuffix.dropFirst())
        }
        return format.fileExtension
    }

    private static func normalizeFormatName(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func preset(named value: String, format: ArchiveFormat) throws -> CompressionPreset {
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let match = CompressionPreset.presets(for: format).first(where: {
            $0.id.lowercased() == normalized || $0.displayName == value
        }) else {
            let ids = CompressionPreset.presets(for: format).map(\.id).joined(separator: "、")
            throw ArchiveError.unsupportedOperation("格式 \(format.displayName) 不支持预设“\(value)”；可用：\(ids)")
        }
        return match
    }

    static func creationOptions(
        format: ArchiveFormat,
        level: Int? = nil,
        presetID: String? = nil,
        exclusions: [String] = [],
        password: String? = nil,
        solid: Bool? = nil,
        split: String? = nil,
        privacyFiltering: Bool = true
    ) throws -> ArchiveCreationOptions {
        if let level, !(0...9).contains(level) {
            throw ArchiveError.unsupportedOperation("压缩级别必须是 0 到 9 之间的整数")
        }
        var options: ArchiveCreationOptions
        if let presetID {
            let preset = try Self.preset(named: presetID, format: format)
            options = ArchiveCreationOptions(
                compressionLevel: preset.compressionLevel,
                password: password,
                solid: preset.solid,
                dictionarySizeBytes: preset.dictionarySizeBytes,
                threadCount: preset.threadCount,
                volumeSizeBytes: preset.volumeSizeBytes,
                filters: ArchiveFilterRuleSet(excludeMetadata: privacyFiltering)
            )
            // Explicit CLI/Intent values take precedence over a preset.
            if let level { options.compressionLevel = level }
            if let solid { options.solid = solid }
        } else {
            options = ArchiveCreationOptions(
                compressionLevel: level ?? 6,
                password: password,
                solid: solid ?? (format == .sevenZip),
                filters: ArchiveFilterRuleSet(excludeMetadata: privacyFiltering)
            )
        }
        options.filters.rules.append(contentsOf: try exclusions.map(Self.exclusionRule))
        if let split {
            guard format != .tar else {
                throw ArchiveError.unsupportedOperation("TAR 不支持分卷；请使用 ZIP 或 7z")
            }
            options.volumeSizeBytes = try Self.byteCount(split, label: "分卷大小")
        }
        return options
    }

    static func exclusionRule(_ value: String) throws -> ArchiveFilterRule {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ArchiveError.unsupportedOperation("--exclude 的规则不能为空")
        }
        if trimmed.hasPrefix("path:") {
            return ArchiveFilterRule(kind: .pathContains, value: String(trimmed.dropFirst(5)))
        }
        if trimmed.hasPrefix("name:") {
            return ArchiveFilterRule(kind: .nameContains, value: String(trimmed.dropFirst(5)))
        }
        if trimmed.hasPrefix("ext:") {
            return ArchiveFilterRule(kind: .pathExtension, value: String(trimmed.dropFirst(4)))
        }
        if trimmed.hasPrefix("size>") {
            _ = try byteCount(String(trimmed.dropFirst(5)), label: "排除大小")
            return ArchiveFilterRule(kind: .maximumSize, value: String(trimmed.dropFirst(5)))
        }
        if trimmed.hasPrefix("size<") {
            _ = try byteCount(String(trimmed.dropFirst(5)), label: "排除大小")
            return ArchiveFilterRule(kind: .minimumSize, value: String(trimmed.dropFirst(5)))
        }
        if trimmed.hasPrefix("before:") || trimmed.hasPrefix("after:") {
            let kind: ArchiveFilterRule.Kind = trimmed.hasPrefix("before:") ? .modifiedBefore : .modifiedAfter
            let date = String(trimmed.dropFirst(trimmed.hasPrefix("before:") ? 7 : 6))
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withFullDate]
            let parsed = formatter.date(from: date) ?? ISO8601DateFormatter().date(from: date)
            guard parsed != nil else {
                throw ArchiveError.unsupportedOperation("排除日期必须是 YYYY-MM-DD 或 ISO 8601 日期时间")
            }
            return ArchiveFilterRule(kind: kind, value: date)
        }
        // Plain values are substrings; a leading dot conveniently means an extension.
        if trimmed.hasPrefix(".") && !trimmed.dropFirst().contains(".") {
            return ArchiveFilterRule(kind: .pathExtension, value: String(trimmed.dropFirst()))
        }
        return ArchiveFilterRule(kind: .pathContains, value: trimmed)
    }

    static func byteCount(_ value: String, label: String) throws -> UInt64 {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let suffixes: [(String, Double)] = [
            ("tib", 1024.0 * 1024 * 1024 * 1024), ("gib", 1024.0 * 1024 * 1024),
            ("mib", 1024.0 * 1024), ("kib", 1024), ("tb", 1e12), ("gb", 1e9),
            ("mb", 1e6), ("kb", 1e3), ("t", 1024.0 * 1024 * 1024 * 1024),
            ("g", 1024.0 * 1024 * 1024), ("m", 1024.0 * 1024), ("k", 1024)
        ]
        for (suffix, multiplier) in suffixes where text.hasSuffix(suffix) {
            let number = text.dropLast(suffix.count).trimmingCharacters(in: .whitespaces)
            guard let parsed = Double(number), parsed.isFinite, parsed > 0,
                  let bytes = UInt64(exactly: parsed * multiplier), bytes > 0 else {
                throw ArchiveError.unsupportedOperation("\(label)必须是正数，可带 K/M/G/T 或 KiB/MiB/GiB/TiB 后缀")
            }
            return bytes
        }
        guard let parsed = UInt64(text), parsed > 0 else {
            throw ArchiveError.unsupportedOperation("\(label)必须是正整数字节数，可带 K/M/G/T 或 KiB/MiB/GiB/TiB 后缀")
        }
        return parsed
    }

    static func password(_ value: String?) throws -> String? {
        guard let value else { return nil }
        guard !value.isEmpty else { throw ArchiveError.unsupportedOperation("密码不能为空字符串") }
        return value
    }

    static func defaultOutputURL(
        inputs: [URL],
        format: ArchiveFormat,
        extensionOverride: String? = nil
    ) -> URL {
        let first = inputs[0]
        let directory = isDirectory(first) ? first : first.deletingLastPathComponent()
        let base: String
        if inputs.count == 1 {
            base = isDirectory(first) ? first.lastPathComponent : first.deletingPathExtension().lastPathComponent
        } else {
            base = "卷舒归档"
        }
        return directory.appendingPathComponent(base).appendingPathExtension(extensionOverride ?? format.fileExtension)
    }

    private static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    static func filenameEncoding(named value: String?) throws -> ArchiveFilenameEncoding {
        guard let value else { return .auto }
        let needle = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let encoding = ArchiveFilenameEncoding.allCases.first(where: {
            $0.rawValue.lowercased() == needle || $0.displayName.lowercased() == needle
        }) else {
            let available = ArchiveFilenameEncoding.allCases.map(\.rawValue).joined(separator: "、")
            throw ArchiveError.unsupportedOperation("不支持的文件名编码“\(value)”；可用：\(available)")
        }
        return encoding
    }

    static func list(at url: URL, password: String? = nil, encoding: ArchiveFilenameEncoding = .auto) async throws -> [ArchiveEntry] {
        try await withSecurityScopes([url]) {
            try requireFile(at: url, label: "归档")
            let listing = try await SevenZipEngine().listArchive(at: url, password: password, encoding: encoding)
            return Self.normalizeDirectories(listing.entries)
        }
    }

    static func create(
        format: ArchiveFormat,
        inputs: [URL],
        output: URL,
        options: ArchiveCreationOptions
    ) async throws -> ArchiveCreationResult {
        try await withSecurityScopes(inputs + [output.deletingLastPathComponent()]) {
            for input in inputs {
                guard FileManager.default.fileExists(atPath: input.path) else { throw ArchiveError.fileNotFound }
            }
            return try await SevenZipEngine().createArchive(
                format: format, inputURLs: inputs, outputURL: output, options: options, onProgress: nil
            )
        }
    }

    static func extract(
        archiveURL: URL,
        password: String?,
        destinationDirectory: URL?,
        options: ArchiveExtractionOptions,
        selectedPaths: [String] = [],
        encoding: ArchiveFilenameEncoding = .auto
    ) async throws -> ExtractionResult {
        try await withSecurityScopes([archiveURL, destinationDirectory ?? archiveURL.deletingLastPathComponent()]) {
            try requireFile(at: archiveURL, label: "归档")
            let requestedDestination = destinationDirectory ?? archiveURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: requestedDestination, withIntermediateDirectories: true)
            // Canonicalize aliases such as /tmp so FileManager enumeration and moves use the same path representation.
            let destination = try canonicalFileURL(requestedDestination)
            let engine = SevenZipEngine()
            let listing = try await engine.listArchive(at: archiveURL, password: password, encoding: encoding)
            let entries = Self.normalizeDirectories(listing.entries)
            var resolvedPaths: [String]? = nil
            if !selectedPaths.isEmpty {
                let wanted = Set(selectedPaths)
                let matched = entries.filter { wanted.contains($0.path) || wanted.contains($0.enginePath) }
                guard !matched.isEmpty else {
                    throw ArchiveError.unsupportedOperation("归档中没有匹配的条目：\(selectedPaths.joined(separator: "、"))")
                }
                resolvedPaths = matched.map(\.enginePath)
            }
            return try await ArchiveExtractor(engine: engine).extract(
                archiveURL: archiveURL,
                entries: entries,
                password: password,
                destinationDirectory: destination,
                collisionPolicy: .keepBoth,
                options: options,
                selectedPaths: resolvedPaths,
                onProgress: nil
            )
        }
    }

    static func test(at url: URL, password: String? = nil) async throws {
        try await withSecurityScopes([url]) {
            try requireFile(at: url, label: "归档")
            try await SevenZipEngine().testArchive(at: url, password: password, onProgress: nil)
        }
    }

    static func checksum(at url: URL, algorithms: [ArchiveHashAlgorithm] = []) async throws -> ArchiveChecksumResult {
        try await withSecurityScopes([url]) {
            try requireFile(at: url, label: "归档")
            return try await SevenZipEngine().checksum(at: url, algorithms: algorithms, onProgress: nil)
        }
    }

    static func mutate(
        _ mutation: ArchiveMutation,
        archive: URL,
        password: String?
    ) async throws -> ArchiveMutationResult {
        let related: [URL]
        if case .add(let files, _) = mutation { related = files } else { related = [] }
        return try await withSecurityScopes([archive] + related) {
            try requireFile(at: archive, label: "归档")
            if case .add(let files, _) = mutation {
                for file in files { try requireFile(at: file, label: "待添加文件") }
            }
            return try await SevenZipEngine().applyMutation(mutation, to: archive, password: password)
        }
    }

    private static func canonicalFileURL(_ url: URL) throws -> URL {
        guard let resolved = url.path.withCString({ realpath($0, nil) }) else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { free(resolved) }
        return URL(fileURLWithPath: String(cString: resolved))
    }

    static func makeOpenURL(fileURL: URL) throws -> URL {
        var components = URLComponents()
        components.scheme = "juanshu"
        components.host = "open"
        components.queryItems = [URLQueryItem(name: "url", value: fileURL.absoluteString)]
        guard let url = components.url else { throw ArchiveError.unsupportedOperation("无法生成打开归档 URL") }
        return url
    }

    static func creationSummary(_ result: ArchiveCreationResult) -> String {
        var lines = result.outputURLs.map { "已创建：\($0.path)" }
        lines.append("包含 \(result.manifest.includedFileCount) 个文件，排除 \(result.manifest.excludedFileCount) 个文件（\(formatBytes(result.manifest.includedBytes))）")
        lines.append(result.tested ? "完整性测试：通过" : "完整性测试：未执行")
        if result.outputURLs.count > 1 { lines.append("共 \(result.outputURLs.count) 个分卷") }
        return lines.joined(separator: "\n")
    }

    /// Some 7zz versions report directories only through Attributes rather than Folder.
    /// Normalize that representation before using the shared extraction planner.
    private static func normalizeDirectories(_ entries: [ArchiveEntry]) -> [ArchiveEntry] {
        entries.map { entry in
            guard !entry.isDirectory, let attributes = entry.attributes else { return entry }
            let tokens = attributes.split(whereSeparator: \.isWhitespace)
            let unixMode = tokens.first { $0.first.map(String.init) != "A" } ?? tokens.first
            let isDirectory = tokens.contains { $0 == "D" || $0.hasPrefix("D_") }
                || unixMode?.hasPrefix("d") == true
            guard isDirectory else { return entry }
            return ArchiveEntry(
                path: entry.path,
                isDirectory: true,
                size: entry.size,
                compressedSize: entry.compressedSize,
                modifiedDate: entry.modifiedDate,
                isEncrypted: entry.isEncrypted,
                method: entry.method,
                attributes: entry.attributes,
                rawPath: entry.rawPath,
                crc32: entry.crc32
            )
        }
    }

    private static func archiveFormat(at url: URL) -> ArchiveFormat? {
        if let format = ArchiveFormat.detect(from: url) { return format }
        let name = url.lastPathComponent
        guard name.count > 4, name.suffix(3).allSatisfy(\.isNumber), name.dropLast(3).last == "." else { return nil }
        let baseURL = url.deletingLastPathComponent().appendingPathComponent(String(name.dropLast(4)))
        return ArchiveFormat.detect(from: baseURL)
    }

    static func listSummary(archive: URL, entries: [ArchiveEntry]) -> String {
        let visible = entries.filter { !$0.isMetadata }
        let files = visible.filter { !$0.isDirectory }.count
        let directories = visible.filter(\.isDirectory).count
        let bytes = visible.reduce(UInt64(0)) { $0 + $1.size }
        var lines = ["归档：\(archive.path)", "格式：\(archiveFormat(at: archive)?.displayName ?? "未知")",
                     "文件：\(files)，目录：\(directories)，未压缩大小：\(formatBytes(bytes))"]
        for entry in visible {
            lines.append("\(entry.isDirectory ? "目录" : "文件")\t\(entry.size)\t\(entry.path)")
        }
        return lines.joined(separator: "\n")
    }

    static func mutationSummary(_ result: ArchiveMutationResult) -> String {
        let files = result.entries.filter { !$0.isDirectory }.count
        let directories = result.entries.count - files
        return "已更新：\(result.url.path)\n条目：\(files) 个文件，\(directories) 个目录"
    }

    static func checksumSummary(
        archive: URL,
        result: ArchiveChecksumResult,
        algorithms: [ArchiveHashAlgorithm] = []
    ) -> String {
        var lines = ["文件：\(archive.path)", "大小：\(formatBytes(result.byteCount))"]
        let requested = algorithms.isEmpty ? [ArchiveHashAlgorithm.sha256, .crc32] : algorithms
        for algorithm in ArchiveHashAlgorithm.allCases where requested.contains(algorithm) {
            if let value = result.values[algorithm] {
                lines.append("\(algorithm.displayName)：\(value.uppercased())")
            }
        }
        return lines.joined(separator: "\n")
    }

    static func grep(
        at url: URL,
        password: String?,
        options: ArchiveGrepOptions
    ) async throws -> ArchiveGrepResult {
        try await withSecurityScopes([url]) {
            try requireFile(at: url, label: "归档")
            return try await SevenZipEngine().grep(at: url, password: password, options: options)
        }
    }

    static func entryDigests(
        at url: URL,
        password: String? = nil,
        includeSHA256: Bool = true
    ) async throws -> [ArchiveEntryDigest] {
        try await withSecurityScopes([url]) {
            try requireFile(at: url, label: "归档")
            return try await SevenZipEngine().entryDigests(at: url, password: password, includeSHA256: includeSHA256)
        }
    }

    static func diff(
        left: URL,
        right: URL,
        leftPassword: String? = nil,
        rightPassword: String? = nil
    ) async throws -> ArchiveDiffResult {
        try await withSecurityScopes([left, right]) {
            try requireFile(at: left, label: "左侧归档")
            try requireFile(at: right, label: "右侧归档")
            return try await SevenZipEngine().diffArchives(
                left: left, right: right, leftPassword: leftPassword, rightPassword: rightPassword
            )
        }
    }

    static func convert(
        at source: URL,
        to format: ArchiveFormat,
        output: URL,
        password: String? = nil,
        options: ArchiveCreationOptions = .default
    ) async throws -> ArchiveConversionResult {
        try await withSecurityScopes([source, output.deletingLastPathComponent()]) {
            try requireFile(at: source, label: "源归档")
            return try await SevenZipEngine().convertArchive(
                at: source, to: format, outputURL: output, password: password, creationOptions: options
            )
        }
    }

    static func grepSummary(_ result: ArchiveGrepResult) -> String {
        var lines = ["匹配 \(result.matches.count) 处（扫描 \(result.scannedEntries) 个文件）"]
        for match in result.matches {
            lines.append("\(match.entryPath):\(match.lineNumber):\(match.line)")
        }
        if result.truncated { lines.append("结果已截断（达到匹配数或扫描上限）") }
        return lines.joined(separator: "\n")
    }

    static func entryDigestSummary(_ digests: [ArchiveEntryDigest]) -> String {
        var lines = ["条目：\(digests.count) 个文件"]
        for digest in digests {
            var parts = [digest.path, formatBytes(digest.size)]
            if let crc = digest.crc32 { parts.append("CRC32=\(crc.uppercased())") }
            if let sha = digest.sha256 { parts.append("SHA256=\(sha.uppercased())") }
            lines.append(parts.joined(separator: "\t"))
        }
        return lines.joined(separator: "\n")
    }

    static func diffSummary(_ result: ArchiveDiffResult) -> String {
        var lines = ["新增 \(result.addedCount)，删除 \(result.removedCount)，修改 \(result.modifiedCount)，未变 \(result.unchangedCount)"]
        for entry in result.entries where entry.change != .unchanged {
            let label: String
            switch entry.change {
            case .added: label = "+"
            case .removed: label = "-"
            case .modified: label = "~"
            case .unchanged: continue
            }
            lines.append("\(label)\t\(entry.path)")
        }
        return lines.joined(separator: "\n")
    }

    static func conversionSummary(_ result: ArchiveConversionResult) -> String {
        "已转换：\(result.sourceURL.path) → \(result.outputURLs.map(\.path).joined(separator: "、"))（\(result.entryCount) 个文件）"
    }

    static func formatBytes(_ count: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: count), countStyle: .file)
    }

    private static func withSecurityScope<Result: Sendable>(
        _ url: URL,
        operation: () throws -> Result
    ) throws -> Result {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        return try operation()
    }

    private static func withSecurityScopes<Result: Sendable>(
        _ urls: [URL],
        operation: () async throws -> Result
    ) async rethrows -> Result {
        let accessed = urls.map { $0.startAccessingSecurityScopedResource() }
        defer {
            for (url, granted) in zip(urls, accessed) where granted {
                url.stopAccessingSecurityScopedResource()
            }
        }
        return try await operation()
    }
}
