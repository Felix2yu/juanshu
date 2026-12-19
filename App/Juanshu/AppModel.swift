import AppKit
import Combine
import Foundation
import SwiftUI
import UniformTypeIdentifiers
import ArchiveCore
import ArchiveEngine
import PreviewKit

public enum ArchiveOperationKind: String, Sendable, Identifiable {
    case create
    case extract
    case test
    case checksum

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .create: "创建归档"
        case .extract: "解压"
        case .test: "完整性测试"
        case .checksum: "哈希校验"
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

@MainActor
public final class AppModel: ObservableObject {
    public static let shared = AppModel()

    private let engine: any ArchiveEngine
    private let extractor: ArchiveExtractor
    public let previewStore: ArchivePreviewStore
    public let settings = AppSettings()

    @Published public private(set) var snapshot: ArchiveSnapshot?
    @Published public private(set) var isLoading = false
    @Published public var errorMessage: String?
    @Published public var lastSuccessMessage: String?
    @Published public private(set) var needsPassword = false
    @Published public private(set) var passwordError: String?
    @Published public private(set) var operations: [ArchiveOperationDescriptor] = []
    @Published public var extractionResult: ExtractionResult?
    @Published public private(set) var creationResult: ArchiveCreationResult?
    @Published public private(set) var checksumResult: ArchiveChecksumResult?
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
    @Published public private(set) var isOpeningEntry = false
    private var openGeneration = UUID()
    private let recentKey = "JuanshuRecentArchives"
    private let finderGuideKey = "JuanshuFinderGuideShown"

    public init() {
        let engine = SevenZipEngine()
        self.engine = engine
        self.extractor = ArchiveExtractor(engine: engine)
        self.previewStore = ArchivePreviewStore(engine: engine)
        self.showFinderGuide = !UserDefaults.standard.bool(forKey: finderGuideKey)
        loadRecent()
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
        ArchiveExtractor.cleanupStaging(in: url.deletingLastPathComponent())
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
        pendingArchiveURL = url
        openTask = Task { [weak self] in
            await self?.loadArchive(at: url, password: nil, generation: generation)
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
        sessionPassword = nil
        previewRequest = nil
        previewStore.cleanup()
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
        close()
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

    public func retryWithPassword(_ password: String) {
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
        needsPassword = false
        passwordError = nil
        pendingArchiveURL = nil
        isLoading = false
    }

    public func makeExtractionPlan(destinationDirectory: URL? = nil) throws -> ExtractionPlan? {
        guard let snapshot else { return nil }
        return try ExtractionPlanner.plan(
            archiveURL: snapshot.url,
            entries: snapshot.entries,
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
        destinationDirectory: URL? = nil
    ) {
        guard let snapshot, !isExtracting else { return }
        let archiveURL = snapshot.url
        let entries = snapshot.entries
        let password = snapshot.isEncrypted ? sessionPassword : nil
        let destination = destinationDirectory ?? settings.destination(for: archiveURL)
        errorMessage = nil
        extractionResult = nil
        enqueueOperation(kind: .extract, title: archiveURL.lastPathComponent) { [weak self] progress in
            guard let self else { throw CancellationError() }
            let result = try await self.extractor.extract(
                archiveURL: archiveURL,
                entries: entries,
                password: password,
                destinationDirectory: destination,
                collisionPolicy: collisionPolicy,
                options: options,
                onProgress: progress
            )
            self.extractionResult = result
            if self.settings.revealAfterExtraction {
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
        work: @escaping @MainActor (@escaping ArchiveProgressHandler) async throws -> Void
    ) -> UUID {
        let descriptor = ArchiveOperationDescriptor(kind: kind, title: title)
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
        } catch is CancellationError {
            updateOperation(operation.id) { $0.status = .cancelled; $0.detail = "已取消" }
        } catch let error as ArchiveError where error == .cancelled {
            updateOperation(operation.id) { $0.status = .cancelled; $0.detail = "已取消" }
        } catch {
            updateOperation(operation.id) { $0.status = .failed; $0.detail = error.localizedDescription }
            errorMessage = error.localizedDescription
        }
        operationTasks[operation.id] = nil
        activeOperationID = nil
        trimFinishedOperations()
        startNextOperationIfNeeded()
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
        enqueueTest(at: snapshot.url, password: snapshot.isEncrypted ? sessionPassword : nil)
    }

    public func checksumCurrentArchive() {
        guard let snapshot else { return }
        enqueueChecksum(at: snapshot.url, algorithms: ArchiveHashAlgorithm.allCases)
    }

    public func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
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
            password: snapshot.isEncrypted ? sessionPassword : nil
        )
    }

    public func clearPreview() {
        previewRequest = nil
        previewStore.cleanup()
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
            guard NSWorkspace.shared.open(url) else {
                throw ArchiveError.unsupportedOperation("系统无法打开 \(entry.name)")
            }
            lastSuccessMessage = "已打开 \(entry.name)"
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
            throw ArchiveError.unsupportedOperation("文件超过 1 GiB 打开限制，请解压后打开")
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
        let destination = directory.appendingPathComponent(entry.name)
        do {
            try await engine.extractEntry(
                entry,
                from: snapshot.url,
                password: snapshot.isEncrypted ? sessionPassword : nil,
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

    private var sessionPassword: String?

    private struct PreviewRequest: Equatable {
        let archiveURL: URL
        let entryID: String
    }

    private func loadArchive(at url: URL, password: String?, generation: UUID) async {
        isLoading = true
        if password == nil {
            needsPassword = false
        }
        passwordError = nil
        errorMessage = nil
        defer {
            if generation == openGeneration { isLoading = false }
        }

        do {
            guard let format = ArchiveFormat.detect(from: url) else { throw ArchiveError.unsupportedFormat }
            let entries = try await engine.listArchive(at: url, password: password)
            guard generation == openGeneration else { return }
            if password == nil, entries.contains(where: \.isEncrypted) {
                sessionPassword = nil
                needsPassword = true
                passwordError = nil
                pendingArchiveURL = url
                return
            }
            sessionPassword = password
            needsPassword = false
            passwordError = nil
            snapshot = ArchiveSnapshot(url: url, format: format, entries: entries)
            pendingArchiveURL = url
            addRecent(url)
        } catch is CancellationError {
            return
        } catch let error as ArchiveError {
            guard generation == openGeneration else { return }
            if error == .incorrectPassword {
                passwordError = "密码不正确，请重试。"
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
