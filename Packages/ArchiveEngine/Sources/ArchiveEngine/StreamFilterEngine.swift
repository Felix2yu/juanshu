import Darwin
import Foundation
import ArchiveCore

/// 单流压缩与复合 tar 的流式引擎：直接串联 C 过滤器与 POSIX 管道，无中间落盘。
/// 由 `SevenZipEngine` 在入口按格式委派，外部调用方无需感知两套引擎。
public actor StreamFilterEngine: ArchiveEngine {
    public enum Context: Sendable {
        case singleStream(StreamFilterKind)
        case compoundTar(StreamFilterKind)

        public var filter: StreamFilterKind {
            switch self {
            case .singleStream(let kind), .compoundTar(let kind): kind
            }
        }
    }

    public init() {}

    /// 判断归档是否由流式过滤器处理（zstd / lz4 / brotli / lzfse 的单流或复合 tar）。
    public static func context(for url: URL) -> Context? {
        if let compound = ArchiveFormat.compoundTarFilter(at: url), compound.usesStreamEngine {
            return .compoundTar(compound)
        }
        if let format = ArchiveFormat.detect(from: url),
           let filter = format.streamFilter, filter.usesStreamEngine {
            return .singleStream(filter)
        }
        return nil
    }

    /// 判断创建目标是否由流式过滤器负责。
    public static func isCreationTarget(format: ArchiveFormat, outputURL: URL) -> Bool {
        if let filter = format.streamFilter, filter.usesStreamEngine { return true }
        if format == .tar, let compound = ArchiveFormat.compoundTarFilter(at: outputURL),
           compound.usesStreamEngine { return true }
        return false
    }

    // MARK: - 列表

    public func listArchive(at url: URL, password: String?) async throws -> [ArchiveEntry] {
        try await listArchive(at: url, password: password, encoding: .auto).entries
    }

    public func listArchive(
        at url: URL,
        password: String?,
        encoding: ArchiveFilenameEncoding
    ) async throws -> ArchiveListing {
        guard let context = Self.context(for: url) else { throw ArchiveError.unsupportedFormat }
        switch context {
        case .singleStream:
            let name = url.deletingPathExtension().lastPathComponent
            guard !name.isEmpty else { throw ArchiveError.emptyArchive }
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(UInt64.init)
            let entry = ArchiveEntry(
                path: name,
                isDirectory: false,
                size: 0,
                compressedSize: size
            )
            return ArchiveListing(entries: [entry], encoding: encoding)
        case .compoundTar(let kind):
            let entries = try await readTarEntries(url: url, kind: kind)
            return ArchiveListing(entries: entries, encoding: encoding)
        }
    }

    // MARK: - 提取

    public func extractEntry(
        _ entry: ArchiveEntry,
        from archiveURL: URL,
        password: String?,
        to destinationURL: URL,
        maximumSize: UInt64
    ) async throws {
        guard let context = Self.context(for: archiveURL) else { throw ArchiveError.unsupportedFormat }
        try FileManager.default.createDirectory(
            at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        switch context {
        case .singleStream(let kind):
            let pipe = try StreamTar.Pipe()
            defer { pipe.closeRead() }
            let writer = try PreviewFileWriter(destinationURL: destinationURL, maximumSize: maximumSize)
            let decoder = Task.detached(priority: .utility) {
                defer { pipe.closeWrite() }
                try await runStreamBlocking { isCancelled in
                    let inputFD = try openRead(archiveURL)
                    defer { _ = close(inputFD) }
                    try StreamFilter.decompress(kind, inputFD: inputFD, outputFD: pipe.writeFD, shouldCancel: isCancelled)
                }
            }
            do {
                try await runStreamBlocking { _ in
                    try readPipe(into: pipe.readFD) { pointer, count in
                        _ = writer.append(Data(bytes: pointer, count: count))
                    }
                    try writer.finish()
                }
                try await decoder.value
            } catch {
                try? await decoder.value
                throw error
            }
        case .compoundTar(let kind):
            let target = destinationURL
            let selected = Set([entry.enginePath])
            try await extractTar(
                from: archiveURL,
                kind: kind,
                to: target,
                paths: selected,
                options: .default,
                singleFileDestination: true
            )
        }
    }

    public func extractAll(from archiveURL: URL, password: String?, to destinationURL: URL) async throws {
        try await extractAll(
            from: archiveURL, password: password, to: destinationURL, options: .default, onProgress: nil
        )
    }

    public func extractAll(
        from archiveURL: URL,
        password: String?,
        to destinationURL: URL,
        options: ArchiveExtractionOptions,
        onProgress: ArchiveProgressHandler?
    ) async throws {
        try await performExtraction(
            from: archiveURL, password: password, to: destinationURL,
            paths: [], options: options, onProgress: onProgress
        )
    }

    public func extractSelected(
        from archiveURL: URL,
        password: String?,
        to destinationURL: URL,
        paths: [String],
        options: ArchiveExtractionOptions,
        onProgress: ArchiveProgressHandler?
    ) async throws {
        let normalized = try paths.map { try ArchivePathValidator.normalizedArchivePath($0) }
        try await performExtraction(
            from: archiveURL, password: password, to: destinationURL,
            paths: normalized, options: options, onProgress: onProgress
        )
    }

    private func performExtraction(
        from archiveURL: URL,
        password: String?,
        to destinationURL: URL,
        paths: [String],
        options: ArchiveExtractionOptions,
        onProgress: ArchiveProgressHandler?
    ) async throws {
        guard let context = Self.context(for: archiveURL) else { throw ArchiveError.unsupportedFormat }
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: destinationURL, withIntermediateDirectories: true)
        switch context {
        case .singleStream(let kind):
            let name = archiveURL.deletingPathExtension().lastPathComponent
            guard !name.isEmpty else { throw ArchiveError.emptyArchive }
            if !paths.isEmpty, !paths.contains(name) { return }
            let target = destinationURL.appendingPathComponent(name)
            let pipe = try StreamTar.Pipe()
            defer { pipe.closeRead() }
            let decoder = Task.detached(priority: .utility) {
                defer { pipe.closeWrite() }
                try await runStreamBlocking { isCancelled in
                    let inputFD = try openRead(archiveURL)
                    defer { _ = close(inputFD) }
                    try StreamFilter.decompress(kind, inputFD: inputFD, outputFD: pipe.writeFD, shouldCancel: isCancelled)
                }
            }
            let outputFD = try openWrite(target)
            defer { _ = close(outputFD) }
            do {
                try await runStreamBlocking { _ in
                    try copyFD(pipe.readFD, to: outputFD)
                }
                try await decoder.value
            } catch {
                try? await decoder.value
                throw error
            }
            try ArchivePathValidator.validateExtractedTree(at: destinationURL)
        case .compoundTar(let kind):
            try await extractTar(
                from: archiveURL,
                kind: kind,
                to: destinationURL,
                paths: Set(paths),
                options: options,
                singleFileDestination: false
            )
        }
        onProgress?(ArchiveProgress(fractionCompleted: 1, estimatedSecondsRemaining: 0))
    }

    // MARK: - 创建

    public func createArchive(
        format: ArchiveFormat,
        inputURLs: [URL],
        outputURL: URL,
        compressionLevel: Int,
        password: String?,
        encryptHeaders: Bool
    ) async throws {
        _ = try await createArchive(
            format: format,
            inputURLs: inputURLs,
            outputURL: outputURL,
            options: ArchiveCreationOptions(
                compressionLevel: compressionLevel,
                password: password,
                encryptHeaders: encryptHeaders,
                testAfterCreation: false
            ),
            onProgress: nil
        )
    }

    public func createArchive(
        format: ArchiveFormat,
        inputURLs: [URL],
        outputURL: URL,
        options: ArchiveCreationOptions,
        onProgress: ArchiveProgressHandler?
    ) async throws -> ArchiveCreationResult {
        guard format.isCreatable, !inputURLs.isEmpty else { throw ArchiveError.unsupportedFormat }
        guard Self.isCreationTarget(format: format, outputURL: outputURL) else {
            throw ArchiveError.unsupportedFormat
        }
        let fileManager = FileManager.default
        let outputDirectory = outputURL.standardizedFileURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        guard !fileManager.fileExists(atPath: outputURL.path) else {
            throw ArchiveError.collision(outputURL.lastPathComponent)
        }
        let manifest = try ArchiveCreationEnumerator.enumerate(
            inputURLs: inputURLs, rules: options.filters, ignoredURLs: [outputURL]
        )
        guard manifest.includedFileCount > 0 else { throw ArchiveError.allFilesFiltered }
        guard options.password == nil || options.password?.isEmpty == true else {
            throw ArchiveError.unsupportedOperation("\(format.displayName) 不支持密码；需要加密请改用 ZIP 或 7z。")
        }

        let kind: StreamFilterKind
        let isCompound: Bool
        if let single = format.streamFilter, single.usesStreamEngine {
            kind = single
            isCompound = false
            guard manifest.includedFileCount == 1, manifest.included.allSatisfy({ !$0.isDirectory }) else {
                throw ArchiveError.singleStreamRequiresSingleFile(format.displayName)
            }
            guard manifest.included[0].symbolicLinkTarget == nil else {
                throw ArchiveError.unsupportedOperation("\(format.displayName) 不支持保存符号链接，请改用 ZIP、TAR 或 7z。")
            }
        } else if format == .tar,
                  let compound = ArchiveFormat.compoundTarFilter(at: outputURL),
                  compound.usesStreamEngine {
            kind = compound
            isCompound = true
        } else {
            throw ArchiveError.unsupportedFormat
        }

        let temporaryURL = outputDirectory.appendingPathComponent(
            ".\(outputURL.lastPathComponent).juanshu-\(UUID().uuidString).tmp"
        )
        defer { try? fileManager.removeItem(at: temporaryURL) }
        var outputFD = try openWrite(temporaryURL)
        defer { if outputFD >= 0 { _ = close(outputFD) } }

        let level = min(9, max(0, options.compressionLevel))
        let destinationFD = outputFD
        if isCompound {
            let pipe = try StreamTar.Pipe()
            let items = manifest.included
            let totalBytes = manifest.includedBytes
            let producer = Task.detached(priority: .utility) { [onProgress] in
                defer { pipe.closeWrite() }
                try await runStreamBlocking { isCancelled in
                    try StreamTar.write(
                        items: items, to: pipe.writeFD,
                        progress: { bytes in
                            onProgress?(ArchiveProgress(fractionCompleted: min(0.9, Double(bytes) / Double(max(1, totalBytes)) * 0.9)))
                            return true
                        },
                        shouldCancel: isCancelled
                    )
                }
            }
            let compressor = Task.detached(priority: .utility) {
                defer { pipe.closeRead() }
                try await runStreamBlocking { isCancelled in
                    try StreamFilter.compress(kind, level: level, inputFD: pipe.readFD, outputFD: destinationFD, shouldCancel: isCancelled)
                }
            }
            do {
                try await compressor.value
                try await producer.value
            } catch {
                try? await producer.value
                throw error
            }
        } else {
            let inputURL = manifest.included[0].url
            try await runStreamBlocking { isCancelled in
                let inputFD = try openRead(inputURL)
                defer { _ = close(inputFD) }
                try StreamFilter.compress(kind, level: level, inputFD: inputFD, outputFD: destinationFD, shouldCancel: isCancelled)
            }
        }
        try Task.checkCancellation()
        _ = close(outputFD)
        outputFD = -1
        try fileManager.moveItem(at: temporaryURL, to: outputURL)

        var tested = false
        if options.testAfterCreation {
            try await testArchive(at: outputURL, password: nil, onProgress: onProgress)
            tested = true
        }
        onProgress?(ArchiveProgress(fractionCompleted: 1, estimatedSecondsRemaining: 0))
        return ArchiveCreationResult(outputURLs: [outputURL], manifest: manifest, tested: tested)
    }

    // MARK: - 测试与不支持的操作

    public func testArchive(at url: URL, password: String?, onProgress: ArchiveProgressHandler?) async throws {
        guard let context = Self.context(for: url) else { throw ArchiveError.unsupportedFormat }
        try await runStreamBlocking { isCancelled in
            let inputFD = try openRead(url)
            defer { _ = close(inputFD) }
            let sinkFD = open("/dev/null", O_WRONLY)
            guard sinkFD >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            defer { _ = close(sinkFD) }
            try StreamFilter.decompress(context.filter, inputFD: inputFD, outputFD: sinkFD, shouldCancel: isCancelled)
        }
        onProgress?(ArchiveProgress(fractionCompleted: 1, estimatedSecondsRemaining: 0))
    }

    public func checksum(
        at url: URL,
        algorithms: [ArchiveHashAlgorithm],
        onProgress: ArchiveProgressHandler?
    ) async throws -> ArchiveChecksumResult {
        throw ArchiveError.unsupportedOperation("流式压缩格式请使用 7zz 校验")
    }

    public func applyMutation(
        _ mutation: ArchiveMutation,
        to archiveURL: URL,
        password: String?
    ) async throws -> ArchiveMutationResult {
        throw ArchiveError.unsupportedOperation("流式压缩格式不支持修改条目，请解压后重新创建")
    }

    // MARK: - 内部流式装配

    private func readTarEntries(url: URL, kind: StreamFilterKind) async throws -> [ArchiveEntry] {
        let pipe = try StreamTar.Pipe()
        defer { pipe.closeRead() }
        let decoder = Task.detached(priority: .utility) {
            defer { pipe.closeWrite() }
            try await runStreamBlocking { isCancelled in
                let inputFD = try openRead(url)
                defer { _ = close(inputFD) }
                try StreamFilter.decompress(kind, inputFD: inputFD, outputFD: pipe.writeFD, shouldCancel: isCancelled)
            }
        }
        do {
            let entries = try await runStreamBlocking { isCancelled -> [ArchiveEntry] in
                var entries: [ArchiveEntry] = []
                try StreamTar.read(
                    from: pipe.readFD,
                    shouldCancel: isCancelled,
                    onStart: { record in
                        let entry = record.archiveEntry
                        if !entry.isMetadata { entries.append(entry) }
                    },
                    onData: { _, _, _ in },
                    onEnd: { _ in }
                )
                return entries
            }
            try await decoder.value
            try ArchivePathValidator.validate(entries)
            return entries
        } catch {
            try? await decoder.value
            throw error
        }
    }

    private func extractTar(
        from archiveURL: URL,
        kind: StreamFilterKind,
        to destinationURL: URL,
        paths: Set<String>,
        options: ArchiveExtractionOptions,
        singleFileDestination: Bool
    ) async throws {
        let pipe = try StreamTar.Pipe()
        defer { pipe.closeRead() }
        var activeHandle: FileHandle?
        let decoder = Task.detached(priority: .utility) {
            defer { pipe.closeWrite() }
            try await runStreamBlocking { isCancelled in
                let inputFD = try openRead(archiveURL)
                defer { _ = close(inputFD) }
                try StreamFilter.decompress(kind, inputFD: inputFD, outputFD: pipe.writeFD, shouldCancel: isCancelled)
            }
        }
        do {
            try await runStreamBlocking { isCancelled in
                try StreamTar.read(
                    from: pipe.readFD,
                    shouldCancel: isCancelled,
                    onStart: { record in
                        let entry = record.archiveEntry
                        if entry.isMetadata || (!paths.isEmpty && !paths.contains(entry.enginePath)) { return }
                        try ArchivePathValidator.validate([entry])
                        if let target = record.linkTarget {
                            let parent = Array(entry.pathComponents.dropLast())
                            try ArchivePathValidator.validateSymbolicLinkTarget(
                                target, relativeToParent: parent, path: entry.path
                            )
                        }
                        var relative = entry.path
                        if options.flattenDirectories { relative = entry.name }
                        let targetURL = singleFileDestination
                            ? destinationURL
                            : destinationURL.appendingPathComponent(relative)
                        if entry.isDirectory {
                            if !singleFileDestination && !options.skipEmptyDirectories {
                                try FileManager.default.createDirectory(at: targetURL, withIntermediateDirectories: true)
                            }
                            return
                        }
                        if singleFileDestination && entry.isSymbolicLink { return }
                        try FileManager.default.createDirectory(
                            at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true
                        )
                        if FileManager.default.fileExists(atPath: targetURL.path) {
                            try FileManager.default.removeItem(at: targetURL)
                        }
                        if entry.isSymbolicLink, let target = record.linkTarget {
                            try FileManager.default.createSymbolicLink(atPath: targetURL.path, withDestinationPath: target)
                            return
                        }
                        guard FileManager.default.createFile(atPath: targetURL.path, contents: nil) else {
                            throw ArchiveError.corruptedArchive
                        }
                        activeHandle = try FileHandle(forWritingTo: targetURL)
                    },
                    onData: { _, pointer, count in
                        try activeHandle?.write(contentsOf: Data(bytes: pointer, count: count))
                    },
                    onEnd: { _ in
                        try activeHandle?.close()
                        activeHandle = nil
                    }
                )
            }
            try await decoder.value
            if !singleFileDestination {
                try ArchivePathValidator.validateExtractedTree(at: destinationURL)
            }
        } catch {
            try? activeHandle?.close()
            activeHandle = nil
            try? await decoder.value
            throw error
        }
    }
}

