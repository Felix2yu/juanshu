import Foundation

public struct ExtractionPlan: Sendable, Identifiable {
    public enum Layout: Sendable, Equatable {
        case singleFile
        case singleDirectory
        case wrappedDirectory
    }

    public let archiveURL: URL
    public let entries: [ArchiveEntry]
    public let destinationDirectory: URL
    public let targetURL: URL
    public let layout: Layout
    public let createsWrapper: Bool

    public var id: URL { archiveURL }

    public var summary: String {
        switch layout {
        case .singleFile:
            "单个文件将直接解压到 \(destinationDirectory.lastPathComponent)"
        case .singleDirectory:
            "保留归档中的 \(targetURL.lastPathComponent) 文件夹"
        case .wrappedDirectory:
            "自动创建 \(targetURL.lastPathComponent) 文件夹，避免文件散落"
        }
    }
}

public enum ExtractionPlanner {
    public static func plan(
        archiveURL: URL,
        entries: [ArchiveEntry],
        destinationDirectory: URL? = nil
    ) throws -> ExtractionPlan {
        let visibleEntries = entries.filter { !$0.isMetadata }
        guard !visibleEntries.isEmpty else { throw ArchiveError.emptyArchive }

        let destination = destinationDirectory ?? archiveURL.deletingLastPathComponent()
        let topLevelNames = Set(visibleEntries.map { $0.pathComponents[0] })
        let firstTopLevelName = visibleEntries[0].pathComponents[0]
        let firstTopLevelEntries = visibleEntries.filter { $0.pathComponents[0] == firstTopLevelName }
        let containsOnlyDirectory = !firstTopLevelEntries.isEmpty && firstTopLevelEntries.allSatisfy { $0.isDirectory || $0.pathComponents.count > 1 }

        if topLevelNames.count == 1, containsOnlyDirectory {
            return ExtractionPlan(
                archiveURL: archiveURL,
                entries: visibleEntries,
                destinationDirectory: destination,
                targetURL: destination.appendingPathComponent(firstTopLevelName, isDirectory: true),
                layout: .singleDirectory,
                createsWrapper: false
            )
        }

        if topLevelNames.count == 1 {
            return ExtractionPlan(
                archiveURL: archiveURL,
                entries: visibleEntries,
                destinationDirectory: destination,
                targetURL: destination.appendingPathComponent(firstTopLevelName),
                layout: .singleFile,
                createsWrapper: false
            )
        }

        let folderName = Self.archiveBaseName(for: archiveURL)
        return ExtractionPlan(
            archiveURL: archiveURL,
            entries: visibleEntries,
            destinationDirectory: destination,
            targetURL: destination.appendingPathComponent(folderName, isDirectory: true),
            layout: .wrappedDirectory,
            createsWrapper: true
        )
    }

    public static func uniqueURL(for url: URL, fileManager: FileManager = .default) -> URL {
        guard fileExists(url, fileManager: fileManager) else { return url }
        let directory = url.deletingLastPathComponent()
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        var index = 2
        while true {
            let suffix = ext.isEmpty ? "" : ".\(ext)"
            let candidate = directory.appendingPathComponent("\(base) \(index)\(suffix)")
            if !fileExists(candidate, fileManager: fileManager) { return candidate }
            index += 1
        }
    }

    private static func fileExists(_ url: URL, fileManager: FileManager) -> Bool {
        fileManager.fileExists(atPath: url.path)
    }

    private static func archiveBaseName(for url: URL) -> String {
        let name = url.lastPathComponent
        let lower = name.lowercased()
        if let compound = ArchiveFormat.compoundTarSuffixes.first(where: { lower.hasSuffix($0) }) {
            return String(name.dropLast(compound.count))
        }
        return url.deletingPathExtension().lastPathComponent
    }
}
