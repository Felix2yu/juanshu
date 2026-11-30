import AppKit
import Observation
import QuickLookThumbnailing

@MainActor
public final class ArchiveThumbnailStore: ObservableObject {
    @Published public private(set) var image: NSImage?

    private let generator = QLThumbnailGenerator.shared
    private var generation = UUID()

    public init() {}

    public func load(url: URL?) {
        generation = UUID()
        let currentGeneration = generation
        image = nil
        guard let url else { return }

        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: CGSize(width: 32, height: 32),
            scale: 1,
            representationTypes: .all
        )
        generator.generateBestRepresentation(for: request) { [weak self] thumbnail, _ in
            let result = thumbnail.map { ThumbnailImage(image: $0.nsImage) }
            Task { @MainActor in
                guard let self, currentGeneration == self.generation else { return }
                self.image = result?.image
            }
        }
    }

    public func clear() {
        generation = UUID()
        image = nil
    }
}

// Quick Look transfers an immutable image to the main actor.
private final class ThumbnailImage: @unchecked Sendable {
    let image: NSImage

    init(image: NSImage) { self.image = image }
}