// MARK: - 阻塞 I/O 调度

/// 流式过滤器的管道读写是同步阻塞调用。直接放在 `Task.detached` 的协作线程里，
/// 并发任务一多就会占满 Swift 并发线程池：写端阻塞等读端，读端任务却还在排队等线程。
/// 统一交给 libdispatch 并发队列执行，再桥接回 async，避免线程池饥饿死锁。
private let streamBlockingQueue = DispatchQueue(
    label: "juanshu.stream-filter.blocking",
    qos: .utility,
    attributes: .concurrent
)

private final class StreamBlockingBox<T>: @unchecked Sendable {
    let body: () throws -> T
    init(_ body: @escaping () throws -> T) { self.body = body }
}

private final class StreamCancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }
}

private func runStreamBlocking<T: Sendable>(
    _ body: @escaping (_ isCancelled: @escaping @Sendable () -> Bool) throws -> T
) async throws -> T {
    let flag = StreamCancellationFlag()
    let isCancelled: @Sendable () -> Bool = { flag.isCancelled }
    let box = StreamBlockingBox { try body(isCancelled) }
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
            streamBlockingQueue.async {
                do {
                    continuation.resume(returning: try box.body())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    } onCancel: {
        flag.cancel()
    }
}

// MARK: - 文件描述符工具

private func openRead(_ url: URL) throws -> Int32 {
    let fd = Darwin.open(url.path, O_RDONLY)
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .ENOENT) }
    return fd
}

