import Foundation
import PreviewKit

/// 定义在 Quick Look 扩展 bundle 内，让 `Bundle(for:)` 指向扩展自身而非宿主进程。
private final class QuickLookExtensionAnchor: NSObject {}

/// 调用点保持原有名字；实现已统一到 PreviewKit。
typealias ArchivePreview = PreviewKit.ArchivePreview
typealias ArchivePreviewError = PreviewKit.ArchivePreviewError

enum ArchivePreviewBuilder {
    static func makePreview(at url: URL) throws -> ArchivePreview {
        try PreviewKit.ArchivePreviewBuilder.makePreview(
            at: url,
            resourceBundle: Bundle(for: QuickLookExtensionAnchor.self)
        )
    }

    static func formatName(for url: URL) -> String? {
        PreviewKit.ArchivePreviewBuilder.formatName(for: url)
    }

    static func sevenZipURL() -> URL? {
        PreviewKit.ArchivePreviewBuilder.sevenZipURL(
            resourceBundle: Bundle(for: QuickLookExtensionAnchor.self)
        )
    }
}
