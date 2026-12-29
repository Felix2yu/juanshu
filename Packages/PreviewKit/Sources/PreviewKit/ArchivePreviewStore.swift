import CryptoKit
import SwiftUI
import QuickLookUI
import PDFKit
import ArchiveCore
import ArchiveEngine

/// App 即将退出时置位：QuickLook 在视图 deactivated 时收到非 nil previewItem 会 abort()。
public enum PreviewLifecycle {
    // 仅在主线程退出路径写入；读路径也在主线程 UI 更新中。
    nonisolated(unsafe) public private(set) static var isPreparingForTermination = false

    public static func prepareForTermination() {
        isPreparingForTermination = true
    }
}

@MainActor
public final class ArchivePreviewStore: ObservableObject {
    @Published public private(set) var previewURL: URL?
    @Published public private(set) var textContent: String?
    @Published public private(set) var isLoading = false
    @Published public private(set) var errorMessage: String?

    private struct CachedPreview {
        enum Kind {
            case text(String)
            case file(URL)
        }

        let directory: URL
        let destination: URL
        let size: UInt64
        var lastUsed: Date
        let kind: Kind
    }

    private let engine: any ArchiveEngine
    private var cache: [String: CachedPreview] = [:]
    private var currentKey: String?
    private var maximumEntrySize: UInt64
    private let maximumSessionSize: UInt64
    private var generation = UUID()

    public init(
        engine: any ArchiveEngine,
        maximumEntrySize: UInt64 = 128 * 1024 * 1024,
        maximumSessionSize: UInt64 = 256 * 1024 * 1024
    ) {
        self.engine = engine
        self.maximumEntrySize = maximumEntrySize
        self.maximumSessionSize = maximumSessionSize
    }

    public func updateMaximumEntrySize(_ size: UInt64) {
        maximumEntrySize = min(size, maximumSessionSize)
    }

