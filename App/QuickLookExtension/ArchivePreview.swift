import Foundation

/// A bounded, read-only 7zz listing used by the Quick Look extension.
struct ArchivePreview: Sendable {
    static let visiblePathLimit = 200
    private static let listingByteLimit = 16 * 1024 * 1024

    let fileName: String
    let formatName: String
    let fileSize: Int64
    let entryCount: Int
    let paths: [String]

    var textContent: String {
        var lines = [
            "卷舒归档预览",
            "文件：\(fileName)",
            "格式：\(formatName)",
            "大小：\(ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file))",
            "条目数：\(entryCount)",
            "",
            "条目："
        ]
        if paths.isEmpty {
            lines.append("（归档中没有条目）")
        } else {
            for (index, path) in paths.enumerated() {
                lines.append("\(index + 1). \(path)")
            }
            if entryCount > paths.count {
                lines.append("")
                lines.append("（仅显示前 \(paths.count) 个路径，共 \(entryCount) 个条目）")
            }
        }
        return lines.joined(separator: "\n")
    }
}

enum ArchivePreviewError: LocalizedError {
    case unsupportedFormat
    case toolNotFound
    case launchFailed(String)
    case timedOut
    case listingTooLarge
    case processFailed(Int32)

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat:
            "卷舒暂不支持预览这种文件格式。"
        case .toolNotFound:
            "找不到随卷舒打包的 7zz，无法读取归档。"
        case .launchFailed(let message):
            "无法启动 7zz：\(message)"
        case .timedOut:
            "归档条目过多或读取缓慢，预览已超时。"
        case .listingTooLarge:
            "归档目录过大，超出了卷舒预览的读取上限。"
        case .processFailed(let code):
            "7zz 无法读取该归档（退出码 \(code)）；文件可能已损坏或需要密码。"
        }
    }
}

enum ArchivePreviewBuilder {
    static func makePreview(at url: URL) throws -> ArchivePreview {
        guard let formatName = Self.formatName(for: url) else {
            throw ArchivePreviewError.unsupportedFormat
        }
        guard let executableURL = Self.sevenZipURL() else {
            throw ArchivePreviewError.toolNotFound
        }

        let listing = try Self.listEntries(executableURL: executableURL, archiveURL: url)
        let paths = Array(listing.prefix(ArchivePreview.visiblePathLimit)).map(Self.sanitizePath)
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return ArchivePreview(
            fileName: url.lastPathComponent,
            formatName: formatName,
            fileSize: Int64(size),
            entryCount: listing.count,
            paths: paths
        )
    }

    static func formatName(for url: URL) -> String? {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "zip": return "ZIP"
        case "tar": return "TAR"
        case "gz", "tgz": return "Gzip TAR"
        case "bz2", "tbz2": return "Bzip2 TAR"
        case "xz", "txz": return "XZ TAR"
        case "7z": return "7-Zip"
        case "rar": return "RAR"
        default: return nil
        }
    }

    static func sevenZipURL() -> URL? {
        let bundle = Bundle.main
        let candidates = [
            bundle.url(forResource: "7zz", withExtension: nil, subdirectory: "Tools"),
            bundle.url(forResource: "7zz", withExtension: nil),
            ["appex", "mdimporter"].contains(bundle.bundleURL.pathExtension)
                ? bundle.bundleURL.deletingLastPathComponent()
                    .deletingLastPathComponent()
                    .deletingLastPathComponent()
                    .appendingPathComponent("Contents/Resources/Tools/7zz")
                : nil
        ].compactMap { $0 }

        for candidate in candidates where FileManager.default.isExecutableFile(atPath: candidate.path) {
            return candidate
        }
        return nil
    }

    private static func listEntries(executableURL: URL, archiveURL: URL) throws -> [String] {
        let process = Process()
        process.executableURL = executableURL
        // The archive is always the final argument after --, never an option.
        process.arguments = ["l", "-slt", "-ba", "-sccUTF-8", "--", archiveURL.path]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        let outputPipe = Pipe()
        process.standardOutput = outputPipe
        let output = ListingOutput()
        outputPipe.fileHandleForReading.readabilityHandler = { handle in
            output.append(handle.availableData)
        }

        let terminated = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in terminated.signal() }
        do {
            try process.run()
        } catch {
            outputPipe.fileHandleForReading.readabilityHandler = nil
            throw ArchivePreviewError.launchFailed(error.localizedDescription)
        }

        if terminated.wait(timeout: .now() + 15) == .timedOut {
            process.terminate()
            if terminated.wait(timeout: .now() + 2) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                _ = terminated.wait(timeout: .now() + 1)
            }
            outputPipe.fileHandleForReading.readabilityHandler = nil
            throw ArchivePreviewError.timedOut
        }
        // Wait until EOF has been delivered so buffered final output is not lost.
        _ = output.waitForDrain(timeout: .now() + 2)
        outputPipe.fileHandleForReading.readabilityHandler = nil

        guard process.terminationStatus == 0 else {
            throw ArchivePreviewError.processFailed(process.terminationStatus)
        }
        let (data, wasTruncated) = output.snapshot()
        guard !wasTruncated else { throw ArchivePreviewError.listingTooLarge }

        let prefix = Data("Path = ".utf8)
        var paths: [String] = []
        for line in data.split(separator: 0x0A) {
            var line = line
            if line.last == 0x0D { line = line.dropLast() }
            guard line.starts(with: prefix) else { continue }
            paths.append(String(decoding: line.dropFirst(prefix.count), as: UTF8.self))
        }
        return paths
    }

    private static func sanitizePath(_ path: String) -> String {
        String(path.unicodeScalars.map { scalar in
            CharacterSet.controlCharacters.contains(scalar) ? " " : Character(scalar)
        })
    }
}

/// Serializes readability-handler callbacks and caps retained output.
/// @unchecked Sendable is safe here because all mutable state is protected by the lock.
private final class ListingOutput: @unchecked Sendable {
    private let lock = NSLock()
    private let drained = DispatchSemaphore(value: 0)
    private var data = Data()
    private var wasTruncated = false
    private let byteLimit = 16 * 1024 * 1024

    func append(_ chunk: Data) {
        lock.lock()
        if chunk.isEmpty {
            lock.unlock()
            drained.signal()
            return
        }
        let remaining = byteLimit - data.count
        if chunk.count > remaining { wasTruncated = true }
        data.append(chunk.prefix(remaining))
        lock.unlock()
    }

    func waitForDrain(timeout: DispatchTime) -> DispatchTimeoutResult {
        drained.wait(timeout: timeout)
    }

    func snapshot() -> (data: Data, wasTruncated: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (data, wasTruncated)
    }
}
