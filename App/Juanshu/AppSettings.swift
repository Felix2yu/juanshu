import AppKit
import Combine
import Foundation
import ArchiveCore

@MainActor
public final class AppSettings: ObservableObject {
    public static let shared = AppSettings()
    public enum DefaultDestination: String, CaseIterable, Identifiable {
        case besideArchive
        case downloads
        case desktop
        case custom

        public var id: String { rawValue }

        public var displayName: String {
            switch self {
            case .besideArchive: "压缩包旁边"
            case .downloads: "下载文件夹"
            case .desktop: "桌面"
            case .custom: "自选文件夹"
            }
        }
    }

    @Published public var defaultFormat: ArchiveFormat {
        didSet { persist() }
    }
    @Published public var compressionLevel: Int {
        didSet { persist() }
    }
    @Published public var defaultDestination: DefaultDestination {
        didSet { persist() }
    }
    @Published public var customDestination: URL? {
        didSet { persist() }
    }
    @Published public var maximumPreviewSize: Int {
        didSet { persist() }
    }
    @Published public var revealAfterExtraction: Bool {
        didSet { persist() }
    }
    @Published public var desktopNotifications: Bool {
        didSet { persist() }
    }
    @Published public var filenameEncoding: ArchiveFilenameEncoding {
        didSet { persist() }
    }
    @Published public var appearance: Appearance {
        didSet { persist(); applyAppearance() }
    }
    @Published public var language: AppLanguage {
        didSet { persist(); applyLanguage() }
    }

    private let defaults = UserDefaults.standard

    public init() {
        let format = defaults.string(forKey: Keys.defaultFormat).flatMap(ArchiveFormat.init(rawValue:)) ?? .zip
        let destination = defaults.string(forKey: Keys.defaultDestination).flatMap(DefaultDestination.init(rawValue:)) ?? .besideArchive
        let previewSize = defaults.integer(forKey: Keys.maximumPreviewSize)
        self.defaultFormat = format
        self.compressionLevel = min(9, max(0, defaults.object(forKey: Keys.compressionLevel) as? Int ?? 6))
        self.defaultDestination = destination
        self.customDestination = defaults.url(forKey: Keys.customDestination)
        self.maximumPreviewSize = [64, 128, 256].contains(previewSize) ? previewSize : 128
        self.revealAfterExtraction = defaults.object(forKey: Keys.revealAfterExtraction) as? Bool ?? false
        self.desktopNotifications = defaults.object(forKey: Keys.desktopNotifications) as? Bool ?? true
        let encoding = defaults.string(forKey: Keys.filenameEncoding).flatMap(ArchiveFilenameEncoding.init(rawValue:)) ?? .auto
        self.filenameEncoding = encoding
        self.appearance = defaults.string(forKey: Keys.appearance).flatMap(Appearance.init(rawValue:)) ?? .system
        self.language = defaults.string(forKey: Keys.language).flatMap(AppLanguage.init(rawValue:)) ?? .system
        applyAppearance()
        applyLanguage()
    }

    public func applyAppearance() {
        NSApp.appearance = appearance.nsAppearance
    }

    public func applyLanguage() {
        L10n.current = language
    }

    public func destination(for archiveURL: URL) -> URL? {
        switch defaultDestination {
        case .besideArchive:
            archiveURL.deletingLastPathComponent()
        case .downloads:
            FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        case .desktop:
            FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        case .custom:
            customDestination
        }
    }

    private func persist() {
        defaults.set(defaultFormat.rawValue, forKey: Keys.defaultFormat)
        defaults.set(compressionLevel, forKey: Keys.compressionLevel)
        defaults.set(defaultDestination.rawValue, forKey: Keys.defaultDestination)
        defaults.set(customDestination, forKey: Keys.customDestination)
        defaults.set(maximumPreviewSize, forKey: Keys.maximumPreviewSize)
        defaults.set(revealAfterExtraction, forKey: Keys.revealAfterExtraction)
        defaults.set(desktopNotifications, forKey: Keys.desktopNotifications)
        defaults.set(filenameEncoding.rawValue, forKey: Keys.filenameEncoding)
        defaults.set(appearance.rawValue, forKey: Keys.appearance)
        defaults.set(language.rawValue, forKey: Keys.language)
    }

    public enum Appearance: String, CaseIterable, Identifiable {
        case system
        case light
        case dark

        public var id: String { rawValue }

        public var displayName: String {
            switch self {
            case .system: L("跟随系统")
            case .light: L("浅色")
            case .dark: L("深色")
            }
        }

        public var nsAppearance: NSAppearance? {
            switch self {
            case .system: nil
            case .light: NSAppearance(named: .aqua)
            case .dark: NSAppearance(named: .darkAqua)
            }
        }
    }

    private enum Keys {
        static let defaultFormat = "JuanshuDefaultFormat"
        static let compressionLevel = "JuanshuCompressionLevel"
        static let defaultDestination = "JuanshuDefaultDestination"
        static let customDestination = "JuanshuCustomDestination"
        static let maximumPreviewSize = "JuanshuMaximumPreviewSize"
        static let revealAfterExtraction = "JuanshuRevealAfterExtraction"
        static let desktopNotifications = "JuanshuDesktopNotifications"
        static let filenameEncoding = "JuanshuFilenameEncoding"
        static let appearance = "JuanshuAppearance"
        static let language = "JuanshuLanguage"
    }
}
