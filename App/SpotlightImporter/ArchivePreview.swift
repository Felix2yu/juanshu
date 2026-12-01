import Foundation
import PreviewKit

/// 定义在 importer bundle 内，mdworker 加载插件时 `Bundle.main` 指向宿主进程，
/// 必须用这里的锚点类注入 importer 自身的 bundle。
private final class SpotlightImporterAnchor: NSObject {}

/// 调用点保持原有名字；实现已统一到 PreviewKit。
typealias ArchivePreview = PreviewKit.ArchivePreview
typealias ArchivePreviewError = PreviewKit.ArchivePreviewError

enum ArchivePreviewBuilder {
    static func makePreview(at url: URL) throws -> ArchivePreview {
        try PreviewKit.ArchivePreviewBuilder.makePreview(
            at: url,
            resourceBundle: Bundle(for: SpotlightImporterAnchor.self)
        )
    }

    static func formatName(for url: URL) -> String? {
        PreviewKit.ArchivePreviewBuilder.formatName(for: url)
    }

    static func sevenZipURL() -> URL? {
        PreviewKit.ArchivePreviewBuilder.sevenZipURL(
            resourceBundle: Bundle(for: SpotlightImporterAnchor.self)
        )
    }
}
