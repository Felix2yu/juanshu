import AppKit
import Combine
import Foundation
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications
import ArchiveCore
import ArchiveEngine
import PreviewKit

public enum ArchiveOperationKind: String, Sendable, Identifiable {
    case create
    case extract
    case test
    case checksum
    case grep
    case entryHash
    case diff
    case convert

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .create: "创建归档"
        case .extract: "解压"
        case .test: "完整性测试"
        case .checksum: "哈希校验"
        case .grep: "归档内搜索"
        case .entryHash: "条目哈希清单"
        case .diff: "归档比较"
        case .convert: "转换格式"
        }
    }
}

public struct ArchiveOperationDescriptor: Identifiable, Sendable {
    public enum Status: String, Sendable {
        case waiting
        case running
        case completed
        case failed
        case cancelled

        public var displayName: String {
            switch self {
            case .waiting: "等待中"
            case .running: "进行中"
            case .completed: "已完成"
            case .failed: "失败"
            case .cancelled: "已取消"
            }
        }
    }

    public let id: UUID
    public let kind: ArchiveOperationKind
    public var title: String
    public var status: Status
    public var progress: Double
    public var secondaryProgress: Double?
    public var estimatedSecondsRemaining: TimeInterval?
    public var detail: String?

    public init(id: UUID = UUID(), kind: ArchiveOperationKind, title: String) {
        self.id = id
        self.kind = kind
        self.title = title
        self.status = .waiting
        self.progress = 0
    }
}

public enum SeparateCreationCollisionPolicy: String, CaseIterable, Identifiable, Sendable {
    case autoRename
    case skip
    case ask

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .autoRename: "自动编号"
        case .skip: "跳过"
        case .ask: "询问"
        }
    }
}

public struct SeparateCreationFailure: Identifiable, Sendable {
    public let id = UUID()
    public let inputURL: URL
    public let message: String

    public init(inputURL: URL, message: String) {
        self.inputURL = inputURL
        self.message = message
    }
}

public struct SeparateCreationResult: Sendable {
    public let createdURLs: [URL]
    public let skippedInputs: [URL]
    public let failures: [SeparateCreationFailure]

    public init(createdURLs: [URL], skippedInputs: [URL], failures: [SeparateCreationFailure]) {
        self.createdURLs = createdURLs
        self.skippedInputs = skippedInputs
        self.failures = failures
    }
}

@MainActor
public final class AppModel: ObservableObject {
    public static let shared = AppModel()

    private let engine: any ArchiveEngine
    private let extractor: ArchiveExtractor
    public let previewStore: ArchivePreviewStore
    public let settings: AppSettings
    /// 多窗口共享同一个内存密码库；退出应用时统一清零。
    public static let sharedPasswordStore = PasswordSessionStore()
    public let passwordStore = AppModel.sharedPasswordStore

    @Published public private(set) var snapshot: ArchiveSnapshot?
    @Published public private(set) var filenameEncoding: ArchiveFilenameEncoding = .auto
    /// 逐层下钻的嵌套归档路径；最后一个即当前打开的归档。
    @Published public private(set) var nestedArchives: [URL] = []
    private var rootArchiveURL: URL?
    @Published public private(set) var isLoading = false
    @Published public var errorMessage: String?
    @Published public var lastSuccessMessage: String?
    @Published public private(set) var needsPassword = false
    @Published public private(set) var passwordError: String?
    @Published public private(set) var operations: [ArchiveOperationDescriptor] = []
    @Published public var extractionResult: ExtractionResult?
    @Published public private(set) var creationResult: ArchiveCreationResult?
    @Published public private(set) var checksumResult: ArchiveChecksumResult?
    @Published public private(set) var grepResult: ArchiveGrepResult?
    @Published public private(set) var entryDigests: [ArchiveEntryDigest]?
    @Published public private(set) var diffResult: ArchiveDiffResult?
    @Published public var showDiffSheet = false
    @Published public private(set) var pendingDiffURL: URL?
    @Published public private(set) var needsDiffPassword = false
    @Published public private(set) var diffPasswordError: String?
    @Published public private(set) var separateCreationResult: SeparateCreationResult?
    @Published public var showNewArchive = false
    @Published public var newArchiveInputURLs: [URL] = []
    @Published public var showSettings = false
    @Published public var showFinderGuide: Bool
    @Published public var recentURLs: [URL] = []

    public private(set) var pendingArchiveURL: URL?
    private var openTask: Task<Void, Never>?
    private var operationTasks: [UUID: Task<Void, Never>] = [:]
    private var queuedOperations: [QueuedOperation] = []
    private var activeOperationID: UUID?
    private var previewRequest: PreviewRequest?
    private var openEntryRequest: PreviewRequest?
    private var openEntryTask: Task<Void, Never>?
    private var openEntryGeneration = UUID()
    private var openedEntryURLs: [String: URL] = [:]
    private var openedDirectories: Set<URL> = []
    private var pendingSmartExtract: PendingSmartExtract?
    @Published public private(set) var isOpeningEntry = false
    private var openGeneration = UUID()
    private let recentKey = "JuanshuRecentArchives"
    private let finderGuideKey = "JuanshuFinderGuideShown"

    public init(settings: AppSettings = .shared) {
        let engine = SevenZipEngine()
        self.engine = engine
        self.extractor = ArchiveExtractor(engine: engine)
        self.previewStore = ArchivePreviewStore(engine: engine)
        self.settings = settings
        self.showFinderGuide = !UserDefaults.standard.bool(forKey: finderGuideKey)
        Self.cleanupStaleOpenedFiles()
        loadRecent()
    }

    /// 启动时清理上次崩溃或取消遗留的临时打开副本（保留最近 7 天内仍在使用的目录）。
    private static func cleanupStaleOpenedFiles() {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("Juanshu", isDirectory: true)
            .appendingPathComponent("Opened", isDirectory: true)
        _ = ArchiveTemporaryCleanup.cleanupStaleDirectories(in: root)
    }