    public func prepare(entry: ArchiveEntry, archiveURL: URL, password: String?) async {
        generation = UUID()
        let currentGeneration = generation
        guard !entry.isDirectory else {
            currentKey = nil
            previewURL = nil
            textContent = nil
            errorMessage = nil
            isLoading = false
            return
        }
        let key = Self.cacheKey(entry: entry, archiveURL: archiveURL, password: password)
        if var cached = cache[key],
           cached.size <= maximumEntrySize,
           FileManager.default.fileExists(atPath: cached.destination.path) {
            cached.lastUsed = Date()
            cache[key] = cached
            currentKey = key
            isLoading = false
            errorMessage = nil
            switch cached.kind {
            case .text(let text):
                textContent = text
                previewURL = nil
                errorMessage = nil
            case .file(let url):
                previewURL = url
                textContent = nil
                errorMessage = Self.previewLimitError(at: url)
            }
            return
        }
        if let stale = cache.removeValue(forKey: key) {
            try? FileManager.default.removeItem(at: stale.directory)
        }
        guard entry.size <= maximumEntrySize else {
            currentKey = nil
            previewURL = nil
            textContent = nil
            errorMessage = "文件超过 \(maximumEntrySize / 1024 / 1024) MiB 预览限制，请解压后打开"
            return
        }

        currentKey = nil
        previewURL = nil
        textContent = nil
        isLoading = true
        errorMessage = nil
        defer {
            if currentGeneration == generation { isLoading = false }
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("Juanshu", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let destination = directory.appendingPathComponent(entry.name)

        do {
            try Task.checkCancellation()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try await engine.extractEntry(entry, from: archiveURL, password: password, to: destination, maximumSize: maximumEntrySize)
            try Task.checkCancellation()
            guard currentGeneration == generation else {
                try? FileManager.default.removeItem(at: directory)
                return
            }
            let actualSize = try Self.fileSize(at: destination)
            guard actualSize <= maximumEntrySize else {
                try? FileManager.default.removeItem(at: directory)
                errorMessage = "文件超过 \(maximumEntrySize / 1024 / 1024) MiB 预览限制，请解压后打开"
                return
            }
            guard actualSize <= maximumSessionSize else {
                try? FileManager.default.removeItem(at: directory)
                errorMessage = "本次会话的预览临时空间已达 \(maximumSessionSize / 1024 / 1024) MiB，请关闭归档后重试"
                return
            }
            // 像素洪泛/超大页面在解码前拦截，避免 NSImage / PDFKit 耗尽内存。
            let ext = destination.pathExtension.lowercased()
            if let message = Self.previewLimitError(at: destination) {
                try? FileManager.default.removeItem(at: directory)
                guard currentGeneration == generation else { return }
                errorMessage = message
                return
            }
            evictIfNeeded(forAdding: actualSize)
            let kind: CachedPreview.Kind
            if Self.textExtensions.contains(ext) {
                let data = try Data(contentsOf: destination)
                let limited = data.prefix(Int(Self.maximumTextSize))
                let text = Self.decodeText(limited) + (data.count > limited.count ? "\n\n… 已截断预览 …" : "")
                kind = .text(text)
                textContent = text
                previewURL = nil
            } else {
                kind = .file(destination)
                previewURL = destination
                textContent = nil
            }
            cache[key] = CachedPreview(
                directory: directory,
                destination: destination,
                size: actualSize,
                lastUsed: Date(),
                kind: kind
            )
            currentKey = key
        } catch is CancellationError {
            try? FileManager.default.removeItem(at: directory)
            guard currentGeneration == generation else { return }
            errorMessage = nil
        } catch {
            try? FileManager.default.removeItem(at: directory)
            guard currentGeneration == generation else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func evictIfNeeded(forAdding newSize: UInt64) {
        var total = cache.values.reduce(UInt64(0)) { $0 + $1.size }
        guard total + newSize > maximumSessionSize else { return }
        let ordered = cache.sorted { $0.value.lastUsed < $1.value.lastUsed }
        for (key, cached) in ordered {
            guard total + newSize > maximumSessionSize else { break }
            try? FileManager.default.removeItem(at: cached.directory)
            cache[key] = nil
            total -= min(total, cached.size)
        }
    }

    public func cleanup() {
        for cached in cache.values {
            try? FileManager.default.removeItem(at: cached.directory)
        }
        cache.removeAll()
        currentKey = nil
        previewURL = nil
        textContent = nil
        isLoading = false
    }

    /// 文本与普通文件跳过解码前检查；PDF 走页数/页面尺寸检查，其余走 ImageIO 维度检查。
    private static func previewLimitError(at url: URL) -> String? {
        let ext = url.pathExtension.lowercased()
        if textExtensions.contains(ext) { return nil }
        if ext == "pdf" { return PreviewPixelLimit.validatePDF(at: url) }
        return PreviewPixelLimit.validateImage(at: url)
    }

    private static func cacheKey(entry: ArchiveEntry, archiveURL: URL, password: String?) -> String {
        let passwordFingerprint: String
        if let password, !password.isEmpty {
            // 仅保存 SHA-256 摘要用于区分不同密码，不把明文放进缓存键。
            let digest = SHA256.hash(data: Data(password.utf8))
            passwordFingerprint = digest.map { String(format: "%02x", $0) }.joined()
        } else {
            passwordFingerprint = "none"
        }
        return "\(archiveURL.standardizedFileURL.path)|\(entry.id)|\(passwordFingerprint)"
    }

    private static func fileSize(at url: URL) throws -> UInt64 {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
        guard values.isDirectory != true, let size = values.fileSize else { return 0 }
        return UInt64(size)
    }

    private static func decodeText(_ data: Data) -> String {
        if let string = String(data: data, encoding: .utf8) { return string }
        if let string = String(data: data, encoding: .utf16) { return string }
        return String(decoding: data, as: UTF8.self)
    }

    private static let textExtensions: Set<String> = [
        "txt", "md", "markdown", "json", "xml", "yaml", "yml", "csv", "tsv", "log",
        "swift", "m", "mm", "h", "c", "cpp", "rs", "go", "py", "js", "ts", "tsx",
        "html", "css", "sh", "strings", "plist"
    ]
    private static let maximumTextSize = 2 * 1024 * 1024
}

/// QLPreviewView 只有在挂进窗口后才持有预览控制器；在窗口为 nil 时赋值 previewItem 会被内部丢弃，
/// 且 SwiftUI 之后不会再调用 updateNSView，结果就是永久空白。这里把待渲染的 URL 记下来，
/// 等 `viewDidMoveToWindow` 时补一次，避免“第一次更新太早”导致预览区空着。
public final class PreviewQLView: QLPreviewView {
    private var desiredURL: URL?
    private var appliedURL: URL?

    /// 记录应显示的 URL 并尽量立刻应用；窗口未就绪时留待挂载后补。
    func synchronize(to url: URL?) {
        desiredURL = url
        applyIfPossible()
    }

    private func applyIfPossible() {
        // 退出/关窗时 QLPreviewView 已 deactivated，赋非 nil previewItem 会触发 [QL] assert 并 abort()。
        guard window != nil, !PreviewLifecycle.isPreparingForTermination else { return }
        guard desiredURL != appliedURL else { return }
        appliedURL = desiredURL
        previewItem = desiredURL.map { PreviewItem(url: $0) as QLPreviewItem }
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        applyIfPossible()
    }
}

/// 图片预览：QLPreviewView 在嵌入视图里按“填充”方式缩放，会把 400×200 的图拉成椭圆。
/// 这里用 NSImageView 等比缩放并居中，小图保持原始像素尺寸，不放大糊化。
public struct ImagePreviewView: NSViewRepresentable {
    let url: URL

    public init(url: URL) {
        self.url = url
    }

    public func makeNSView(context: Context) -> NSImageView {
        let view = NSImageView()
        view.imageScaling = .scaleProportionallyDown
        view.imageAlignment = .alignCenter
        view.imageFrameStyle = .none
        view.autoresizingMask = [.width, .height]
        // NSImageView 以图片像素尺寸作为固有尺寸，不降低优先级就会把预览区撑大并溢出裁切。
        for axis in [NSLayoutConstraint.Orientation.horizontal, .vertical] {
            view.setContentCompressionResistancePriority(.defaultLow, for: axis)
            view.setContentHuggingPriority(.defaultLow, for: axis)
        }
        return view
    }

    public func updateNSView(_ nsView: NSImageView, context: Context) {
        context.coordinator.load(url, into: nsView)
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    public static func dismantleNSView(_ nsView: NSImageView, coordinator: Coordinator) {
        nsView.image = nil
    }

    public final class Coordinator {
        private var loadedURL: URL?

        func load(_ url: URL, into view: NSImageView) {
            guard loadedURL != url else { return }
            loadedURL = url
            view.image = NSImage(contentsOf: url)
        }
    }
}

/// PDF 预览：QuickLook 在嵌入视图里按“填充”缩放，竖版页面会被拉宽失真；
/// PDFKit 的 autoScales 等比适应并支持翻页/缩放。
public struct PDFPreviewView: NSViewRepresentable {
    let url: URL

    public init(url: URL) {
        self.url = url
    }

    public func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.displaysPageBreaks = false
        view.backgroundColor = .clear
        for axis in [NSLayoutConstraint.Orientation.horizontal, .vertical] {
            view.setContentCompressionResistancePriority(.defaultLow, for: axis)
            view.setContentHuggingPriority(.defaultLow, for: axis)
        }
        return view
    }

    public func updateNSView(_ nsView: PDFView, context: Context) {
        context.coordinator.load(url, into: nsView)
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    public final class Coordinator {
        private var loadedURL: URL?

        func load(_ url: URL, into view: PDFView) {
            guard loadedURL != url else { return }
            loadedURL = url
            view.document = PDFDocument(url: url)
            view.autoScales = true
        }
    }
}

public struct QuickLookPreviewView: NSViewRepresentable {
    let url: URL

    public init(url: URL) {
        self.url = url
    }

    public func makeNSView(context: Context) -> PreviewQLView {
        let view = PreviewQLView(frame: .zero, style: .normal)!
        view.autoresizingMask = [.width, .height]
        return view
    }

    public func updateNSView(_ nsView: PreviewQLView, context: Context) {
        nsView.synchronize(to: PreviewLifecycle.isPreparingForTermination ? nil : url)
    }

    public func makeCoordinator() {}

    public static func dismantleNSView(_ nsView: PreviewQLView, coordinator: ()) {
        nsView.synchronize(to: nil)
    }
}

private final class PreviewItem: NSObject, QLPreviewItem {
    let url: URL
    var previewItemURL: URL? { url }

    init(url: URL) {
        self.url = url
    }
}

public struct TextPreviewView: View {
    let content: String

    public init(content: String) {
        self.content = content
    }

    public var body: some View {
        ScrollView {
            Text(content)
                .font(.system(.body, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
    }
}
