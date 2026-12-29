import AppKit
import Combine
import CoreServices
import Foundation
import UniformTypeIdentifiers

@MainActor
final class ArchiveDefaultHandlerService: ObservableObject {
    struct ContentType: Identifiable, Hashable {
        let identifier: String
        let displayName: String
        let fileExtensions: String

        var id: String { identifier }
    }

    struct AssociationReport: Sendable {
        let changed: [String]
        let alreadyApplied: [String]
        let failed: [String]
        let rolledBack: [String]
        let unresolved: [String]
    }

    static let supportedContentTypes: [ContentType] = [
        ContentType(identifier: "public.zip-archive", displayName: "ZIP", fileExtensions: "zip"),
        ContentType(identifier: "public.tar-archive", displayName: "TAR", fileExtensions: "tar"),
        ContentType(identifier: "org.gnu.gnu-zip-archive", displayName: "Gzip", fileExtensions: "gz"),
        ContentType(identifier: "org.gnu.gnu-zip-tar-archive", displayName: "Gzip TAR", fileExtensions: "tgz"),
        ContentType(identifier: "public.bzip2-archive", displayName: "Bzip2", fileExtensions: "bz2"),
        ContentType(identifier: "public.tar-bzip2-archive", displayName: "Bzip2 TAR", fileExtensions: "tbz2"),
        ContentType(identifier: "org.tukaani.xz-archive", displayName: "XZ", fileExtensions: "xz"),
        ContentType(identifier: "org.tukaani.tar-xz-archive", displayName: "XZ TAR", fileExtensions: "txz"),
        ContentType(identifier: "org.7-zip.7-zip-archive", displayName: "7z", fileExtensions: "7z"),
        ContentType(identifier: "com.rarlab.rar-archive", displayName: "RAR", fileExtensions: "rar"),
        ContentType(identifier: "com.facebook.zstandard-archive", displayName: "Zstandard", fileExtensions: "zst"),
        ContentType(identifier: "com.facebook.zstandard-tar-archive", displayName: "Zstandard TAR", fileExtensions: "tzst"),
        ContentType(identifier: "org.tukaani.lzma-archive", displayName: "LZMA", fileExtensions: "lzma"),
        ContentType(identifier: "com.microsoft.cab", displayName: "CAB", fileExtensions: "cab"),
        ContentType(identifier: "public.archive.lha", displayName: "LZH", fileExtensions: "lzh"),
        ContentType(identifier: "public.iso-image", displayName: "ISO", fileExtensions: "iso"),
        ContentType(identifier: "com.apple.disk-image-udif", displayName: "DMG", fileExtensions: "dmg"),
        ContentType(identifier: "com.apple.xar-archive", displayName: "XAR", fileExtensions: "xar"),
        // PKG 由系统 Installer.app 以 apple-default-no-override 声明，不允许更改默认打开方式。
        ContentType(identifier: "com.microsoft.wim-archive", displayName: "WIM", fileExtensions: "wim"),
        ContentType(identifier: "public.cpio-archive", displayName: "CPIO", fileExtensions: "cpio"),
        ContentType(identifier: "public.z-archive", displayName: "Z", fileExtensions: "Z")
    ]

    @Published private(set) var associatedCount = 0
    @Published private(set) var lastReport: AssociationReport?

    init() {
        refreshStatus()
    }

    var allAssociated: Bool {
        associatedCount == Self.supportedContentTypes.count
    }

    /// 记录每个类型原来的默认应用；中途失败时回滚已改动的类型，避免留下半套关联。
    func setAsDefault() async throws {
        let registrationStatus = LSRegisterURL(Bundle.main.bundleURL as CFURL, true)
        guard registrationStatus == noErr else {
            throw HandlerError.registrationFailed(status: registrationStatus)
        }

        let ownBundle = Bundle.main.bundleURL.standardizedFileURL
        var unrecognized: [String] = []
        var assignmentFailures: [(ContentType, Error)] = []
        var changed: [(ContentType, UTType, URL?)] = []
        var alreadyApplied: [String] = []

        for contentType in Self.supportedContentTypes {
            guard let type = UTType(contentType.identifier) else {
                unrecognized.append(contentType.displayName)
                continue
            }
            let original = NSWorkspace.shared.urlForApplication(toOpen: type)?.standardizedFileURL
            if original == ownBundle {
                alreadyApplied.append(contentType.displayName)
                continue
            }
            do {
                try await NSWorkspace.shared.setDefaultApplication(
                    at: Bundle.main.bundleURL,
                    toOpen: type
                )
                changed.append((contentType, type, original))
            } catch {
                assignmentFailures.append((contentType, error))
            }
        }

        if !unrecognized.isEmpty || !assignmentFailures.isEmpty {
            // 回滚本次已成功修改的项；原来没有默认应用的项无法恢复，单独报告。
            var rolledBack: [String] = []
            var unresolved: [String] = []
            for (contentType, type, original) in changed {
                guard let original, original != ownBundle else {
                    unresolved.append(contentType.displayName)
                    continue
                }
                do {
                    try await NSWorkspace.shared.setDefaultApplication(at: original, toOpen: type)
                    rolledBack.append(contentType.displayName)
                } catch {
                    unresolved.append(contentType.displayName)
                }
            }
            refreshStatus()
            let report = AssociationReport(
                changed: [],
                alreadyApplied: alreadyApplied,
                failed: unrecognized + assignmentFailures.map(\.0.displayName),
                rolledBack: rolledBack,
                unresolved: unresolved
            )
            lastReport = report
            throw HandlerError.assignmentFailed(
                report: report,
                underlying: assignmentFailures.first?.1
            )
        }

        lastReport = AssociationReport(
            changed: changed.map(\.0.displayName),
            alreadyApplied: alreadyApplied,
            failed: [],
            rolledBack: [],
            unresolved: []
        )
        refreshStatus()
    }

    func refreshStatus() {
        associatedCount = Self.supportedContentTypes.filter { contentType in
            guard let type = UTType(contentType.identifier) else { return false }
            return NSWorkspace.shared.urlForApplication(toOpen: type)?.standardizedFileURL
                == Bundle.main.bundleURL.standardizedFileURL
        }.count
    }
}

private enum HandlerError: LocalizedError {
    case registrationFailed(status: OSStatus)
    case assignmentFailed(report: ArchiveDefaultHandlerService.AssociationReport, underlying: Error?)

    var errorDescription: String? {
        switch self {
        case .registrationFailed(let status):
            return "卷舒未能完成系统注册（错误码 \(status)），未修改任何默认应用。可稍后点击按钮重试。"
        case .assignmentFailed(let report, let underlying):
            var parts: [String] = []
            let failed = report.failed
            if !failed.isEmpty {
                let reason = underlying.map { "（\($0.localizedDescription)）" } ?? ""
                parts.append("以下格式未能设为卷舒打开：\(failed.joined(separator: "、"))\(reason)")
            }
            if !report.rolledBack.isEmpty {
                parts.append("已将 \(report.rolledBack.joined(separator: "、")) 恢复为原有默认应用，未留下部分更改。")
            }
            if !report.unresolved.isEmpty {
                parts.append("以下格式已改为卷舒，但原默认应用未知或无法恢复：\(report.unresolved.joined(separator: "、"))。")
            }
            parts.append("可稍后点击按钮重试。")
            return parts.joined(separator: " ")
        }
    }
}