    public var isExtracting: Bool {
        operations.contains { $0.kind == .extract && $0.status == .running }
    }

    public var activeOperation: ArchiveOperationDescriptor? {
        operations.first { $0.status == .running }
    }

    public var waitingOperationCount: Int {
        operations.filter { $0.status == .waiting }.count
    }

    public func open(_ url: URL) {
        if nestedArchives.last != url {
            nestedArchives = []
            rootArchiveURL = url
        }
        // 分卷缺失直接给出明确提示，不必等 7zz 报晦涩的归档错误。
        if let volumeSet = ArchiveVolumeSet.detect(for: url), volumeSet.isVolumeSet, !volumeSet.missingVolumes.isEmpty {
            pendingArchiveURL = url
            errorMessage = ArchiveError.missingVolumes(volumeSet.missingVolumes).localizedDescription
            return
        }
        let resolvedURL = ArchiveVolumeSet.canonicalURL(for: url)
        ArchiveExtractor.cleanupStaging(in: resolvedURL.deletingLastPathComponent())
        openTask?.cancel()
        openEntryTask?.cancel()
        openEntryGeneration = UUID()
        openEntryRequest = nil
        isOpeningEntry = false
        openGeneration = UUID()
        let generation = openGeneration
        previewRequest = nil
        previewStore.cleanup()
        snapshot = nil
        extractionResult = nil
        errorMessage = nil
        needsPassword = false
        passwordError = nil
        pendingArchiveURL = resolvedURL
        openTask = Task { [weak self] in
            await self?.loadArchive(at: resolvedURL, password: nil, generation: generation, tryCachedPasswords: true)
        }
    }

    public func close() {
        openTask?.cancel()
        cancelAllOperations()
        openEntryTask?.cancel()
        openEntryGeneration = UUID()
        openEntryRequest = nil
        isOpeningEntry = false
        openGeneration = UUID()
        openTask = nil
        pendingArchiveURL = nil
        snapshot = nil
        extractionResult = nil
        needsPassword = false
        passwordError = nil
        errorMessage = nil
        sessionPassword?.zeroize()
        sessionPassword = nil
        previewRequest = nil
        previewStore.cleanup()
        nestedArchives = []
        rootArchiveURL = nil
        pendingSmartExtract = nil
        pendingDiffURL = nil
        needsDiffPassword = false
        diffPasswordError = nil
        showDiffSheet = false
        cleanupOpenedFiles()
    }

    /// 退出前调用：先取消所有操作，再真正等待每个子进程的 Task 收尾，
    /// 避免 App 已退出而 7zz 仍在写文件、staging 目录残留。
    public func shutdown() async {
        let currentOpenTask = openTask
        currentOpenTask?.cancel()
        openEntryTask?.cancel()
        openEntryGeneration = UUID()
        let tasks = cancelAllOperations()
        for task in tasks { await task.value }
        if let currentOpenTask { await currentOpenTask.value }
        cleanupAllKnownStagingDirectories()
        passwordStore.clear()
        close()
    }

    /// 立即清空会话密码库并覆写内存中的密码字节。
    public func clearSessionPasswords() {
        passwordStore.clear()
        sessionPassword?.zeroize()
        sessionPassword = nil
    }

    public var hasActiveOperations: Bool {
        if !operationTasks.isEmpty || !queuedOperations.isEmpty { return true }
        if let openTask, !openTask.isCancelled { return true }
        return false
    }

    private func cleanupAllKnownStagingDirectories() {
        var directories: [URL] = []
        if let pendingArchiveURL { directories.append(pendingArchiveURL.deletingLastPathComponent()) }
        if let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first {
            directories.append(downloads)
        }
        if let custom = settings.customDestination { directories.append(custom) }
        for directory in Set(directories) {
            ArchiveExtractor.cleanupStaging(in: directory)
        }
    }

    /// 切换文件名编码并重新读取当前归档目录，列表与后续解压会使用同一套编码映射。
    public func changeFilenameEncoding(_ encoding: ArchiveFilenameEncoding) {
        guard settings.filenameEncoding != encoding else { return }
        settings.filenameEncoding = encoding
        guard let url = pendingArchiveURL else { return }
        openTask?.cancel()
        openGeneration = UUID()
        let generation = openGeneration
        let password = sessionPassword?.reveal()
        openTask = Task { [weak self] in
            await self?.loadArchive(at: url, password: password, generation: generation)
        }
    }

    public func retryWithPassword(_ password: String) {
        if let request = pendingSmartExtract {
            passwordError = nil
            Task { [weak self] in
                guard let self else { return }
                do {
                    try await self.runSmartExtract(request, password: password)
                } catch is CancellationError {
                    return
                } catch let error as ArchiveError where error == .incorrectPassword || error == .passwordRequired {
                    self.passwordError = L("密码不正确，请重试。")
                } catch {
                    self.failSmartExtract(error, request: request)
                }
            }
            return
        }
        guard let url = pendingArchiveURL else { return }
        openTask?.cancel()
        openGeneration = UUID()
        let generation = openGeneration
        openTask = Task { [weak self] in
            await self?.loadArchive(at: url, password: password, generation: generation)
        }
    }

    public func cancelPasswordPrompt() {
        openTask?.cancel()
        openGeneration = UUID()
        pendingSmartExtract = nil
        needsPassword = false
        passwordError = nil
        pendingArchiveURL = nil
        isLoading = false
    }

    public func makeExtractionPlan(
        destinationDirectory: URL? = nil,
        selectedPaths: [String]? = nil
    ) throws -> ExtractionPlan? {
        guard let snapshot else { return nil }
        let requested = selectedPaths.map { Set($0) }
        let entries = requested == nil ? snapshot.entries : snapshot.entries.filter { requested!.contains($0.enginePath) }
        guard !entries.isEmpty else { return nil }
        return try ExtractionPlanner.plan(
            archiveURL: snapshot.url,
            entries: entries,
            destinationDirectory: destinationDirectory ?? settings.destination(for: snapshot.url)
        )
    }

