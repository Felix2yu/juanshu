import AppKit
@preconcurrency import FinderSync
import Foundation

@MainActor
final class FinderSync: FIFinderSync {
    nonisolated private static let archiveExtensions: Set<String> = [
        "zip", "tar", "gz", "tgz", "bz2", "tbz2", "xz", "txz", "7z", "rar"
    ]

    override init() {
        super.init()
        let controller = FIFinderSyncController.default()

        // FinderSync only reports selections in managed directories. Monitor the
        // user's home and mounted volumes without recursively watching all of /.
        var directories: Set<URL> = [URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)]
        let volumesURL = URL(fileURLWithPath: "/Volumes", isDirectory: true)
        if let volumes = try? FileManager.default.contentsOfDirectory(
            at: volumesURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for volume in volumes where (try? volume.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                directories.insert(volume)
            }
        }
        controller.directoryURLs = directories
    }

    override var toolbarItemName: String { "卷舒" }
    override var toolbarItemToolTip: String { "用卷舒打开归档或创建归档" }
    override var toolbarItemImage: NSImage {
        let image = NSImage(systemSymbolName: "archivebox", accessibilityDescription: "卷舒")
            ?? NSImage(named: NSImage.folderName) ?? NSImage()
        // Finder 工具栏项需要模板图，否则深色模式下渲染异常。
        image.isTemplate = true
        return image
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        switch menuKind {
        case .contextualMenuForItems, .contextualMenuForContainer, .toolbarItemMenu:
            break
        default:
            return nil
        }

        let inputs = currentInputURLs()
        let openableArchives = inputs.filter(Self.isSupportedArchive)
        let menu = NSMenu(title: "卷舒")

        let openItem = NSMenuItem(
            title: "用卷舒打开",
            action: #selector(openArchive(_:)),
            keyEquivalent: ""
        )
        openItem.target = self
        openItem.isEnabled = openableArchives.count == 1
        menu.addItem(openItem)

        let createItem = NSMenuItem(
            title: "用卷舒创建归档",
            action: #selector(createArchive(_:)),
            keyEquivalent: ""
        )
        createItem.target = self
        createItem.isEnabled = !inputs.isEmpty
        menu.addItem(createItem)
        return menu
    }

    @objc
    private func openArchive(_ sender: Any?) {
        guard let archive = currentInputURLs().first(where: Self.isSupportedArchive) else { return }
        launch(action: nil, urls: [archive])
    }

    @objc
    private func createArchive(_ sender: Any?) {
        let inputs = currentInputURLs()
        guard !inputs.isEmpty else { return }
        launch(action: "create", urls: inputs)
    }

    nonisolated private func currentInputURLs() -> [URL] {
        let controller = FIFinderSyncController.default()
        if let selected = controller.selectedItemURLs(), !selected.isEmpty {
            return selected
        }
        // In a container/background contextual menu the folder itself is the
        // intended input. Toolbar clicks normally have a current selection.
        return controller.targetedURL().map { [$0] } ?? []
    }

    private func launch(action: String?, urls: [URL]) {
        var queryItems = urls.map { URLQueryItem(name: "url", value: $0.absoluteString) }
        if let action {
            queryItems.insert(URLQueryItem(name: "action", value: action), at: 0)
        }
        var components = URLComponents()
        components.scheme = "juanshu"
        components.host = "open"
        components.queryItems = queryItems
        guard let url = components.url else { return }
        if !NSWorkspace.shared.open(url) {
            NSLog("卷舒：无法通过 URL scheme 调起主应用：\(url.absoluteString)")
        }
    }

    nonisolated private static func isSupportedArchive(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
        if values?.isDirectory == true || values?.isRegularFile == false { return false }
        return archiveExtensions.contains(url.pathExtension.lowercased())
    }
}
