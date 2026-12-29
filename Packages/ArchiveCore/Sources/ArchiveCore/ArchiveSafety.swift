import Foundation

/// 单条目外部打开时的安全判定：可执行文件、脚本、安装包等先在外部应用打开前要求确认。
public enum ArchiveOpenSafety {
    public static let dangerousExtensions: Set<String> = [
        "app", "command", "tool", "terminal", "workflow", "action", "appex",
        "pkg", "mpkg", "xip", "dmg", "sparsebundle",
        "sh", "bash", "zsh", "csh", "ksh", "fish",
        "scpt", "scptd", "applescript", "osa", "osascript",
        "py", "pyw", "rb", "pl", "php", "lua", "js", "jse", "vbs", "wsf", "ps1",
        "jar", "exe", "bat", "cmd", "com", "scr", "pif", "msi", "msp",
        "prefpane", "kext", "dylib"
    ]

    public static func requiresConfirmation(fileName: String) -> Bool {
        let ext = (fileName as NSString).pathExtension.lowercased()
        return dangerousExtensions.contains(ext)
    }

    public static func warningMessage(for fileName: String) -> String {
        let ext = (fileName as NSString).pathExtension.lowercased()
        return "“\(fileName)”是 .\(ext) 类型的可执行文件或脚本，打开后可能修改系统设置或数据。仅在确认来源可信时才继续。"
    }
}

/// CRC32 可用性判断：AE-2 加密 ZIP 常把 CRC 写成全零，不能拿它判定内容未变。
public enum ArchiveChecksum {
    public static func isUsableCRC32(_ value: String?) -> Bool {
        guard let value else { return false }
        let hex = value.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard hex.count == 8, hex.allSatisfy(\.isHexDigit) else { return false }
        return hex != "00000000"
    }
}

/// 系统临时目录中遗留文件的安全清理工具（仅删除调用方指定根目录下的旧子目录）。
public enum ArchiveTemporaryCleanup {
    @discardableResult
    public static func cleanupStaleDirectories(
        in root: URL,
        olderThan maxAge: TimeInterval = 7 * 24 * 60 * 60,
        now: Date = Date()
    ) -> Int {
        let fileManager = FileManager.default
        guard let children = try? fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var removed = 0
        let cutoff = now.addingTimeInterval(-maxAge)
        for child in children {
            guard let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey]),
                  values.isDirectory == true else { continue }
            let modified = values.contentModificationDate ?? Date.distantPast
            guard modified < cutoff else { continue }
            if (try? fileManager.removeItem(at: child)) != nil {
                removed += 1
            }
        }
        return removed
    }
}

/// 解压前磁盘空间检查辅助。
public enum ArchiveDiskSpace {
    public static func availableBytes(at url: URL) -> UInt64? {
        if let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let capacity = values.volumeAvailableCapacityForImportantUsage, capacity > 0 {
            return UInt64(capacity)
        }
        if let attributes = try? FileManager.default.attributesOfFileSystem(forPath: url.path),
           let free = attributes[.systemFreeSize] as? NSNumber {
            return free.uint64Value
        }
        return nil
    }

    public static func hasEnoughSpace(at directoryURL: URL, neededBytes: UInt64, marginBytes: UInt64 = 16 * 1024 * 1024) -> Bool {
        guard let available = availableBytes(at: directoryURL) else { return true }
        let required = neededBytes.addingReportingOverflow(marginBytes)
        let needed = required.overflow ? UInt64.max : required.partialValue
        return available >= needed
    }
}