    public func completeFinderGuide() {
        UserDefaults.standard.set(true, forKey: finderGuideKey)
        showFinderGuide = false
    }

    public func extract(
        collisionPolicy: ArchiveExtractor.CollisionPolicy = .keepBoth,
        options: ArchiveExtractionOptions = .default,
        destinationDirectory: URL? = nil,
        selectedPaths: [String]? = nil
    ) {
        guard let snapshot, !isExtracting else { return }
        let archiveURL = snapshot.url
        let entries = snapshot.entries
        let password = snapshot.isEncrypted ? sessionPassword?.reveal() : nil
        let destination = destinationDirectory ?? settings.destination(for: archiveURL)
        errorMessage = nil
        extractionResult = nil
        let title = selectedPaths == nil ? archiveURL.lastPathComponent : "\(archiveURL.lastPathComponent)（选中 \(selectedPaths!.count) 项）"
        enqueueOperation(kind: .extract, title: title) { [weak self] progress in
            guard let self else { throw CancellationError() }
            let result = try await self.extractor.extract(
                archiveURL: archiveURL,
                entries: entries,
                password: password,
                destinationDirectory: destination,
                collisionPolicy: collisionPolicy,
                options: options,
                selectedPaths: selectedPaths,
                onProgress: progress
            )
            self.extractionResult = result
            if result.isPartial {
                self.lastSuccessMessage = L("已保留可用文件，") + "\(result.failedPaths.count) " + L("个损坏条目未能解压")
            } else if self.settings.revealAfterExtraction {
                self.reveal(result.finalURL)
            }
        }
    }

    public func cancelExtraction() {
        guard let operation = operations.first(where: { $0.kind == .extract && $0.status == .running }) else { return }
        cancelOperation(operation.id)
    }

    @discardableResult
    public func enqueueCreation(
        format: ArchiveFormat,
        inputURLs: [URL],
        outputURL: URL,
        options: ArchiveCreationOptions,
        openAfterCreation: Bool = true
    ) -> UUID {
        enqueueOperation(kind: .create, title: outputURL.lastPathComponent) { [weak self] progress in
            guard let self else { throw CancellationError() }
            let result = try await self.engine.createArchive(
                format: format,
                inputURLs: inputURLs,
                outputURL: outputURL,
                options: options,
                onProgress: progress
            )
            self.creationResult = result
            self.lastSuccessMessage = "已创建 \(result.outputURLs.count) 个归档文件"
            if openAfterCreation, let first = result.outputURLs.first {
                self.open(first)
            }
        }
    }

    /// 批量单独压缩：每个输入分别生成一个独立归档；单项失败继续处理其余项目，取消时保留已完成结果。
    @discardableResult
    public func enqueueSeparateCreation(
        format: ArchiveFormat = .zip,
        inputURLs: [URL],
        destinationDirectory: URL? = nil,
        collisionPolicy: SeparateCreationCollisionPolicy = .autoRename,
        options: ArchiveCreationOptions? = nil
    ) -> UUID {
        guard !inputURLs.isEmpty else { return UUID() }
        let effectiveOptions = options ?? ArchiveCreationOptions(
            compressionLevel: settings.compressionLevel,
            testAfterCreation: true
        )
        let total = inputURLs.count
        let operationID = UUID()
        separateCreationResult = nil
        errorMessage = nil
        let title = "\(L("分别压缩")) \(total) \(L("项"))"
        return enqueueOperation(kind: .create, title: title, operationID: operationID) { [weak self] progress in
            guard let self else { throw CancellationError() }
            var created: [URL] = []
            var skipped: [URL] = []
            var failures: [SeparateCreationFailure] = []
            for (index, input) in inputURLs.enumerated() {
                if Task.isCancelled {
                    self.recordSeparateCreation(created: created, skipped: skipped, failures: failures)
                    throw CancellationError()
                }
                let itemTitle = input.lastPathComponent
                self.updateOperation(operationID) { operation in
                    operation.detail = "\(index + 1)/\(total) · \(itemTitle)"
                    operation.secondaryProgress = 0
                }
                do {
                    let output = try self.resolveSeparateOutput(
                        input: input,
                        format: format,
                        destinationDirectory: destinationDirectory,
                        collisionPolicy: collisionPolicy
                    )
                    guard let output else {
                        skipped.append(input)
                        progress(ArchiveProgress(fractionCompleted: Double(index + 1) / Double(total)))
                        self.updateOperation(operationID) {
                            $0.detail = "\(index + 1)/\(total) · \(itemTitle) · \(L("跳过"))"
                            $0.secondaryProgress = 1
                        }
                        continue
                    }
                    let itemProgress: ArchiveProgressHandler = { [weak self] itemProgress in
                        Task { @MainActor in
                            self?.updateOperation(operationID) {
                                $0.secondaryProgress = itemProgress.fractionCompleted
                            }
                        }
                    }
                    let result = try await self.engine.createArchive(
                        format: format,
                        inputURLs: [input],
                        outputURL: output,
                        options: effectiveOptions,
                        onProgress: itemProgress
                    )
                    created.append(contentsOf: result.outputURLs)
                } catch is CancellationError {
                    self.recordSeparateCreation(created: created, skipped: skipped, failures: failures)
                    throw CancellationError()
                } catch let error as ArchiveError where error == .cancelled {
                    self.recordSeparateCreation(created: created, skipped: skipped, failures: failures)
                    throw CancellationError()
                } catch {
                    failures.append(SeparateCreationFailure(inputURL: input, message: error.localizedDescription))
                }
                progress(ArchiveProgress(fractionCompleted: Double(index + 1) / Double(total)))
                self.updateOperation(operationID) { operation in
                    operation.detail = "\(index + 1)/\(total) · \(itemTitle)"
                    operation.secondaryProgress = 1
                }
            }
            self.recordSeparateCreation(created: created, skipped: skipped, failures: failures)
            if !failures.isEmpty {
                let details = failures.map { "\($0.inputURL.lastPathComponent)：\($0.message)" }.joined(separator: "\n")
                throw ArchiveError.unsupportedOperation(L("部分项目未能压缩：") + "\n" + details)
            }
        }
    }

