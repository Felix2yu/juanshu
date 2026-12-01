import Darwin
import Foundation

/// A bounded, read-only 7zz listing used by Quick Look and Spotlight.
/// The resource bundle is injected by the caller because extensions are hosted
/// by another process: `Bundle.main` does not point at the extension itself.
public struct ArchivePreview: Sendable {
    public static let visiblePathLimit = 200

    public let fileName: String
    public let formatName: String
    public let fileSize: Int64
    public let entryCount: Int
    public let paths: [String]

    public init(fileName: String, formatName: String, fileSize: Int64, entryCount: Int, paths: [String]) {
        self.fileName = fileName
        self.formatName = formatName
        self.fileSize = fileSize
        self.entryCount = entryCount
        self.paths = paths
    }

    public var textContent: String {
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

public enum ArchivePreviewError: LocalizedError {
    case unsupportedFormat
    case toolNotFound
    case launchFailed(String)
    case timedOut
    case listingTooLarge
    case processFailed(Int32)

    public var errorDescription: String? {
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

public enum ArchivePreviewBuilder {
    /// - parameter resourceBundle: 扩展自身的 bundle，由调用方通过 `Bundle(for:)` 注入。
    public static func makePreview(at url: URL, resourceBundle: Bundle? = nil) throws -> ArchivePreview {
        guard let formatName = Self.formatName(for: url) else {
            throw ArchivePreviewError.unsupportedFormat
        }
        guard let executableURL = Self.sevenZipURL(resourceBundle: resourceBundle) else {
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

    public static func formatName(for url: URL) -> String? {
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

    /// - parameter resourceBundle: 扩展自身的 bundle；未传时退回 `Bundle.main`。
    public static func sevenZipURL(resourceBundle: Bundle? = nil) -> URL? {
        let fileManager = FileManager.default
        let bundle = resourceBundle ?? Bundle.main
        var candidates: [URL] = []
        // 资源阶段把 7zz 平铺到 bundle 的 Resources 根目录（没有 Tools 子目录）。
        if let bundled = bundle.url(forResource: "7zz", withExtension: nil) {
            candidates.append(bundled)
        }
        if let main = Bundle.main.url(forResource: "7zz", withExtension: nil), !candidates.contains(main) {
            candidates.append(main)
        }
        // 宿主进程加载插件时 Bundle.main 可能指向宿主，沿 bundle 目录向上找主 App 的资源。
        var directory = bundle.bundleURL
        for _ in 0..<5 {
            let candidate = directory.appendingPathComponent("Contents/Resources/7zz")
            if !candidates.contains(candidate) { candidates.append(candidate) }
            if directory.pathExtension == "app" { break }
            directory = directory.deletingLastPathComponent()
        }
        if let environment = ProcessInfo.processInfo.environment["JUANSHU_7ZZ"] {
            candidates.append(URL(fileURLWithPath: environment))
        }
        for candidate in candidates where fileManager.isExecutableFile(atPath: candidate.path) {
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
