import SwiftUI

struct JuanshuApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            SettingsView(settings: AppSettings.shared, onShowFinderGuide: { appDelegate.showFinderGuide() })
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button(L("打开归档…")) {
                    appDelegate.openArchive()
                }
                .keyboardShortcut("o")
                Button(L("新建归档…")) {
                    appDelegate.showNewArchiveInKeyWindow()
                }
                .keyboardShortcut("n")
                Button(L("新建窗口")) {
                    _ = appDelegate.openNewWindow()
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                Divider()
                Button(L("关闭归档")) {
                    appDelegate.closeCurrentArchive()
                }
                .keyboardShortcut("w", modifiers: [.command, .option])
            }
        }
    }
}