    /// 保存分别压缩的阶段性结果，并立即提示已完成项（包括取消时保留的结果）。
    private func recordSeparateCreation(
        created: [URL],
        skipped: [URL],
        failures: [SeparateCreationFailure]
    ) {
        separateCreationResult = SeparateCreationResult(
            createdURLs: created, skippedInputs: skipped, failures: failures
        )
        guard !created.isEmpty || !skipped.isEmpty else { return }
        var summary = "\(L("已创建")) \(created.count) \(L("个归档"))"
        if !skipped.isEmpty { summary += "，" + "\(L("跳过")) \(skipped.count) \(L("项"))" }
        lastSuccessMessage = summary
    }

    private func resolveSeparateOutput(
        input: URL,
        format: ArchiveFormat,
        destinationDirectory: URL?,
        collisionPolicy: SeparateCreationCollisionPolicy
    ) throws -> URL? {
        let directory = destinationDirectory ?? input.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let isDirectory = (try? input.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        let base = isDirectory
            ? input.lastPathComponent
            : input.deletingPathExtension().lastPathComponent
        let candidate = directory.appendingPathComponent(base).appendingPathExtension(format.fileExtension)
        guard FileManager.default.fileExists(atPath: candidate.path) else { return candidate }
        switch collisionPolicy {
        case .autoRename:
            return ExtractionPlanner.uniqueURL(for: candidate)
        case .skip:
            return nil
        case .ask:
            switch askCollisionResolution(for: candidate) {
            case .replace:
                try FileManager.default.trashItem(at: candidate, resultingItemURL: nil)
                return candidate
            case .skip:
                return nil
            case .cancelAll:
                throw CancellationError()
            }
        }
    }

    private enum CollisionDecision {
        case replace, skip, cancelAll
    }

    private func askCollisionResolution(for url: URL) -> CollisionDecision {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L("归档已存在")
        alert.informativeText = String(format: L("“%@”已存在。要替换、跳过，还是取消剩余项目？"), url.lastPathComponent)
        alert.addButton(withTitle: L("替换"))
        alert.addButton(withTitle: L("跳过"))
        alert.addButton(withTitle: L("取消剩余"))
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .replace
        case .alertSecondButtonReturn: return .skip
        default: return .cancelAll
        }
    }

    @discardableResult
    public func enqueueTest(at url: URL, password: String? = nil) -> UUID {
        enqueueOperation(kind: .test, title: url.lastPathComponent) { [weak self] progress in
            guard let self else { throw CancellationError() }
            try await self.engine.testArchive(at: url, password: password, onProgress: progress)
            self.lastSuccessMessage = "完整性测试通过：\(url.lastPathComponent)"
        }
    }

    @discardableResult
    public func enqueueChecksum(at url: URL, algorithms: [ArchiveHashAlgorithm] = []) -> UUID {
        checksumResult = nil
        return enqueueOperation(kind: .checksum, title: url.lastPathComponent) { [weak self] progress in
            guard let self else { throw CancellationError() }
            let result = try await self.engine.checksum(at: url, algorithms: algorithms, onProgress: progress)
            self.checksumResult = result
        }
    }

    @discardableResult
    public func enqueueGrep(
        pattern: String,
        isRegularExpression: Bool = false,
        isCaseSensitive: Bool = false,
        maxMatches: Int = 500
    ) -> UUID {
        guard let snapshot else { return UUID() }
        let url = snapshot.url
        let entries = snapshot.entries
        let password = snapshot.isEncrypted ? sessionPassword?.reveal() : nil
        let options = ArchiveGrepOptions(
            pattern: pattern,
            isRegularExpression: isRegularExpression,
            isCaseSensitive: isCaseSensitive,
            maxMatches: maxMatches
        )
        grepResult = nil
        return enqueueOperation(kind: .grep, title: "\(url.lastPathComponent) · \(pattern)") { [weak self] progress in
            guard let self else { throw CancellationError() }
            self.grepResult = try await self.engine.grep(
                at: url, password: password, entries: entries, options: options, onProgress: progress
            )
        }
    }

    @discardableResult
    public func enqueueEntryDigests() -> UUID {
        guard let snapshot else { return UUID() }
        let url = snapshot.url
        let entries = snapshot.entries
        let password = snapshot.isEncrypted ? sessionPassword?.reveal() : nil
        entryDigests = nil
        return enqueueOperation(kind: .entryHash, title: url.lastPathComponent) { [weak self] progress in
            guard let self else { throw CancellationError() }
            self.entryDigests = try await self.engine.entryDigests(
                at: url, password: password, entries: entries,
                includeSHA256: true, maximumEntrySize: 256 * 1024 * 1024, onProgress: progress
            )
        }
    }

    @discardableResult
    public func enqueueDiff(with otherURL: URL, rightPassword: String? = nil) -> UUID {
        guard let snapshot else { return UUID() }
        let left = snapshot.url
        let leftPassword = snapshot.isEncrypted ? sessionPassword?.reveal() : nil
        diffResult = nil
        return enqueueOperation(kind: .diff, title: otherURL.lastPathComponent) { [weak self] progress in
            guard let self else { throw CancellationError() }
            self.diffResult = try await self.engine.diffArchives(
                left: left, right: otherURL, leftPassword: leftPassword,
                rightPassword: rightPassword, verifyContent: true, onProgress: progress
            )
        }
    }

    /// 比较前先探测右侧归档是否需要密码：优先尝试会话密码库，失败则弹出右侧密码输入框。
    public func prepareDiff(with otherURL: URL) {
        guard snapshot != nil else { return }
        diffResult = nil
        diffPasswordError = nil
        let candidates = passwordStore.candidates(for: otherURL)
        Task { [weak self] in
            await self?.resolveDiff(otherURL: otherURL, candidates: candidates)
        }
    }

