import Darwin
import Foundation
import ArchiveCore

public actor SevenZipEngine: ArchiveEngine {
    let executableURL: URL
    let processRunner = ProcessRunner()
    private let checksumService = ArchiveChecksumService()
    let filterEngine = StreamFilterEngine()

    public init(executableURL: URL? = nil) {
        if let executableURL {
            self.executableURL = executableURL
        } else if let bundled = Bundle.main.url(forResource: "7zz", withExtension: nil, subdirectory: "Tools") {
            self.executableURL = bundled
        } else if let bundled = Bundle.main.url(forResource: "7zz", withExtension: nil) {
            self.executableURL = bundled
        } else if let environment = ProcessInfo.processInfo.environment["JUANSHU_7ZZ"] {
            self.executableURL = URL(fileURLWithPath: environment)
        } else if FileManager.default.isExecutableFile(atPath: "/usr/local/lib/juanshu/7zz") {
            self.executableURL = URL(fileURLWithPath: "/usr/local/lib/juanshu/7zz")
        } else {
            self.executableURL = URL(fileURLWithPath: "/usr/local/bin/7zz")
        }
    }

    public func listArchive(at url: URL, password: String?) async throws -> [ArchiveEntry] {
        try await listArchive(at: url, password: password, encoding: .auto).entries
    }

    public func listArchive(
        at url: URL,
        password: String?,
        encoding: ArchiveFilenameEncoding
    ) async throws -> ArchiveListing {
        if StreamFilterEngine.context(for: url) != nil {
            return try await filterEngine.listArchive(at: url, password: password, encoding: encoding)
        }
        let resolvedURL = try Self.resolveVolumeSet(for: url)
        // 流式消费 stdout，避免大归档先在内存里攒出整份 -slt 文本再二次切分。
        let parser = ArchiveListParser.StreamParser(encoding: encoding)
        // 复合 tar 用两级流水线：外层解出 tar 流直接喂给内层，不落临时文件。
        if ArchiveFormat.isCompoundTar(at: resolvedURL) {
            let pipeline = try await runCompoundTar(
                at: resolvedURL,
                innerArguments: ["l", "-slt", "-ba", "-sccUTF-8", "-si", "-ttar"]
            ) { data in
                parser.consume(data)
                return true
            }
            try Task.checkCancellation()
            guard pipeline.exitCode == 0 else { throw Self.mapFailure(Self.failureResult(pipeline)) }
            let listing = try parser.finish()
            try ArchivePathValidator.validate(listing.entries)
            return listing
        }

        let arguments = ["l", "-slt", "-ba", "-sccUTF-8", "--", resolvedURL.path]
        let result = try await processRunner.run(
            executableURL: executableURL,
            arguments: arguments,
            standardInput: Self.passwordInput(password),
            captureStandardOutput: false,
            onStandardOutput: { data in
                parser.consume(data)
                return true
            }
        )
        try Task.checkCancellation()
        guard result.exitCode == 0 else { throw Self.mapFailure(result) }
        var listing: ArchiveListing
        do {
            listing = try parser.finish()
        } catch ArchiveError.emptyArchive {
            // bzip2/xz 单流格式没有条目头，7zz 的 -slt 列表为空；
            // 解压产物名与归档名一致，据此合成唯一条目，保持浏览/解压视图一致。
            guard let format = ArchiveFormat.detect(from: resolvedURL), format.isSingleStream else {
                throw ArchiveError.emptyArchive
            }
            let name = resolvedURL.deletingPathExtension().lastPathComponent
            guard !name.isEmpty else { throw ArchiveError.emptyArchive }
            listing = ArchiveListing(entries: [ArchiveEntry(path: name, isDirectory: false, size: 0)], encoding: encoding)
        }
        try ArchivePathValidator.validate(listing.entries)
        return listing
    }

    /// 把任意分卷归一到首卷/主卷，并在卷组不完整时明确报出缺失卷。
    static func resolveVolumeSet(for url: URL) throws -> URL {
        guard let set = ArchiveVolumeSet.detect(for: url), set.isVolumeSet else { return url }
        guard set.missingVolumes.isEmpty else { throw ArchiveError.missingVolumes(set.missingVolumes) }
        return set.archiveURL
    }

    public func extractEntry(_ entry: ArchiveEntry, from archiveURL: URL, password: String?, to destinationURL: URL, maximumSize: UInt64) async throws {
        if StreamFilterEngine.context(for: archiveURL) != nil {
            return try await filterEngine.extractEntry(
                entry, from: archiveURL, password: password, to: destinationURL, maximumSize: maximumSize
            )
        }
        // 7zz 对链接条目只会输出目标字符串，单独打开没有意义；整包解压会保留链接。
        guard !entry.isSymbolicLink else {
            throw ArchiveError.unsupportedOperation("链接条目无法单独打开，请解压归档后使用")
        }
        let resolvedURL = try Self.resolveVolumeSet(for: archiveURL)
        try FileManager.default.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let writer = try PreviewFileWriter(destinationURL: destinationURL, maximumSize: maximumSize)
        if ArchiveFormat.isCompoundTar(at: resolvedURL) {
            let pipeline = try await runCompoundTar(
                at: resolvedURL,
                innerArguments: ["x", "-so", "-spd", "-si", "-ttar", "--", entry.enginePath]
            ) { writer.append($0) }
            try writer.finish()
            try Task.checkCancellation()
            guard pipeline.exitCode == 0 else { throw Self.mapFailure(Self.failureResult(pipeline)) }
            return
        }

        // 单流格式只有一个流，传条目名会让 gzip 的 -so 输出为空。
        let isSingleStream = ArchiveFormat.detect(from: resolvedURL)?.isSingleStream == true
        var arguments = ["x", "-so", "-spd", "--", resolvedURL.path]
        if !isSingleStream { arguments.append(entry.enginePath) }
        let result = try await processRunner.run(
            executableURL: executableURL,
            arguments: arguments,
            standardInput: Self.passwordInput(password),
            captureStandardOutput: false,
            onStandardOutput: { writer.append($0) }
        )
        try writer.finish()
        try Task.checkCancellation()
        guard result.exitCode == 0 else { throw Self.mapFailure(result) }
    }

    public func extractAll(from archiveURL: URL, password: String?, to destinationURL: URL) async throws {
        try await extractAll(from: archiveURL, password: password, to: destinationURL, options: .default, onProgress: nil)
    }

    public func extractAll(
        from archiveURL: URL,
        password: String?,
        to destinationURL: URL,
        options: ArchiveExtractionOptions,
        onProgress: ArchiveProgressHandler?
    ) async throws {
        try await performExtraction(
            from: archiveURL,
            password: password,
            to: destinationURL,
            paths: [],
            options: options,
            onProgress: onProgress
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
        guard !paths.isEmpty else {
            try await extractAll(from: archiveURL, password: password, to: destinationURL, options: options, onProgress: onProgress)
            return
        }
        // `paths` 是来自归档列表的 7zz 原始路径（enginePath），必须原样传给 7zz：
        // 带 `./` 前缀的 TAR 条目或反斜杠分隔的 Windows ZIP 条目用规范化路径会匹配不到。
        try await performExtraction(
            from: archiveURL,
            password: password,
            to: destinationURL,
            paths: paths,
            options: options,
            onProgress: onProgress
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
        if StreamFilterEngine.context(for: archiveURL) != nil {
            return try await filterEngine.extractSelected(
                from: archiveURL, password: password, to: destinationURL,
                paths: paths, options: options, onProgress: onProgress
            )
        }
        let resolvedURL = try Self.resolveVolumeSet(for: archiveURL)
        try FileManager.default.createDirectory(at: destinationURL, withIntermediateDirectories: true)
        let estimator = ArchiveProgressEstimator()
        let parser = SevenZipProgressParser()
        if ArchiveFormat.isCompoundTar(at: resolvedURL) {
            var inner = ["x", "-y", "-bsp1", "-bso1", "-si", "-ttar", "-o\(destinationURL.path)"]
            if !paths.isEmpty {
                inner.append("--")
                inner.append(contentsOf: paths)
            }
            let pipeline = try await runCompoundTar(at: resolvedURL, innerArguments: inner) { data in
                let fraction = parser.consume(data)
                if fraction > 0 { onProgress?(estimator.update(fraction)) }
                return true
            }
            try Task.checkCancellation()
            if pipeline.exitCode != 0 {
                let failure = Self.failureResult(pipeline)
                if Self.restoreIgnoredDangerousLinks(from: failure, to: destinationURL) {
                    try ArchivePathValidator.validateExtractedTree(at: destinationURL)
                    onProgress?(estimator.finish())
                    return
                }
                if options.keepBroken, let partial = try Self.applySalvage(failure, to: destinationURL) {
                    throw partial
                }
                throw Self.mapFailure(failure)
            }
            try ArchivePathValidator.validateExtractedTree(at: destinationURL)
            onProgress?(estimator.finish())
            return
        }

        var arguments = ["x", "-y", "-bsp1", "-bso1", "-o\(destinationURL.path)", "--", resolvedURL.path]
        arguments.append(contentsOf: paths)
        let result = try await processRunner.run(
            executableURL: executableURL,
            arguments: arguments,
            standardInput: Self.passwordInput(password),
            captureStandardOutput: false,
            onStandardOutput: { data in
                let fraction = parser.consume(data)
                if fraction > 0 { onProgress?(estimator.update(fraction)) }
                return true
            }
        )
        try Task.checkCancellation()
        if result.exitCode != 0 {
            if Self.restoreIgnoredDangerousLinks(from: result, to: destinationURL) {
                try ArchivePathValidator.validateExtractedTree(at: destinationURL)
                onProgress?(estimator.finish())
                return
            }
            if options.keepBroken, let partial = try Self.applySalvage(result, to: destinationURL) {
                throw partial
            }
            throw Self.mapFailure(result)
        }
        try ArchivePathValidator.validateExtractedTree(at: destinationURL)
        onProgress?(estimator.finish())
    }

    private static let ignoredDangerousLinkPrefix = "ERROR: Dangerous link via another link was ignored : "

    /// 7zz 26 会拒绝创建「目标路径经过另一个符号链接」的链接（如 macOS framework 的
    /// `Sparkle -> Versions/Current/Sparkle`，其中 `Versions/Current -> A`），跳过该链接并以退出码 2 结束。
    /// 这属于正常的 .app 包结构；仅当全部错误都是这类被忽略的链接时，按现有安全规则校验后补建链接。
    private static func restoreIgnoredDangerousLinks(from result: ProcessResult, to destinationURL: URL) -> Bool {
        var links: [(path: String, target: String)] = []
        var hasOtherErrors = false
        for rawLine in result.standardErrorText.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if line.hasPrefix(ignoredDangerousLinkPrefix) {
                let body = String(line.dropFirst(ignoredDangerousLinkPrefix.count))
                guard let separator = body.range(of: " : ") else {
                    hasOtherErrors = true
                    continue
                }
                let path = String(body[..<separator.lowerBound])
                let target = String(body[separator.upperBound...])
                guard !path.isEmpty, !target.isEmpty else {
                    hasOtherErrors = true
                    continue
                }
                links.append((path, target))
            } else if line.contains("ERROR:") {
                hasOtherErrors = true
            }
        }
        guard !links.isEmpty, !hasOtherErrors else { return false }

        let fileManager = FileManager.default
        do {
            for link in links {
                let normalized = try ArchivePathValidator.normalizedArchivePath(link.path)
                let parent = Array(normalized.split(separator: "/").map(String.init).dropLast())
                try ArchivePathValidator.validateSymbolicLinkTarget(
                    link.target, relativeToParent: parent, path: normalized
                )
                let linkURL = destinationURL.appendingPathComponent(normalized, isDirectory: false)
                var info = stat()
                let exists = linkURL.path.withCString { lstat($0, &info) } == 0
                if exists {
                    // 7zz 跳过链接时会留下 0 字节占位文件；同名非空文件或真实目录一律不覆盖。
                    let isSymlink = info.st_mode & S_IFMT == S_IFLNK
                    if isSymlink {
                        guard try fileManager.destinationOfSymbolicLink(atPath: linkURL.path) == link.target else {
                            return false
                        }
                        continue
                    }
                    guard info.st_mode & S_IFMT == S_IFREG, info.st_size == 0 else { return false }
                    try fileManager.removeItem(at: linkURL)
                }
                try fileManager.createDirectory(
                    at: linkURL.deletingLastPathComponent(), withIntermediateDirectories: true
                )
                try fileManager.createSymbolicLink(atPath: linkURL.path, withDestinationPath: link.target)
            }
        } catch {
            return false
        }
        return true
    }

    /// 抢救模式：7zz 遇到坏条目仍会解出其余文件（退出码 2、stderr 含 `ERROR: Data Error : <path>`）。
    /// 删除失败条目的半成品，把可用文件保留给上层继续清洗与落盘。
    private static func applySalvage(_ result: ProcessResult, to destinationURL: URL) throws -> ArchiveError? {
        let stderr = result.standardErrorText
        let stdout = result.standardOutputText
        guard stderr.localizedCaseInsensitiveContains("error:") || stdout.localizedCaseInsensitiveContains("sub items errors") else {
            return nil
        }
        var failedPaths: [String] = []
        for line in (stderr + "\n" + stdout).components(separatedBy: .newlines) {
            guard let range = line.range(of: " : ", options: .backwards) else { continue }
            let candidate = String(line[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            let prefix = line[..<range.lowerBound].lowercased()
            guard prefix.contains("error") || prefix.contains("warning"),
                  !candidate.isEmpty, !candidate.contains(":"), !candidate.hasPrefix("/") else { continue }
            guard let normalized = try? ArchivePathValidator.normalizedArchivePath(candidate) else { continue }
            failedPaths.append(normalized)
            let partialURL = destinationURL.appendingPathComponent(normalized)
            if (try? partialURL.checkResourceIsReachable()) == true {
                try? FileManager.default.removeItem(at: partialURL)
            }
        }
        guard Self.hasExtractedContent(at: destinationURL) else { return nil }
        return .partiallyCorrupted(failedPaths: failedPaths)
    }

    private static func hasExtractedContent(at directory: URL) -> Bool {
        guard let contents = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return false }
        return contents.contains { !$0.hasPrefix(".") }
    }

    /// 复合 tar（.tar.gz/.tgz 等）的双进程流水线：外层 `x -so` 把 tar 流写到管道，
    /// 内层带 `-si -ttar` 从 stdin 顺序读取，全程不产生中间 .tar 文件。
    func runCompoundTar(
        at archiveURL: URL,
        innerArguments: [String],
        onStandardOutput: (@Sendable (Data) -> Bool)? = nil
    ) async throws -> ProcessPipelineResult {
        try await processRunner.runPipeline(
            first: ProcessInvocation(
                executableURL: executableURL,
                arguments: ["x", "-so", "-spd", "--", archiveURL.path]
            ),
            second: ProcessInvocation(
                executableURL: executableURL,
                arguments: innerArguments
            ),
            onStandardOutput: onStandardOutput
        )
    }

    /// 将流水线结果归一为单进程结果，复用既有错误映射与抢救逻辑。
    static func failureResult(_ pipeline: ProcessPipelineResult) -> ProcessResult {
        ProcessResult(
            exitCode: pipeline.exitCode,
            standardOutput: pipeline.second.standardOutput,
            standardError: Data(pipeline.standardErrorText.utf8)
        )
    }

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
        guard format.isCreatable else { throw ArchiveError.unsupportedFormat }
        if StreamFilterEngine.isCreationTarget(format: format, outputURL: outputURL) {
            return try await filterEngine.createArchive(
                format: format, inputURLs: inputURLs, outputURL: outputURL,
                options: options, onProgress: onProgress
            )
        }
        guard !inputURLs.isEmpty else { throw ArchiveError.fileNotFound }
        let fileManager = FileManager.default
        let outputDirectory = outputURL.standardizedFileURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        guard !fileManager.fileExists(atPath: outputURL.path) else { throw ArchiveError.collision(outputURL.lastPathComponent) }
        guard !Self.hasExistingVolumes(for: outputURL, in: outputDirectory) else { throw ArchiveError.collision(outputURL.lastPathComponent) }

        let manifest = try ArchiveCreationEnumerator.enumerate(
            inputURLs: inputURLs,
            rules: options.filters,
            ignoredURLs: [outputURL]
        )
        guard manifest.includedFileCount > 0 else { throw ArchiveError.allFilesFiltered }

        // 单流格式（gzip/bzip2/xz）7zz 只接受一个文件，传多文件/目录会 E_INVALIDARG。
        // 同时密码会被 7zz 静默忽略，必须显式拒绝，避免生成未加密包让用户误以为已加密。
        if format.isSingleStream {
            guard manifest.includedFileCount == 1, manifest.included.allSatisfy({ !$0.isDirectory }) else {
                throw ArchiveError.singleStreamRequiresSingleFile(format.displayName)
            }
            guard options.password == nil || options.password?.isEmpty == true else {
                throw ArchiveError.unsupportedOperation("\(format.displayName) 不支持密码；需要加密请改用 ZIP 或 7z。")
            }
        }

        let stagingRoot = outputDirectory.appendingPathComponent(".JuanshuStaging", isDirectory: true)
        let stagingURL = stagingRoot.appendingPathComponent("\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString)", isDirectory: true)
        let payloadURL = stagingURL.appendingPathComponent("payload", isDirectory: true)
        try fileManager.createDirectory(at: payloadURL, withIntermediateDirectories: true)
        ArchiveExtractor.writeOwnerFile(in: stagingURL)
        defer {
            try? fileManager.removeItem(at: stagingURL)
            ArchiveExtractor.cleanupStaging(in: outputDirectory)
        }

        for item in manifest.included.sorted(by: {
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
            return $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending
        }) {
            try Task.checkCancellation()
            let destination = payloadURL.appendingPathComponent(item.relativePath)
            if item.isSymbolicLink {
                guard let target = item.symbolicLinkTarget else { throw ArchiveError.corruptedArchive }
                try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fileManager.createSymbolicLink(atPath: destination.path, withDestinationPath: target)
            } else if item.isDirectory {
                try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
            } else {
                try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Self.copyOrClone(from: item.url, to: destination)
            }
        }

        let temporaryURL = outputDirectory.appendingPathComponent(".\(outputURL.lastPathComponent).juanshu-\(UUID().uuidString).tmp")
        defer { try? fileManager.removeItem(at: temporaryURL) }

        let capabilities = format.capabilities
        // gzip/bzip2/xz 的复合 tar 由 7zz 分两步完成：先打 tar 包到 staging，
        // 再用对应压缩过滤器打成 .tar.gz/.tar.bz2/.tar.xz；7zz 的 -ttar 会覆盖输出扩展名推断，
        // 单步调用只会产出未压缩 tar，无法被复合 tar 流水线读取。
        let compoundFilter = ArchiveFormat.compoundTarFilter(at: outputURL)
        let sevenZipCompoundTar = format == .tar && compoundFilter.map { !$0.usesStreamEngine } == true
        if sevenZipCompoundTar, let password = options.password, !password.isEmpty {
            throw ArchiveError.unsupportedOperation("复合 TAR 不支持密码；需要加密请改用 ZIP 或 7z。")
        }
        var arguments = ["a", "-t\(sevenZipCompoundTar ? "tar" : Self.sevenZipType(format))", "-y", "-bsp1", "-bso1"]
        if manifest.included.contains(where: \.isSymbolicLink) {
            // 7zz 默认把链接写成目标内容；-snl 才会按链接条目保存。
            guard !format.isSingleStream else {
                throw ArchiveError.unsupportedOperation("\(format.displayName) 不支持保存符号链接，请改用 ZIP、TAR 或 7z。")
            }
            arguments.append("-snl")
        }
        if capabilities?.levelRange != nil {
            arguments.append("-mx=\(options.compressionLevel)")
        }
        if let password = options.password, !password.isEmpty, capabilities?.supportsPassword == true {
            // 7zz 只有在看到 -p 时才加密；密码本身经 stdin 传入，不进 argv。
            arguments.append("-p")
            if format == .zip {
                arguments.append("-mem=AES256")
            } else if format == .sevenZip, options.encryptHeaders {
                arguments.append("-mhe=on")
            }
        }
        if capabilities?.supportsSolid == true {
            arguments.append(options.solid ? "-ms=on" : "-ms=off")
        }
        // 只接受能力表内的精确档位，避免把 16 MiB 误传成 bzip2 的块大小（越界会失败）。
        if let sizes = capabilities?.dictionaryOptions, sizes.contains(options.dictionarySizeBytes) {
            arguments.append("-md=\(Self.sevenZipSize(options.dictionarySizeBytes))")
        }
        if capabilities?.supportsThreads == true, options.threadCount > 0 {
            arguments.append("-mmt=\(options.threadCount)")
        }
        if capabilities?.supportsVolumes == true, options.volumeSizeBytes > 0 {
            arguments.append("-v\(options.volumeSizeBytes)b")
        }
        let tarURL = stagingURL.appendingPathComponent("archive.tar")
        arguments.append(sevenZipCompoundTar ? tarURL.path : temporaryURL.path)
        arguments.append("--")
        if format.isSingleStream {
            // 单流格式必须指向具体文件，不能用容器根目录名。
            arguments.append(manifest.included[0].relativePath)
        } else {
            let rootNames = Set(manifest.included.map { $0.relativePath.split(separator: "/").first.map(String.init) ?? $0.relativePath })
            arguments.append(contentsOf: rootNames.sorted())
        }

        let estimator = ArchiveProgressEstimator()
        let parser = SevenZipProgressParser()
        let result = try await processRunner.run(
            executableURL: executableURL,
            arguments: arguments,
            standardInput: Self.passwordInput(options.password),
            captureStandardOutput: false,
            currentDirectoryURL: payloadURL,
            onStandardOutput: { data in
                let fraction = parser.consume(data)
                if fraction > 0 { onProgress?(estimator.update(sevenZipCompoundTar ? fraction * 0.5 : fraction)) }
                return true
            }
        )
        try Task.checkCancellation()
        guard result.exitCode == 0 else { throw Self.mapFailure(result) }

        if sevenZipCompoundTar, let filter = compoundFilter {
            let compressArguments = [
                "a", "-t\(filter.rawValue)", "-y", "-bsp1", "-bso1",
                "-mx=\(options.compressionLevel)",
                temporaryURL.path, "--", tarURL.lastPathComponent
            ]
            let compressed = try await processRunner.run(
                executableURL: executableURL,
                arguments: compressArguments,
                captureStandardOutput: false,
                currentDirectoryURL: stagingURL,
                onStandardOutput: { data in
                    let fraction = parser.consume(data)
                    if fraction > 0 { onProgress?(estimator.update(0.5 + fraction * 0.45)) }
                    return true
                }
            )
            try Task.checkCancellation()
            guard compressed.exitCode == 0 else { throw Self.mapFailure(compressed) }
        }
        onProgress?(estimator.update(0.95))

        let producedURLs = try Self.producedURLs(temporaryPrefix: temporaryURL.lastPathComponent, in: outputDirectory)
        guard !producedURLs.isEmpty else { throw ArchiveError.corruptedArchive }
        var finalURLs: [URL] = []
        do {
            for produced in producedURLs {
                let suffix = String(produced.lastPathComponent.dropFirst(temporaryURL.lastPathComponent.count))
                let finalURL = outputDirectory.appendingPathComponent(outputURL.lastPathComponent + suffix)
                guard !fileManager.fileExists(atPath: finalURL.path) else { throw ArchiveError.collision(finalURL.lastPathComponent) }
                try fileManager.moveItem(at: produced, to: finalURL)
                finalURLs.append(finalURL)
            }
        } catch {
            for url in finalURLs { try? fileManager.removeItem(at: url) }
            throw error
        }
        finalURLs.sort { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }

        var tested = false
        if options.testAfterCreation, let first = finalURLs.first {
            try await testArchive(at: first, password: options.password, onProgress: onProgress)
            tested = true
        }
        onProgress?(ArchiveProgress(fractionCompleted: 1, estimatedSecondsRemaining: 0))
        return ArchiveCreationResult(outputURLs: finalURLs, manifest: manifest, tested: tested)
    }

    public func testArchive(at url: URL, password: String?, onProgress: ArchiveProgressHandler?) async throws {
        if StreamFilterEngine.context(for: url) != nil {
            return try await filterEngine.testArchive(at: url, password: password, onProgress: onProgress)
        }
        let resolvedURL = try Self.resolveVolumeSet(for: url)
        let estimator = ArchiveProgressEstimator()
        let parser = SevenZipProgressParser()
        let arguments = ["t", "-y", "-bsp1", "-bso1", "--", resolvedURL.path]
        let result = try await processRunner.run(
            executableURL: executableURL,
            arguments: arguments,
            standardInput: Self.passwordInput(password),
            captureStandardOutput: false,
            onStandardOutput: { data in
                let fraction = parser.consume(data)
                if fraction > 0 { onProgress?(estimator.update(fraction)) }
                return true
            }
        )
        try Task.checkCancellation()
        guard result.exitCode == 0 else { throw Self.mapFailure(result) }
        onProgress?(estimator.finish())
    }

    public func checksum(at url: URL, onProgress: ArchiveProgressHandler?) async throws -> ArchiveChecksumResult {
        try await checksumService.checksum(at: url, onProgress: onProgress)
    }

    public func checksum(
        at url: URL,
        algorithms: [ArchiveHashAlgorithm],
        onProgress: ArchiveProgressHandler?
    ) async throws -> ArchiveChecksumResult {
        let requested = Set(algorithms)
        // SHA-256/CRC32 走自带的流式计算，保留逐块进度；只有需要额外算法时才调用 7zz。
        if requested.isEmpty || requested.isSubset(of: [.sha256, .crc32]) {
            let base = try await checksumService.checksum(at: url, onProgress: onProgress)
            return ArchiveChecksumResult(
                byteCount: base.byteCount,
                sha256: base.sha256,
                crc32: base.crc32,
                values: base.values.filter { requested.isEmpty || requested.contains($0.key) }
            )
        }
        onProgress?(ArchiveProgress(fractionCompleted: 0))
        let report = try await ArchiveHashService(executableURL: executableURL).hashes(at: url)
        guard let sha256 = report.values[.sha256], let crc32 = report.values[.crc32] else {
            throw ArchiveError.invalidListing
        }
        onProgress?(ArchiveProgress(fractionCompleted: 1))
        return ArchiveChecksumResult(
            byteCount: report.byteCount,
            sha256: sha256.lowercased(),
            crc32: crc32.uppercased(),
            values: report.values.filter { requested.contains($0.key) }
        )
    }

    public func applyMutation(
        _ mutation: ArchiveMutation,
        to archiveURL: URL,
        password: String?
    ) async throws -> ArchiveMutationResult {
        let fileManager = FileManager.default
        let values = try? archiveURL.resourceValues(forKeys: [.isRegularFileKey])
        guard values?.isRegularFile == true else { throw ArchiveError.fileNotFound }
        guard let format = ArchiveFormat.detect(from: archiveURL),
              !ArchiveFormat.isCompoundTar(at: archiveURL),
              [ArchiveFormat.zip, .tar, .sevenZip].contains(format) else {
            throw ArchiveError.unsupportedOperation("只有 ZIP、TAR、7z 归档支持局部修改；其他格式请解压后重新创建。")
        }
        let parent = archiveURL.deletingLastPathComponent()
        guard !Self.hasExistingVolumes(for: archiveURL, in: parent) else {
            throw ArchiveError.unsupportedOperation("分卷归档不支持局部修改")
        }
        let existing = try await listArchive(at: archiveURL, password: password)
        let existingPaths = Set(existing.map { $0.path.precomposedStringWithCanonicalMapping.lowercased() })

        // 所有修改都落在同目录的临时副本上，成功后再原子替换，避免中途失败损坏原归档。
        let workingDirectory = parent.appendingPathComponent(
            ".JuanshuMutate-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString)",
            isDirectory: true
        )
        try fileManager.createDirectory(at: workingDirectory, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: workingDirectory) }
        let workingURL = workingDirectory.appendingPathComponent(archiveURL.lastPathComponent)
        try fileManager.copyItem(at: archiveURL, to: workingURL)

        switch mutation {
        case .delete(let paths):
            let normalized = try Self.normalizedPaths(paths)
            for path in normalized where !existingPaths.contains(path.precomposedStringWithCanonicalMapping.lowercased()) {
                throw ArchiveError.unsupportedOperation("归档中没有条目：\(path)")
            }
            try await runMutation(
                ["d", "-y", "-bsp1", "-bso1", "-spd", "--", workingURL.path] + normalized.sorted(),
                password: password
            )
        case .rename(let path, let destination):
            let source = try ArchivePathValidator.normalizedArchivePath(path)
            let target = try ArchivePathValidator.normalizedArchivePath(destination)
            guard existingPaths.contains(source.precomposedStringWithCanonicalMapping.lowercased()) else {
                throw ArchiveError.unsupportedOperation("归档中没有条目：\(source)")
            }
            guard !existingPaths.contains(target.precomposedStringWithCanonicalMapping.lowercased()) else {
                throw ArchiveError.collision(target)
            }
            try await runMutation(
                ["rn", "-y", "-bsp1", "-bso1", "-spd", "--", workingURL.path, source, target],
                password: password
            )
        case .add(let files, let paths):
            guard !files.isEmpty else { throw ArchiveError.fileNotFound }
            guard paths.isEmpty || paths.count == files.count else {
                throw ArchiveError.unsupportedOperation("添加文件时，目标路径的数量必须与输入文件一致")
            }
            let payloadURL = workingDirectory.appendingPathComponent("payload", isDirectory: true)
            try fileManager.createDirectory(at: payloadURL, withIntermediateDirectories: true)
            var staged: [String] = []
            var seen = Set<String>()
            var containsSymlink = false

            for (index, file) in files.enumerated() {
                let base = try ArchivePathValidator.normalizedArchivePath(paths.isEmpty ? file.lastPathComponent : paths[index])
                let manifest = try ArchiveCreationEnumerator.enumerate(inputURLs: [file], rules: .privacyDefaults)
                guard manifest.includedFileCount > 0 else { throw ArchiveError.allFilesFiltered }
                let fileValues = try file.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                let isDirectoryInput = fileValues.isDirectory == true && fileValues.isSymbolicLink != true

                for item in manifest.included.sorted(by: { $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending }) {
                    let components = item.relativePath.split(separator: "/").map(String.init)
                    let candidate = isDirectoryInput && components.count > 1
                        ? ([base] + Array(components.dropFirst())).joined(separator: "/")
                        : base
                    let target = try ArchivePathValidator.normalizedArchivePath(candidate)
                    let folded = target.precomposedStringWithCanonicalMapping.lowercased()
                    guard seen.insert(folded).inserted else { throw ArchiveError.caseInsensitiveCollision(target) }

                    let destination = payloadURL.appendingPathComponent(target)
                    try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                    if item.isSymbolicLink {
                        guard let linkTarget = item.symbolicLinkTarget else { throw ArchiveError.corruptedArchive }
                        try ArchivePathValidator.validateSymbolicLinkTarget(
                            linkTarget,
                            relativeToParent: target.split(separator: "/").dropLast().map(String.init),
                            path: target
                        )
                        try fileManager.createSymbolicLink(atPath: destination.path, withDestinationPath: linkTarget)
                        containsSymlink = true
                    } else if item.isDirectory {
                        try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
                    } else {
                        try Self.copyOrClone(from: item.url, to: destination)
                    }
                    staged.append(target)
                }
            }

            var arguments = ["u", "-y", "-bsp1", "-bso1", "-spd"]
            if containsSymlink { arguments.append("-snl") }
            arguments.append(contentsOf: ["--", workingURL.path])
            arguments.append(contentsOf: staged.sorted())
            try await runMutation(arguments, password: password, currentDirectoryURL: payloadURL)
        }

        try Task.checkCancellation()
        let updated: [ArchiveEntry]
        do { updated = try await listArchive(at: workingURL, password: password) }
        catch ArchiveError.emptyArchive { updated = [] }
        guard let replaced = try fileManager.replaceItemAt(
            archiveURL, withItemAt: workingURL, backupItemName: nil, options: []
        ) else { throw ArchiveError.corruptedArchive }
        return ArchiveMutationResult(url: replaced, entries: updated)
    }

    private func runMutation(
        _ arguments: [String],
        password: String?,
        currentDirectoryURL: URL? = nil
    ) async throws {
        let result = try await processRunner.run(
            executableURL: executableURL,
            arguments: arguments,
            standardInput: Self.passwordInput(password),
            captureStandardOutput: false,
            currentDirectoryURL: currentDirectoryURL,
            onStandardOutput: { _ in true }
        )
        try Task.checkCancellation()
        guard result.exitCode == 0 else { throw Self.mapFailure(result) }
    }

    private static func normalizedPaths(_ paths: [String]) throws -> [String] {
        guard !paths.isEmpty else { throw ArchiveError.fileNotFound }
        var seen = Set<String>()
        return try paths.map { path in
            let normalized = try ArchivePathValidator.normalizedArchivePath(path)
            let folded = normalized.precomposedStringWithCanonicalMapping.lowercased()
            guard seen.insert(folded).inserted else { throw ArchiveError.caseInsensitiveCollision(normalized) }
            return normalized
        }
    }

    private static func copyOrClone(from source: URL, to destination: URL) throws {
        let status = source.path.withCString { sourcePath in
            destination.path.withCString { destinationPath in
                clonefile(sourcePath, destinationPath, 0)
            }
        }
        if status == 0 { return }
        try FileManager.default.copyItem(at: source, to: destination)
    }

    private static func producedURLs(temporaryPrefix: String, in directory: URL) throws -> [URL] {
        let contents = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        return contents.filter { $0.lastPathComponent == temporaryPrefix || $0.lastPathComponent.hasPrefix(temporaryPrefix + ".") }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    private static func hasExistingVolumes(for outputURL: URL, in directory: URL) -> Bool {
        guard let contents = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return false }
        let prefix = outputURL.lastPathComponent + "."
        return contents.contains { name in
            let suffix = String(name.dropFirst(prefix.count))
            return name.hasPrefix(prefix) && suffix.count == 3 && suffix.allSatisfy(\.isNumber)
        }
    }

    private static func sevenZipSize(_ bytes: UInt64) -> String {
        if bytes >= 1024 * 1024 * 1024 { return "\(max(1, bytes / (1024 * 1024 * 1024)))g" }
        if bytes >= 1024 * 1024 { return "\(max(1, bytes / (1024 * 1024)))m" }
        return "\(max(1, bytes / 1024))k"
    }

    private static func sevenZipType(_ format: ArchiveFormat) -> String {
        switch format {
        case .zip: "zip"
        case .tar: "tar"
        case .sevenZip: "7z"
        // 只读格式不会走到创建路径；isCreatable 守卫已在入口拦截。
        default: format.rawValue
        }
    }

    /// 密码只经 stdin 送入 7zz 的交互提示，绝不拼进 argv（argv 对同机所有进程可见）。
    /// 读取类命令（l/x/t）不传 `-p`，7zz 遇到加密归档自行提示并从 stdin 读取；
    /// 创建命令传裸 `-p` 触发加密，密码同样从 stdin 读取。
    static func passwordInput(_ password: String?) -> Data? {
        guard let password, !password.isEmpty else { return nil }
        return Data((password + "\n").utf8)
    }

    static func mapFailure(_ result: ProcessResult) -> ArchiveError {
        let message = (result.standardErrorText + "\n" + result.standardOutputText).lowercased()
        if message.contains("break signaled") {
            return .passwordRequired
        }
        if message.contains("wrong password") || message.contains("can't open encrypted archive") || message.contains("can not open encrypted archive") || message.contains("encrypted archive") && message.contains("password") {
            return .incorrectPassword
        }
        if message.contains("no space left") || message.contains("disk full") {
            return .insufficientDiskSpace
        }
        if message.contains("data error") || message.contains("unexpected end") || message.contains("headers error") || message.contains("crc failed") || message.contains("can not open the file as archive") || message.contains("cannot open the file as archive") || message.contains("is not archive") {
            return .corruptedArchive
        }
        if message.contains("unsupported") || message.contains("not implemented") {
            return .unsupportedFormat
        }
        return .processFailed(result.exitCode, result.standardErrorText.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

final class PreviewFileWriter: @unchecked Sendable {
    private let lock = NSLock()
    private let handle: FileHandle
    private let maximumSize: UInt64
    private var size: UInt64 = 0
    private var failure: (any Error)?

    init(destinationURL: URL, maximumSize: UInt64) throws {
        FileManager.default.createFile(atPath: destinationURL.path, contents: nil)
        self.handle = try FileHandle(forWritingTo: destinationURL)
        self.maximumSize = maximumSize
    }

    func append(_ data: Data) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard failure == nil else { return false }
        guard UInt64(data.count) <= maximumSize - size else {
            failure = ArchiveError.sizeLimitExceeded
            return false
        }
        do {
            try handle.write(contentsOf: data)
            size += UInt64(data.count)
            return true
        } catch {
            failure = error
            return false
        }
    }

    func finish() throws {
        lock.lock()
        defer { lock.unlock() }
        try? handle.close()
        if let failure { throw failure }
    }
}
