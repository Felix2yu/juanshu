import AppKit
import Foundation
import PreviewKit
import SwiftUI

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    public weak var model: AppModel?
    private var pendingURL: URL?
    private var pendingCreationURLs: [URL] = []
    private var window: NSWindow?

    public func configure(_ model: AppModel) {
        self.model = model
        if let pendingURL {
            model.open(pendingURL)
            self.pendingURL = nil
        }
        if !pendingCreationURLs.isEmpty {
            model.newArchiveInputURLs = pendingCreationURLs
            model.showNewArchive = true
            pendingCreationURLs.removeAll()
        }
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        let model = AppModel.shared
        configure(model)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1120, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "卷舒"
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 880, height: 560)
        window.contentView = NSHostingView(
            rootView: ContentView()
                .environmentObject(model)
        )
        window.center()
        window.makeKeyAndOrderFront(nil)
        self.window = window
        NSApp.activate(ignoringOtherApps: true)
    }

    public func application(_ application: NSApplication, open urls: [URL]) {
        if let url = urls.first(where: { $0.scheme?.lowercased() == "juanshu" }) {
            handleAutomationURL(url)
            return
        }
        guard let url = urls.first(where: { $0.isFileURL }) else { return }
        if let model {
            model.open(url)
        } else {
            pendingURL = url
        }
    }

    private func handleAutomationURL(_ url: URL) {
        guard url.host?.lowercased() == "open",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            model?.errorMessage = "无效的卷舒快捷操作链接"
            return
        }
        let fileURLs = components.queryItems?.filter { $0.name == "url" }.compactMap(\.value).compactMap {
            URL(string: $0)
        }.filter { $0.isFileURL } ?? []
        guard !fileURLs.isEmpty else {
            model?.errorMessage = "链接中没有有效的本地文件"
            return
        }
        if components.queryItems?.first(where: { $0.name == "action" })?.value == "create" {
            if let model {
                model.newArchiveInputURLs = fileURLs
                model.showNewArchive = true
            } else {
                pendingCreationURLs = fileURLs
            }
        } else if let model {
            model.open(fileURLs[0])
        } else {
            pendingURL = fileURLs[0]
        }
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        PreviewLifecycle.prepareForTermination()
        model?.clearPreview()
        guard let model, model.hasActiveOperations else { return true }
        // 有操作在跑时先取消并等待子进程收尾，再退出。
        Task { @MainActor in
            await model.shutdown()
            NSApp.terminate(nil)
        }
        return false
    }

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        PreviewLifecycle.prepareForTermination()
        model?.clearPreview()
        guard let model, model.hasActiveOperations else { return .terminateNow }
        // 系统发起的退出（⌘Q / logout）同样要等子进程结束。
        Task { @MainActor in
            await model.shutdown()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    public func applicationWillTerminate(_ notification: Notification) {
        PreviewLifecycle.prepareForTermination()
        model?.close()
    }
}