    private func resolveDiff(otherURL: URL, candidates: [SecurePassword]) async {
        guard snapshot != nil else { return }
        for candidate in candidates {
            do {
                let plaintext = candidate.reveal()
                if try await verifyDiffPassword(plaintext, for: otherURL) {
                    finishDiffPassword(otherURL: otherURL, password: plaintext)
                    return
                }
            } catch is CancellationError {
                return
            } catch let error as ArchiveError where error == .incorrectPassword || error == .passwordRequired {
                continue
            } catch {
                errorMessage = error.localizedDescription
                return
            }
        }
        do {
            if try await verifyDiffPassword(nil, for: otherURL) {
                finishDiffPassword(otherURL: otherURL, password: nil)
            } else {
                pendingDiffURL = otherURL
                needsDiffPassword = true
            }
        } catch is CancellationError {
            return
        } catch let error as ArchiveError where error == .passwordRequired || error == .incorrectPassword {
            pendingDiffURL = otherURL
            needsDiffPassword = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// 列表阶段不会校验 AES-ZIP 的数据密码，因此对加密条目选取最小文件做一次探针解压。
    private func verifyDiffPassword(_ password: String?, for url: URL) async throws -> Bool {
        let entries = try await engine.listArchive(at: url, password: password)
        let encryptedFiles = entries.filter { $0.isEncrypted && !$0.isDirectory && !$0.isSymbolicLink }
        guard !encryptedFiles.isEmpty else { return true }
        guard let password, !password.isEmpty, let probe = encryptedFiles.min(by: { $0.size < $1.size }) else {
            return false
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("Juanshu", isDirectory: true)
            .appendingPathComponent("DiffProbe", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("probe")
        do {
            try await engine.extractEntry(
                probe,
                from: url,
                password: password,
                to: destination,
                maximumSize: max(probe.size, 1)
            )
            return true
        } catch let error as ArchiveError where error == .incorrectPassword || error == .passwordRequired {
            return false
        }
    }

    private func finishDiffPassword(otherURL: URL, password: String?) {
        let wasPrompting = needsDiffPassword
        pendingDiffURL = nil
        needsDiffPassword = false
        diffPasswordError = nil
        enqueueDiff(with: otherURL, rightPassword: password)
        if wasPrompting {
            // 等密码弹窗完全关闭后再呈现 DiffSheet，避免同一个视图上两个 sheet 切换被忽略。
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                self?.showDiffSheet = true
            }
        } else {
            showDiffSheet = true
        }
    }

    public func retryDiffPassword(_ password: String) {
        guard let otherURL = pendingDiffURL, snapshot != nil else { return }
        diffPasswordError = nil
        Task { [weak self] in
            guard let self else { return }
            do {
                guard try await self.verifyDiffPassword(password, for: otherURL) else {
                    self.diffPasswordError = L("密码不正确，请重试。")
                    return
                }
                let secure = SecurePassword(password)
                self.passwordStore.remember(secure, for: otherURL)
                self.finishDiffPassword(otherURL: otherURL, password: secure.reveal())
            } catch is CancellationError {
                return
            } catch let error as ArchiveError where error == .incorrectPassword || error == .passwordRequired {
                self.diffPasswordError = L("密码不正确，请重试。")
            } catch {
                self.diffPasswordError = error.localizedDescription
            }
        }
    }

    public func cancelDiffPasswordPrompt() {
        pendingDiffURL = nil
        needsDiffPassword = false
        diffPasswordError = nil
    }

    @discardableResult
    public func enqueueConversion(to format: ArchiveFormat, outputURL: URL) -> UUID {
        guard let snapshot else { return UUID() }
        let source = snapshot.url
        let password = snapshot.isEncrypted ? sessionPassword?.reveal() : nil
        return enqueueOperation(kind: .convert, title: outputURL.lastPathComponent) { [weak self] progress in
            guard let self else { throw CancellationError() }
            let result = try await self.engine.convertArchive(
                at: source, to: format, outputURL: outputURL, password: password,
                creationOptions: .default, onProgress: progress
            )
            self.lastSuccessMessage = "已转换为 \(result.outputURLs.map(\.lastPathComponent).joined(separator: "、"))"
            self.reveal(result.outputURLs[0])
        }
    }

    public func createArchive(
        format: ArchiveFormat,
        inputURLs: [URL],
        outputURL: URL,
        options: ArchiveCreationOptions
    ) async throws -> ArchiveCreationResult {
        try await engine.createArchive(
            format: format,
            inputURLs: inputURLs,
            outputURL: outputURL,
            options: options,
            onProgress: nil
        )
    }

    @discardableResult
    public func enqueueOperation(
        kind: ArchiveOperationKind,
        title: String,
        operationID: UUID = UUID(),
        work: @escaping @MainActor (@escaping ArchiveProgressHandler) async throws -> Void
    ) -> UUID {
        let descriptor = ArchiveOperationDescriptor(id: operationID, kind: kind, title: title)
        operations.append(descriptor)
        queuedOperations.append(QueuedOperation(id: descriptor.id, work: work))
        startNextOperationIfNeeded()
        return descriptor.id
    }

    public func cancelOperation(_ id: UUID) {
        if let index = queuedOperations.firstIndex(where: { $0.id == id }) {
            queuedOperations.remove(at: index)
            updateOperation(id) { $0.status = .cancelled; $0.detail = "已取消" }
            return
        }
        operationTasks[id]?.cancel()
    }

    @discardableResult
    public func cancelAllOperations() -> [Task<Void, Never>] {
        let tasks = Array(operationTasks.values)
        for task in tasks { task.cancel() }
        operationTasks.removeAll()
        queuedOperations.removeAll()
        activeOperationID = nil
        for index in operations.indices where operations[index].status == .waiting || operations[index].status == .running {
            operations[index].status = .cancelled
            operations[index].detail = "已取消"
        }
        return tasks
    }

    public func clearFinishedOperations() {
        let activeIDs = Set(operationTasks.keys)
        let queuedIDs = Set(queuedOperations.map(\.id))
        operations.removeAll { !activeIDs.contains($0.id) && !queuedIDs.contains($0.id) }
    }

    /// 保留最近若干条历史，避免长时间使用后操作列表单调增长。
    private func trimFinishedOperations() {
        let finished = operations.filter {
            $0.status == .completed || $0.status == .failed || $0.status == .cancelled
        }
        guard finished.count > 8 else { return }
        let idsToDrop = Set(finished.dropLast(8).map(\.id))
        operations.removeAll { idsToDrop.contains($0.id) }
    }

    private func startNextOperationIfNeeded() {
        guard activeOperationID == nil, !queuedOperations.isEmpty else { return }
        let next = queuedOperations.removeFirst()
        activeOperationID = next.id
        updateOperation(next.id) { $0.status = .running }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.runOperation(next)
        }
        operationTasks[next.id] = task
    }

    private func runOperation(_ operation: QueuedOperation) async {
        let descriptor = operations.first { $0.id == operation.id }
        let progressHandler: ArchiveProgressHandler = { [weak self] progress in
            Task { @MainActor in
                self?.updateOperation(operation.id) {
                    $0.progress = progress.fractionCompleted
                    $0.estimatedSecondsRemaining = progress.estimatedSecondsRemaining
                }
            }
        }
        do {
            try await operation.work(progressHandler)
            updateOperation(operation.id) {
                $0.status = .completed
                $0.progress = 1
                $0.estimatedSecondsRemaining = 0
                $0.detail = "已完成"
            }
            let body: String
            if descriptor?.kind == .extract, let result = extractionResult, result.isPartial {
                body = L("已保留可用文件，") + "\(result.failedPaths.count) " + L("个损坏条目未能解压")
            } else {
                body = "\(descriptor?.title ?? "") \(L("已完成"))"
            }
            notify(title: L("卷舒"), body: body)
        } catch is CancellationError {
            updateOperation(operation.id) { $0.status = .cancelled; $0.detail = "已取消" }
        } catch let error as ArchiveError where error == .cancelled {
            updateOperation(operation.id) { $0.status = .cancelled; $0.detail = "已取消" }
        } catch {
            updateOperation(operation.id) { $0.status = .failed; $0.detail = error.localizedDescription }
            errorMessage = error.localizedDescription
            notify(title: L("操作失败"), body: "\(descriptor?.title ?? "")：\(error.localizedDescription)")
        }
        operationTasks[operation.id] = nil
        activeOperationID = nil
        trimFinishedOperations()
        startNextOperationIfNeeded()
    }

    private func notify(title: String, body: String) {
        guard settings.desktopNotifications else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let request = UNNotificationRequest(
            identifier: "juanshu-\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request) { _ in }
    }

    private func updateOperation(_ id: UUID, _ update: (inout ArchiveOperationDescriptor) -> Void) {
        guard let index = operations.firstIndex(where: { $0.id == id }) else { return }
        update(&operations[index])
    }

    private struct QueuedOperation {
        let id: UUID
        let work: @MainActor (@escaping ArchiveProgressHandler) async throws -> Void
    }

    public func testCurrentArchive() {
        guard let snapshot else { return }
        enqueueTest(at: snapshot.url, password: snapshot.isEncrypted ? sessionPassword?.reveal() : nil)
    }

    public func checksumCurrentArchive() {
        guard let snapshot else { return }
        enqueueChecksum(at: snapshot.url, algorithms: ArchiveHashAlgorithm.allCases)
    }

    public func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// 拖出解压：Finder 请求文件时才按需把单条释放到会话临时目录，不阻塞拖拽发起。
    public func dragProvider(for entry: ArchiveEntry) -> NSItemProvider {
        let provider = NSItemProvider()
        let snapshot = self.snapshot
        provider.registerFileRepresentation(
            forTypeIdentifier: UTType.fileURL.identifier,
            fileOptions: [],
            visibility: .all
        ) { completion in
            let progress = Progress()
            progress.totalUnitCount = 1
            Task { @MainActor [weak self] in
                guard let self, let snapshot else {
                    completion(nil, false, ArchiveError.fileNotFound)
                    return
                }
                do {
                    let url = try await self.materializeEntry(entry, snapshot: snapshot)
                    completion(url, false, nil)
                } catch {
                    completion(nil, false, error)
                }
                progress.completedUnitCount = 1
            }
            return progress
        }
        return provider
    }

    public func preview(_ entry: ArchiveEntry) async {
        guard let snapshot else { return }
        let request = PreviewRequest(archiveURL: snapshot.url, entryID: entry.id)
        guard previewRequest != request else { return }
        previewRequest = request
        previewStore.updateMaximumEntrySize(UInt64(settings.maximumPreviewSize) * 1024 * 1024)
        await previewStore.prepare(
            entry: entry,
            archiveURL: snapshot.url,
            password: snapshot.isEncrypted ? sessionPassword?.reveal() : nil
        )
    }

    public func clearPreview() {
        previewRequest = nil
        previewStore.cleanup()
    }

    /// 把归档内的嵌套压缩包释放到会话临时目录并逐层打开；退出或返回上层时清理。
    public func openNestedArchive(_ entry: ArchiveEntry) async {
        guard let snapshot, !entry.isDirectory else { return }
        guard nestedArchives.count < 4 else {
            errorMessage = L("嵌套归档最多支持 4 层")
            return
        }
        do {
            let url = try await materializeEntry(entry, snapshot: snapshot)
            guard ArchiveFormat.detect(from: url) != nil else {
                throw ArchiveError.unsupportedOperation("“\(entry.name)”不是受支持的归档格式")
            }
            nestedArchives.append(url)
            open(url)
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func backToParentArchive() {
        guard let current = nestedArchives.popLast() else { return }
        let directory = current.deletingLastPathComponent()
        openedEntryURLs = openedEntryURLs.filter { $0.value != current }
        openedDirectories.remove(directory)
        try? FileManager.default.removeItem(at: directory)
        guard let parent = nestedArchives.last ?? rootArchiveURL else { return }
        open(parent)
    }

    /// 双击/菜单：把归档内单个文件释放到会话临时目录后用系统默认应用打开。
    /// 不整包解压；文件在切换预览时不会被删掉，退出时统一清理。
    public func openEntry(_ entry: ArchiveEntry) {
        guard let snapshot, !entry.isDirectory else { return }
        let request = PreviewRequest(archiveURL: snapshot.url, entryID: entry.id)
        guard openEntryRequest != request else { return }
        openEntryTask?.cancel()
        openEntryGeneration = UUID()
        openEntryRequest = request

        let generation = openEntryGeneration
        openEntryTask = Task { [weak self] in
            guard let self else { return }
            await self.performOpenEntry(entry, snapshot: snapshot, generation: generation)
        }
    }

    private func performOpenEntry(
        _ entry: ArchiveEntry,
        snapshot: ArchiveSnapshot,
        generation: UUID
    ) async {
        isOpeningEntry = true
        defer {
            if openEntryGeneration == generation {
                isOpeningEntry = false
                openEntryRequest = nil
            }
        }

        do {
            let url = try await materializeEntry(entry, snapshot: snapshot)
            guard openEntryGeneration == generation, !Task.isCancelled else { return }
            // 可执行文件/脚本/安装包等默认取消，避免从归档中双击直接触发危险代码。
            if ArchiveOpenSafety.requiresConfirmation(fileName: entry.name) {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = L("确认打开可能危险的文件？")
                alert.informativeText = "\(entry.name)\n" + L("该文件可能是可执行程序或脚本，打开后可能修改系统设置或数据。仅在确认来源可信时才继续。")
                alert.addButton(withTitle: L("取消"))
                alert.addButton(withTitle: L("仍然打开"))
                guard alert.runModal() == .alertSecondButtonReturn else { return }
            }
            guard openEntryGeneration == generation, !Task.isCancelled else { return }
            guard NSWorkspace.shared.open(url) else {
                throw ArchiveError.unsupportedOperation("系统无法打开 \(entry.name)")
            }
            lastSuccessMessage = "\(L("已打开")) \(entry.name) · \(L("临时副本，编辑后不会写回归档；如需保留请另存。"))"
        } catch is CancellationError {
            return
        } catch {
            guard openEntryGeneration == generation else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func materializeEntry(_ entry: ArchiveEntry, snapshot: ArchiveSnapshot) async throws -> URL {
        let maximumSize: UInt64 = 1024 * 1024 * 1024
        guard entry.size <= maximumSize else {
            throw ArchiveError.unsupportedOperation(L("文件超过 1 GiB 打开限制，请解压后打开"))
        }

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("Juanshu", isDirectory: true)
            .appendingPathComponent("Opened", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        // 同一 entry 复用已释放文件，避免重复解压。
        let key = Self.openedKey(archiveURL: snapshot.url, entry: entry)
        if let existing = openedEntryURLs[key], FileManager.default.fileExists(atPath: existing.path) {
            return existing
        }

        let directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard ArchiveDiskSpace.hasEnoughSpace(at: directory, neededBytes: entry.size) else {
            try? FileManager.default.removeItem(at: directory)
            throw ArchiveError.unsupportedOperation(L("临时目录可用空间不足，无法打开此文件；请先解压到其他位置。"))
        }
        let destination = directory.appendingPathComponent(entry.name)
        do {
            try await engine.extractEntry(
                entry,
                from: snapshot.url,
                password: snapshot.isEncrypted ? sessionPassword?.reveal() : nil,
                to: destination,
                maximumSize: maximumSize
            )
            guard FileManager.default.fileExists(atPath: destination.path) else {
                throw ArchiveError.fileNotFound
            }
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }

        openedEntryURLs[key] = destination
        openedDirectories.insert(directory)
        return destination
    }

    private static func openedKey(archiveURL: URL, entry: ArchiveEntry) -> String {
        "\(archiveURL.path)|\(entry.path)"
    }

    private func cleanupOpenedFiles() {
        for directory in openedDirectories {
            try? FileManager.default.removeItem(at: directory)
        }
        openedDirectories.removeAll()
        openedEntryURLs.removeAll()
    }

    private var sessionPassword: SecurePassword?

    private struct PreviewRequest: Equatable {
        let archiveURL: URL
        let entryID: String
    }

    private struct PendingSmartExtract: Sendable {
        let archiveURL: URL
        let destination: URL
        let options: ArchiveExtractionOptions
    }

    // MARK: - Finder 智能解压（带密码探测与密码库尝试）

    public func smartExtract(archiveURL: URL, destination: URL) {
        pendingSmartExtract = PendingSmartExtract(
            archiveURL: archiveURL,
            destination: destination,
            options: .default
        )
        errorMessage = nil
        passwordError = nil
        let candidates = passwordStore.candidates(for: archiveURL)
        Task { [weak self] in
            await self?.performSmartExtract(candidates: candidates)
        }
    }

    private func performSmartExtract(candidates: [SecurePassword]) async {
        guard let request = pendingSmartExtract else { return }
        for candidate in candidates {
            do {
                try await runSmartExtract(request, password: candidate.reveal())
                return
            } catch is CancellationError {
                return
            } catch let error as ArchiveError where error == .incorrectPassword || error == .passwordRequired {
                continue
            } catch {
                failSmartExtract(error, request: request)
                return
            }
        }
        do {
            let entries = try await engine.listArchive(at: request.archiveURL, password: nil)
            guard pendingSmartExtract?.archiveURL == request.archiveURL else { return }
            if entries.contains(where: \.isEncrypted) {
                promptSmartExtractPassword(for: request)
                return
            }
            try await runSmartExtract(request, password: nil)
        } catch is CancellationError {
            return
        } catch let error as ArchiveError where error == .passwordRequired || error == .incorrectPassword {
            promptSmartExtractPassword(for: request)
        } catch {
            failSmartExtract(error, request: request)
        }
    }

    private func promptSmartExtractPassword(for request: PendingSmartExtract) {
        guard pendingSmartExtract?.archiveURL == request.archiveURL else { return }
        pendingArchiveURL = request.archiveURL
        passwordError = nil
        needsPassword = true
    }

    private func runSmartExtract(_ request: PendingSmartExtract, password: String?) async throws {
        let result = try await JuanshuAutomationSupport.extract(
            archiveURL: request.archiveURL,
            password: password,
            destinationDirectory: request.destination,
            options: request.options
        )
        guard pendingSmartExtract?.archiveURL == request.archiveURL else { return }
        if let password, !password.isEmpty {
            passwordStore.remember(SecurePassword(password), for: request.archiveURL)
        }
        pendingSmartExtract = nil
        needsPassword = false
        passwordError = nil
        pendingArchiveURL = nil
        lastSuccessMessage = L("已智能解压到") + " \(result.finalURL.lastPathComponent)"
        reveal(result.finalURL)
    }

    private func failSmartExtract(_ error: Error, request: PendingSmartExtract) {
        guard pendingSmartExtract?.archiveURL == request.archiveURL else { return }
        pendingSmartExtract = nil
        needsPassword = false
        passwordError = nil
        pendingArchiveURL = nil
        errorMessage = error.localizedDescription
    }

    private func loadArchive(
        at url: URL,
        password: String?,
        generation: UUID,
        tryCachedPasswords: Bool = false
    ) async {
        isLoading = true
        if password == nil {
            needsPassword = false
        }
        passwordError = nil
        errorMessage = nil
        defer {
            if generation == openGeneration { isLoading = false }
        }

        guard let format = ArchiveFormat.detect(from: url) else {
            errorMessage = ArchiveError.unsupportedFormat.localizedDescription
            return
        }

        // 先用会话密码库自动尝试：同归档最近密码优先，失败则清理该条目并尝试其余缓存密码。
        if password == nil && tryCachedPasswords {
            for candidate in passwordStore.candidates(for: url) {
                guard generation == openGeneration else { return }
                let plaintext = candidate.reveal()
                do {
                    let listing = try await engine.listArchive(
                        at: url, password: plaintext, encoding: settings.filenameEncoding
                    )
                    guard generation == openGeneration else { return }
                    commitLoaded(listing, url: url, format: format, securePassword: candidate)
                    return
                } catch is CancellationError {
                    return
                } catch let error as ArchiveError where error == .incorrectPassword {
                    passwordStore.forget(candidate, for: url)
                    continue
                } catch {
                    // 其他读取错误走常规流程统一提示，不消耗缓存密码。
                    break
                }
            }
        }

        do {
            let listing = try await engine.listArchive(at: url, password: password, encoding: settings.filenameEncoding)
            guard generation == openGeneration else { return }
            if password == nil, listing.entries.contains(where: \.isEncrypted) {
                sessionPassword?.zeroize()
                sessionPassword = nil
                needsPassword = true
                passwordError = nil
                pendingArchiveURL = url
                return
            }
            let secure: SecurePassword? = password.map {
                let value = SecurePassword($0)
                passwordStore.remember(value, for: url)
                return value
            }
            commitLoaded(listing, url: url, format: format, securePassword: secure)
        } catch is CancellationError {
            return
        } catch let error as ArchiveError {
            guard generation == openGeneration else { return }
            if error == .incorrectPassword {
                passwordError = L("密码不正确，请重试。")
                needsPassword = true
            } else if error == .passwordRequired {
                passwordError = nil
                needsPassword = true
            } else {
                needsPassword = false
                errorMessage = error.localizedDescription
            }
        } catch {
            guard generation == openGeneration else { return }
            needsPassword = false
            errorMessage = error.localizedDescription
        }
    }

    private func commitLoaded(
        _ listing: ArchiveListing,
        url: URL,
        format: ArchiveFormat,
        securePassword: SecurePassword?
    ) {
        sessionPassword?.zeroize()
        sessionPassword = securePassword
        needsPassword = false
        passwordError = nil
        filenameEncoding = listing.encoding
        snapshot = ArchiveSnapshot(url: url, format: format, entries: listing.entries, filenameEncoding: listing.encoding)
        pendingArchiveURL = url
        addRecent(url)
    }

    private func addRecent(_ url: URL) {
        var urls = recentURLs.filter { $0 != url }
        urls.insert(url, at: 0)
        recentURLs = Array(urls.prefix(8))
        if let data = try? JSONEncoder().encode(recentURLs) {
            UserDefaults.standard.set(data, forKey: recentKey)
        }
    }

    private func loadRecent() {
        guard let data = UserDefaults.standard.data(forKey: recentKey),
              let urls = try? JSONDecoder().decode([URL].self, from: data) else { return }
        recentURLs = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
    }
}

@MainActor
public enum FileDialogs {
    public static func chooseArchive() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "打开归档"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = ArchiveFormat.allCases
            .flatMap(\.pathExtensions)
            .compactMap { UTType(filenameExtension: $0) }
        return panel.runModal() == .OK ? panel.url : nil
    }

    public static func chooseInputs() -> [URL] {
        let panel = NSOpenPanel()
        panel.title = "选择要压缩的文件"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        return panel.runModal() == .OK ? panel.urls : []
    }

    public static func chooseDestinationDirectory(
        title: String = "选择默认输出文件夹",
        startingAt directory: URL? = nil
    ) -> URL? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.prompt = "选择"
        panel.message = title
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = directory
        return panel.runModal() == .OK ? panel.url : nil
    }

    public static func chooseOutput(defaultName: String, fileExtension: String) -> URL? {
        let panel = NSSavePanel()
        panel.title = "保存归档"
        panel.nameFieldStringValue = defaultName.hasSuffix(".\(fileExtension)") ? defaultName : "\(defaultName).\(fileExtension)"
        panel.canCreateDirectories = true
        return panel.runModal() == .OK ? panel.url : nil
    }
}
