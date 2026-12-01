import AppKit
import Combine
import CoreServices
import Foundation
import UniformTypeIdentifiers

@MainActor
final class ArchiveDefaultHandlerService: ObservableObject {
    struct ContentType: Identifiable {
        let identifier: String
        let displayName: String
        let fileExtensions: String

        var id: String { identifier }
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
        ContentType(identifier: "com.apple.installer-package-archive", displayName: "PKG", fileExtensions: "pkg"),
        ContentType(identifier: "com.microsoft.wim-archive", displayName: "WIM", fileExtensions: "wim"),
        ContentType(identifier: "public.cpio-archive", displayName: "CPIO", fileExtensions: "cpio"),
        ContentType(identifier: "public.z-archive", displayName: "Z", fileExtensions: "Z")
    ]

    @Published private(set) var associatedCount = 0

    init() {
        refreshStatus()
    }

    var allAssociated: Bool {
        associatedCount == Self.supportedContentTypes.count
    }

    func setAsDefault() async throws {
        let registrationStatus = LSRegisterURL(Bundle.main.bundleURL as CFURL, true)
        guard registrationStatus == noErr else {
            throw HandlerError.registrationFailed(status: registrationStatus)
        }

        var failures: [(ContentType, Error)] = []
        for contentType in Self.supportedContentTypes {
            guard let type = UTType(contentType.identifier) else {
                failures.append((contentType, HandlerError.unknownContentType))
                continue
            }
            do {
                try await NSWorkspace.shared.setDefaultApplication(
                    at: Bundle.main.bundleURL,
                    toOpen: type
                )
            } catch {
                failures.append((contentType, error))
            }
        }

        refreshStatus()
        if let firstFailure = failures.first {
            let names = failures.map(\.0.displayName).joined(separator: "、")
            throw HandlerError.assignmentFailed(names: names, underlying: firstFailure.1)
        }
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
    case unknownContentType
    case registrationFailed(status: OSStatus)
    case assignmentFailed(names: String, underlying: Error)

    var errorDescription: String? {
        switch self {
        case .unknownContentType:
            "系统无法识别其中一种归档格式。"
        case .registrationFailed(let status):
            "卷舒未能完成系统注册（错误码 \(status)）。"
        case .assignmentFailed(let names, let underlying):
            "以下格式的默认打开方式未能更改：\(names)。\(underlying.localizedDescription)"
        }
    }
}