private func openWrite(_ url: URL) throws -> Int32 {
    let fd = Darwin.open(url.path, O_WRONLY | O_CREAT | O_TRUNC, mode_t(0o644))
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    return fd
}

private func copyFD(_ source: Int32, to destination: Int32) throws {
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    while true {
        let capacity = buffer.count
        let count = buffer.withUnsafeMutableBytes { raw in
            Darwin.read(source, raw.baseAddress, capacity)
        }
        if count < 0 {
            if errno == EINTR { continue }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        if count == 0 { break }
        var offset = 0
        while offset < count {
            let written = buffer.withUnsafeBytes { raw in
                Darwin.write(destination, raw.baseAddress! + offset, count - offset)
            }
            if written < 0 {
                if errno == EINTR { continue }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EPIPE)
            }
            if written == 0 { throw ArchiveError.corruptedArchive }
            offset += written
        }
        try Task.checkCancellation()
    }
}

private func readPipe(into fd: Int32, onChunk: (UnsafePointer<UInt8>, Int) throws -> Void) throws {
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    while true {
        let capacity = buffer.count
        let count = buffer.withUnsafeMutableBytes { raw in
            Darwin.read(fd, raw.baseAddress, capacity)
        }
        if count < 0 {
            if errno == EINTR { continue }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        if count == 0 { break }
        try buffer.withUnsafeBytes { raw in
            try onChunk(raw.baseAddress!.assumingMemoryBound(to: UInt8.self), count)
        }
    }
}
