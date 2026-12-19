import Darwin
import Foundation
import ArchiveCore
@_exported import CAcl

public struct ExtractionResult: Sendable {
    public let plan: ExtractionPlan
    public let finalURL: URL

    public init(plan: ExtractionPlan, finalURL: URL) {
        self.plan = plan
        self.finalURL = finalURL
    }
}

public struct ArchiveExtractor: Sendable {
    public enum CollisionPolicy: Sendable, Hashable {
        case keepBoth
        case replace
    }

    private let engine: any ArchiveEngine

    public init(engine: any ArchiveEngine) {
        self.engine = engine
    }

    public func extract(
        archiveURL: URL,
        entries: [ArchiveEntry],
        password: String?,
        destinationDirectory: URL? = nil,
        collisionPolicy: CollisionPolicy = .keepBoth,
        options: ArchiveExtractionOptions = .default,
        onProgress: ArchiveProgressHandler? = nil
    ) async throws -> ExtractionResult {
        try ArchivePathValidator.validate(entries)
        let plan = try ExtractionPlanner.plan(
            archiveURL: archiveURL,
            entries: entries,
            destinationDirectory: destinationDirectory
        )
        Self.cleanupStaging(in: plan.destinationDirectory)
        try checkAvailableSpace(for: entries, in: plan.destinationDirectory)

        let fileManager = FileManager.default
        let stagingRoot = plan.destinationDirectory.appendingPathComponent(".JuanshuStaging", isDirectory: true)
        let stagingURL = stagingRoot.appendingPathComponent("\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: stagingURL, withIntermediateDirectories: true)
        Self.writeOwnerFile(in: stagingURL)
        defer {
            try? fileManager.removeItem(at: stagingURL)
            Self.removeStagingRootIfEmpty(stagingRoot)
        }

        try await extractWithMonitoring(
            from: archiveURL,
            entries: entries,
            password: password,
            to: stagingURL,
            options: options,
            onProgress: onProgress
        )
        try ArchivePathValidator.validateExtractedTree(at: stagingURL)
        try removeMetadata(at: stagingURL)
        if options.flattenDirectories, plan.layout != .singleFile {
            let flattenRoot = plan.layout == .singleDirectory
                ? stagingURL.appendingPathComponent(plan.targetURL.lastPathComponent, isDirectory: true)
                : stagingURL
            try flattenDirectories(in: flattenRoot)
        }
        if options.windowsSafeNames {
            try applyWindowsSafeNames(to: stagingURL)
        }
        if options.skipEmptyDirectories {
            try removeEmptyDirectories(in: stagingURL)
        }
        try sanitize(stagingURL)
        try ArchivePathValidator.validateExtractedTree(at: stagingURL)

        switch plan.layout {
        case .wrappedDirectory:
            let finalURL = ExtractionPlanner.uniqueURL(for: plan.targetURL)
            try fileManager.moveItem(at: stagingURL, to: finalURL)
            return ExtractionResult(plan: plan, finalURL: finalURL)
        case .singleDirectory:
            let source = stagingURL.appendingPathComponent(plan.targetURL.lastPathComponent, isDirectory: true)
            let finalURL = ExtractionPlanner.uniqueURL(for: plan.targetURL)
            try fileManager.moveItem(at: source, to: finalURL)
            return ExtractionResult(plan: plan, finalURL: finalURL)
        case .singleFile:
            let source = stagingURL.appendingPathComponent(plan.targetURL.lastPathComponent)
            let finalURL: URL
            if collisionPolicy == .replace, fileManager.fileExists(atPath: plan.targetURL.path) {
                var trashedURL: NSURL?
                try fileManager.trashItem(at: plan.targetURL, resultingItemURL: &trashedURL)
                do {
                    try fileManager.moveItem(at: source, to: plan.targetURL)
                } catch {
                    if let trashedURL {
                        do {
                            try fileManager.moveItem(at: trashedURL as URL, to: plan.targetURL)
                        } catch {
                            throw error
                        }
                    }
                    throw error
                }
                finalURL = plan.targetURL
            } else {
                finalURL = ExtractionPlanner.uniqueURL(for: plan.targetURL)
                try fileManager.moveItem(at: source, to: finalURL)
            }
            return ExtractionResult(plan: plan, finalURL: finalURL)
        }
    }

    private func extractWithMonitoring(
        from archiveURL: URL,
        entries: [ArchiveEntry],
        password: String?,
        to stagingURL: URL,
        options: ArchiveExtractionOptions,
        onProgress: ArchiveProgressHandler?
    ) async throws {
        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    try await engine.extractAll(
                        from: archiveURL,
                        password: password,
                        to: stagingURL,
                        options: options,
                        onProgress: onProgress
                    )
                }
                group.addTask {
                    while true {
                        try Task.checkCancellation()
                        try ArchivePathValidator.validateExtractedTree(at: stagingURL)
                        try await Task.sleep(for: .milliseconds(250))
                    }
                }

                var extractionCompleted = false
                do {
                    while try await group.next() != nil {
                        extractionCompleted = true
                        group.cancelAll()
                    }
                } catch is CancellationError {
                    guard extractionCompleted, !Task.isCancelled else { throw ArchiveError.cancelled }
                }
                try Task.checkCancellation()
            }
        } catch is CancellationError {
            throw ArchiveError.cancelled
        }
    }

    private func checkAvailableSpace(for entries: [ArchiveEntry], in directory: URL) throws {
        let requiredSize = entries.filter { !$0.isMetadata }.reduce(UInt64(0)) { $0 + $1.size }
        let values = try directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let available = values.volumeAvailableCapacityForImportantUsage, available > 0 {
            guard UInt64(available) >= requiredSize else { throw ArchiveError.insufficientDiskSpace }
        }
    }

    public static func cleanupStaging(in directory: URL) {
        let root = directory.appendingPathComponent(".JuanshuStaging", isDirectory: true)
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: nil,
            options: [.skipsSubdirectoryDescendants]
        ) else { return }
        for case let url as URL in enumerator {
            if Self.isStagingOwnedByLiveProcess(url) { continue }
            try? FileManager.default.removeItem(at: url)
        }
        Self.removeStagingRootIfEmpty(root)
    }

    /// 进程级启动标识：每次进程启动生成一次，重启后必然不同，避免 PID 复用误判。
    private static let processLaunchID = UUID().uuidString

    /// owner 文件记录 PID + 本次进程启动标识。只有两者都匹配才认为仍被活进程占用。
    /// 没有 owner 文件的历史目录按 PID 判活，保持向后兼容。
    private static func isStagingOwnedByLiveProcess(_ url: URL) -> Bool {
        let ownerFile = url.appendingPathComponent(".owner")
        guard let text = try? String(contentsOf: ownerFile, encoding: .utf8) else {
            let pid = url.lastPathComponent.split(separator: "-").first.flatMap { Int32($0) }
            return pid.map { kill($0, 0) == 0 } ?? false
        }
        let parts = text.split(separator: ":", maxSplits: 1)
        guard let pid = parts.first.flatMap({ Int32($0) }),
              let launchID = parts.dropFirst().first else { return false }
        guard kill(pid, 0) == 0, launchID == processLaunchID else { return false }
        return true
    }

    static func writeOwnerFile(in stagingURL: URL) {
        let line = "\(ProcessInfo.processInfo.processIdentifier):\(processLaunchID)"
        try? line.write(to: stagingURL.appendingPathComponent(".owner"), atomically: true, encoding: .utf8)
    }

    private static func removeStagingRootIfEmpty(_ root: URL) {
        guard let contents = try? FileManager.default.contentsOfDirectory(atPath: root.path),
              contents.isEmpty else { return }
        try? FileManager.default.removeItem(at: root)
    }

    private func flattenDirectories(in root: URL) throws {
        let fileManager = FileManager.default
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
            options: []
        ) else { throw ArchiveError.corruptedArchive }
        var files: [URL] = []
        var directories: [URL] = []
        for case let url as URL in enumerator {
            if url.standardizedFileURL.path == root.standardizedFileURL.path { continue }
            // 链接按文件迁移，不能跟随到目标目录，否则扁平化会把链接丢下。
            if Self.isSymbolicLink(url) { files.append(url); continue }
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
            if values.isRegularFile == true { files.append(url) }
            if values.isDirectory == true { directories.append(url) }
        }
        let normalizedRootPath = root.standardizedFileURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        for file in files where file.deletingLastPathComponent().standardizedFileURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) != normalizedRootPath {
            let destination = ExtractionPlanner.uniqueURL(for: root.appendingPathComponent(file.lastPathComponent))
            try fileManager.moveItem(at: file, to: destination)
        }
        for directory in directories.sorted(by: { $0.path.count > $1.path.count }) {
            try? fileManager.removeItem(at: directory)
        }
    }

    private func removeEmptyDirectories(in root: URL) throws {
        let fileManager = FileManager.default
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsSubdirectoryDescendants]
        ) else { throw ArchiveError.corruptedArchive }
        var directories: [URL] = []
        for case let url as URL in enumerator where url.path != root.path {
            if Self.isSymbolicLink(url) { continue }
            directories.append(url)
        }
        for directory in directories.sorted(by: { $0.path.count > $1.path.count }) {
            if (try? fileManager.contentsOfDirectory(atPath: directory.path).isEmpty) == true {
                try fileManager.removeItem(at: directory)
            }
        }
    }

    private func applyWindowsSafeNames(to root: URL) throws {
        let fileManager = FileManager.default
        let children = try fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey])
        for child in children {
            let safeName = Self.windowsSafeName(child.lastPathComponent)
            var destination = root.appendingPathComponent(safeName)
            if safeName != child.lastPathComponent {
                destination = ExtractionPlanner.uniqueURL(for: destination)
                try fileManager.moveItem(at: child, to: destination)
            }
            guard !Self.isSymbolicLink(destination) else { continue }
            let values = try destination.resourceValues(forKeys: [.isDirectoryKey])
            if values.isDirectory == true {
                try applyWindowsSafeNames(to: destination)
            }
        }
    }

    static func isSymbolicLink(_ url: URL) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil
    }

    static func windowsSafeName(_ name: String) -> String {
        let invalid = CharacterSet(charactersIn: "<>:\"/\\|?*")
            .union(.controlCharacters)
        var result = name.components(separatedBy: invalid).joined(separator: "_")
        while result.hasSuffix(" ") || result.hasSuffix(".") {
            result.removeLast()
        }
        if result.isEmpty || result == "." || result == ".." { result = "_" }
        let deviceNames: Set<String> = ["CON", "PRN", "AUX", "NUL"]
        let base = result.split(separator: ".").first.map(String.init) ?? result
        let reservedDevice = deviceNames.contains(base.uppercased()) ||
            (base.count == 4 && ["COM", "LPT"].contains(String(base.prefix(3)).uppercased()) && base.last?.isNumber == true)
        if reservedDevice {
            result = "_" + result
        }
        return result
    }

    private func removeMetadata(at root: URL) throws {
        let fileManager = FileManager.default
        var enumerationError: (any Error)?
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: nil,
            errorHandler: { _, error in
                enumerationError = error
                return false
            }
        ) else { throw ArchiveError.corruptedArchive }
        var urls: [URL] = []
        for case let url as URL in enumerator {
            let relativePath = String(url.path.dropFirst(root.path.count + 1))
            if ArchiveFilterRuleSet.isPrivacyMetadata(relativePath) {
                urls.append(url)
            }
        }
        if let enumerationError { throw enumerationError }
        for url in urls.sorted(by: { $0.path.count > $1.path.count }) {
            try fileManager.removeItem(at: url)
        }
    }

    private func sanitize(_ root: URL) throws {
        try sanitizeURL(root)
        var enumerationError: (any Error)?
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            errorHandler: { _, error in
                enumerationError = error
                return false
            }
        ) else { throw ArchiveError.corruptedArchive }
        for case let url as URL in enumerator {
            try sanitizeURL(url)
        }
        if let enumerationError { throw enumerationError }
    }

    private func sanitizeURL(_ url: URL) throws {
        // chmod/chflags/xattr 默认跟随链接，会改到目标甚至对悬空链接失败；链接本身无需清理。
        if Self.isSymbolicLink(url) { return }
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let isDirectory = (attributes[.type] as? FileAttributeType) == .typeDirectory
        let aclStatus = url.path.withCString { juanshu_remove_acl($0, isDirectory ? 1 : 0) }
        guard aclStatus == 0 else {
            throw ArchiveError.sanitizationFailed(String(cString: strerror(aclStatus)))
        }
        let permissions = (attributes[.posixPermissions] as? NSNumber)?.intValue ?? (isDirectory ? 0o755 : 0o644)
        let mode = mode_t(permissions & 0o7777)
        try url.path.withCString { path in
            guard chflags(path, 0) == 0 else {
                throw ArchiveError.sanitizationFailed(String(cString: strerror(errno)))
            }
            guard chmod(path, mode & ~mode_t(0o7000)) == 0 else {
                throw ArchiveError.sanitizationFailed(String(cString: strerror(errno)))
            }

            let length = listxattr(path, nil, 0, 0)
            guard length >= 0 else {
                throw ArchiveError.sanitizationFailed(String(cString: strerror(errno)))
            }
            guard length > 0 else { return }
            var buffer = [CChar](repeating: 0, count: length)
            let count = listxattr(path, &buffer, buffer.count, 0)
            guard count >= 0 else {
                throw ArchiveError.sanitizationFailed(String(cString: strerror(errno)))
            }
            guard count > 0 else { return }
            var offset = 0
            while offset < count {
                let name = buffer[offset..<count].withUnsafeBufferPointer { pointer -> String? in
                    guard let base = pointer.baseAddress else { return nil }
                    return String(cString: base)
                }
                guard let name else { break }
                guard removexattr(path, name, 0) == 0 else {
                    throw ArchiveError.sanitizationFailed(String(cString: strerror(errno)))
                }
                offset += name.withCString { strlen($0) } + 1
            }
        }
    }
}
