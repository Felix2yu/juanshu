import Foundation
import QuickLookUI
import UniformTypeIdentifiers

@MainActor
final class PreviewViewController: NSViewController, @MainActor QLPreviewingController {
    override func viewDidLoad() {
        super.viewDidLoad()
        preferredContentSize = NSSize(width: 720, height: 560)
    }

    /// Supplying a data reply lets Quick Look run the bounded 7zz listing off
    /// the main thread and dispose of the process as soon as the data is ready.
    func providePreview(
        for request: QLFilePreviewRequest,
        completionHandler: @escaping @Sendable (QLPreviewReply?, (any Error)?) -> Void
    ) {
        let fileURL = request.fileURL
        guard ArchivePreviewBuilder.formatName(for: fileURL) != nil else {
            completionHandler(nil, ArchivePreviewError.unsupportedFormat)
            return
        }
        guard ArchivePreviewBuilder.sevenZipURL() != nil else {
            completionHandler(nil, ArchivePreviewError.toolNotFound)
            return
        }

        let reply = QLPreviewReply(
            dataOfContentType: UTType.plainText,
            contentSize: NSSize(width: 720, height: 560)
        ) { _ in
            let preview = try ArchivePreviewBuilder.makePreview(at: fileURL)
            return Data(preview.textContent.utf8)
        }
        reply.title = fileURL.lastPathComponent
        completionHandler(reply, nil)
    }
}
