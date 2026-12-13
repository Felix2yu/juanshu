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

    private let engine: any ArchiveEngine
    private var temporaryDirectory: URL?
    private var temporarySizes: [URL: UInt64] = [:]
    private var maximumEntrySize: UInt64
    private let maximumSessionSize: UInt64 = 256 * 1024 * 1024
    private var generation = UUID()

    public init(engine: any ArchiveEngine, maximumEntrySize: UInt64 = 128 * 1024 * 1024) {
        self.engine = engine
        self.maximumEntrySize = maximumEntrySize
    }

    public func updateMaximumEntrySize(_ size: UInt64) {
        maximumEntrySize = min(size, maximumSessionSize)
    }

    public func prepare(entry: ArchiveEntry, archiveURL: URL, password: String?) async {
        generation = UUID()
        let currentGeneration = generation
        cleanup()
        guard !entry.isDirectory else { return }
        guard entry.size <= maximumEntrySize else {
            errorMessage = "文件超过 \(maximumEntrySize / 1024 / 1024) MiB 预览限制，请解压后打开"
            return
        }

        isLoading = true
        errorMessage = nil
        defer {
            if currentGeneration == generation { isLoading = false }
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("Juanshu", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        temporaryDirectory = directory
        temporarySizes[directory] = 0
        let destination = directory.appendingPathComponent(entry.name)

        do {
            try Task.checkCancellation()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try await engine.extractEntry(entry, from: archiveURL, password: password, to: destination, maximumSize: maximumEntrySize)
            try Task.checkCancellation()
            guard currentGeneration == generation else {
                try? FileManager.default.removeItem(at: directory)
                temporarySizes[directory] = nil
                return
            }
            let actualSize = try Self.fileSize(at: destination)
            temporarySizes[directory] = actualSize
            guard actualSize <= maximumEntrySize else {
                try? FileManager.default.removeItem(at: directory)
                temporarySizes[directory] = nil
                errorMessage = "文件超过 \(maximumEntrySize / 1024 / 1024) MiB 预览限制，请解压后打开"
                return
            }
            guard temporarySizes.values.reduce(0, +) <= maximumSessionSize else {
                try? FileManager.default.removeItem(at: directory)
                temporarySizes[directory] = nil
                errorMessage = "本次会话的预览临时空间已达 256 MiB，请关闭归档后重试"
                return
            }
            if Self.textExtensions.contains(destination.pathExtension.lowercased()) {
                let data = try Data(contentsOf: destination)
                let limited = data.prefix(Int(Self.maximumTextSize))
                textContent = Self.decodeText(limited) + (data.count > limited.count ? "\n\n… 已截断预览 …" : "")
            } else {
                previewURL = destination
            }
        } catch is CancellationError {
            try? FileManager.default.removeItem(at: directory)
            temporarySizes[directory] = nil
            guard currentGeneration == generation else { return }
            cleanup()
        } catch {
            try? FileManager.default.removeItem(at: directory)
            temporarySizes[directory] = nil
            guard currentGeneration == generation else { return }
            errorMessage = error.localizedDescription
            cleanup()
        }
    }

    public func cleanup() {
        for directory in temporarySizes.keys {
            try? FileManager.default.removeItem(at: directory)
        }
        temporarySizes.removeAll()
        temporaryDirectory = nil
        previewURL = nil
        textContent = nil
        isLoading = false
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
