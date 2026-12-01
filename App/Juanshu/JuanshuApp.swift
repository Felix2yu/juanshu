import SwiftUI

struct JuanshuApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel.shared

    var body: some Scene {
        Settings {
            SettingsView(settings: model.settings) { model.showFinderGuide = true }
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("打开归档…") {
                    if let url = FileDialogs.chooseArchive() { model.open(url) }
                }
                .keyboardShortcut("o")
                Button("新建归档…") { model.showNewArchive = true }
                    .keyboardShortcut("n")
                Divider()
                Button("关闭归档") { model.close() }
                    .keyboardShortcut("w", modifiers: [.command, .option])
                    .disabled(model.snapshot == nil)
            }
        }
    }
}
