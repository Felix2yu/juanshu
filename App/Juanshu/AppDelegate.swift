import AppKit
import Foundation
import PreviewKit
import SwiftUI
import UserNotifications
import ArchiveCore
import ArchiveEngine

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, UNUserNotificationCenterDelegate {
    private var windows: [NSWindow: AppModel] = [:]
    private var pendingURL: URL?
    private var pendingCreationURLs: [URL] = []
    private var pendingOpenURLs: [URL] = []
    private var hasFinishedLaunching = false

    private var keyModel: AppModel? {
        let window = NSApp.keyWindow ?? NSApp.mainWindow
        return (window.flatMap { windows[$0] }) ?? windows.values.first
    }

    public func configure(_ model: AppModel) {
        // 兼容旧调用：把模型挂到当前主窗口上。
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            windows[window] = model
        }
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
        UNUserNotificationCenter.current().delegate = self
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }
        AppSettings.shared.applyAppearance()
        AppSettings.shared.applyLanguage()
        hasFinishedLaunching = true
        // 双击归档启动时，open urls 可能先于本回调到达；统一在此处理，避免再补开一个空白窗口。
        let queuedURLs = pendingOpenURLs
        pendingOpenURLs.removeAll()
        if !queuedURLs.isEmpty {
            handleIncomingURLs(queuedURLs)
        }
        if let pendingURL {
            openNewWindow(archiveURL: pendingURL)
            self.pendingURL = nil
        }
        if !pendingCreationURLs.isEmpty {
            let model = keyModel ?? openNewWindow()
            model.newArchiveInputURLs = pendingCreationURLs
            model.showNewArchive = true
            pendingCreationURLs.removeAll()
        }
        if windows.isEmpty {
            _ = openNewWindow()
        }
    }

    /// 新建独立窗口：每个窗口拥有自己的归档状态、预览与操作队列，但共享应用设置与会话密码库。
    @discardableResult
    public func openNewWindow(archiveURL: URL? = nil) -> AppModel {
        let model = AppModel(settings: AppSettings.shared)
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
        window.delegate = self
        window.center()
        windows[window] = model
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        if let archiveURL {
            model.open(archiveURL)
        }
        return model
    }

    /// 菜单「打开归档…」：优先在当前空白窗口打开，否则开新窗口，避免覆盖正在对照的归档。
    public func openArchive() {
        guard let url = FileDialogs.chooseArchive() else { return }
        openFileURL(url)
    }

    public func showNewArchiveInKeyWindow() {
        if let model = keyModel {
            model.showNewArchive = true
        } else {
            let model = openNewWindow()
            model.showNewArchive = true
        }
    }

    public func closeCurrentArchive() {
        keyModel?.close()
    }

    public func showFinderGuide() {
        keyModel?.showFinderGuide = true
    }

    public func application(_ application: NSApplication, open urls: [URL]) {
        guard hasFinishedLaunching else {
            pendingOpenURLs.append(contentsOf: urls)
            return
        }
        handleIncomingURLs(urls)
    }

    private func handleIncomingURLs(_ urls: [URL]) {
        if let url = urls.first(where: { $0.scheme?.lowercased() == "juanshu" }) {
            handleAutomationURL(url)
            return
        }
        for url in urls where url.isFileURL {
            openFileURL(url)
        }
    }

    private func openFileURL(_ url: URL) {
        let canonical = ArchiveVolumeSet.canonicalURL(for: url)
        // 单实例激活：若已有窗口打开同一归档，直接把该窗口提到前台，不重复读取。
        if let existing = windows.first(where: { entry in
            entry.value.snapshot?.url.standardizedFileURL == canonical.standardizedFileURL
                || entry.value.pendingArchiveURL?.standardizedFileURL == canonical.standardizedFileURL
        }) {
            NSApp.activate(ignoringOtherApps: true)
            existing.key.makeKeyAndOrderFront(nil)
            return
        }
        if let model = keyModel, model.snapshot == nil, model.pendingArchiveURL == nil {
            model.open(url)
        } else {
            openNewWindow(archiveURL: url)
        }
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if flag, let window = NSApp.keyWindow ?? NSApp.mainWindow {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        } else {
            openNewWindow()
        }
        return true
    }

    public func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              let model = windows.removeValue(forKey: window) else { return }
        PreviewLifecycle.prepareForTermination()
        model.clearPreview()
        if model.hasActiveOperations {
            Task { @MainActor in await model.shutdown() }
        } else {
            model.close()
        }
    }

    private func handleAutomationURL(_ url: URL) {
        guard url.host?.lowercased() == "open",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            keyModel?.errorMessage = L("无效的卷舒快捷操作链接")
            return
        }
        let fileURLs = components.queryItems?.filter { $0.name == "url" }.compactMap(\.value).compactMap {
            URL(string: $0)
        }.filter { $0.isFileURL } ?? []
        guard !fileURLs.isEmpty else {
            keyModel?.errorMessage = L("链接中没有有效的本地文件")
            return
        }
        switch components.queryItems?.first(where: { $0.name == "action" })?.value {
        case "create":
            if let model = keyModel {
                model.newArchiveInputURLs = fileURLs
                model.showNewArchive = true
            } else {
                pendingCreationURLs = fileURLs
            }
        case "smart-extract":
            runSmartExtract(fileURLs[0], destination: fileURLs[0].deletingLastPathComponent())
        case "extract-to":
            guard let destination = FileDialogs.chooseDestinationDirectory() else { return }
            interactiveModel().smartExtract(archiveURL: fileURLs[0], destination: destination)
        case "extract-desktop":
            let model = interactiveModel()
            guard let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first else {
                model.errorMessage = L("找不到桌面文件夹")
                return
            }
            model.smartExtract(archiveURL: fileURLs[0], destination: desktop)
        case "zip":
            runQuickZip(fileURLs)
        case "zip-separate":
            runSeparateZip(fileURLs)
        default:
            openFileURL(fileURLs[0])
        }
    }

    /// 没有窗口时先开一个可交互窗口，保证密码输入与错误提示始终可见。
    private func interactiveModel() -> AppModel {
        let model = keyModel ?? openNewWindow()
        NSApp.activate(ignoringOtherApps: true)
        if let window = windows.first(where: { $0.value === model })?.key {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        }
        return model
    }

    private func runSmartExtract(_ archiveURL: URL, destination: URL) {
        let model = interactiveModel()
        model.smartExtract(archiveURL: archiveURL, destination: destination)
    }

    private func runQuickZip(_ inputs: [URL]) {
        let model = interactiveModel()
        Task { @MainActor in
            do {
                let preferred = JuanshuAutomationSupport.defaultOutputURL(inputs: inputs, format: .zip)
                let output = ExtractionPlanner.uniqueURL(for: preferred)
                _ = try await JuanshuAutomationSupport.create(
                    format: .zip,
                    inputs: inputs,
                    output: output,
                    options: ArchiveCreationOptions(compressionLevel: 6, testAfterCreation: true)
                )
                model.lastSuccessMessage = L("已压缩为") + " \(output.lastPathComponent)"
                model.reveal(output)
            } catch {
                model.errorMessage = error.localizedDescription
            }
        }
    }

    private func runSeparateZip(_ inputs: [URL]) {
        let model = interactiveModel()
        model.enqueueSeparateCreation(
            format: .zip,
            inputURLs: inputs,
            collisionPolicy: .autoRename
        )
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        PreviewLifecycle.prepareForTermination()
        let models = Array(windows.values)
        for model in models { model.clearPreview() }
        let active = models.filter(\.hasActiveOperations)
        guard !active.isEmpty else { return true }
        Task { @MainActor in
            for model in active { await model.shutdown() }
            NSApp.terminate(nil)
        }
        return false
    }

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        PreviewLifecycle.prepareForTermination()
        let models = Array(windows.values)
        for model in models { model.clearPreview() }
        let active = models.filter(\.hasActiveOperations)
        guard !active.isEmpty else { return .terminateNow }
        Task { @MainActor in
            for model in active { await model.shutdown() }
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    public func applicationWillTerminate(_ notification: Notification) {
        PreviewLifecycle.prepareForTermination()
        for model in windows.values { model.close() }
        windows.removeAll()
    }

    nonisolated public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list])
    }
}
