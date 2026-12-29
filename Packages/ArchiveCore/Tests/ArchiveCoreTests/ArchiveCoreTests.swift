import Darwin
import Foundation
import Testing
@testable import ArchiveCore

@Suite("ArchiveListParser")
struct ArchiveListParserTests {
    @Test func parsesTechnicalListing() throws {
        let output = """
        Path = a.txt
        Folder = -
        Size = 6
        Packed Size = 6
        Modified = 2026-11-30 01:12:28.6621764
        Attributes =  -rw-r--r--
        Encrypted = -
        CRC = 9F606EEC
        Method = Store

        Path = Docs/
        Folder = +
        Size = 0
        Packed Size = 0
        Attributes = D drwxr-xr-x
        Encrypted = -
        """
        let entries = try ArchiveListParser.parse(output)
        #expect(entries.count == 2)
        #expect(entries[0].name == "a.txt")
        #expect(entries[0].size == 6)
        #expect(entries[1].isDirectory)
        #expect(entries[1].name == "Docs")
    }

    @Test func preservesSpacesInPathValues() throws {
        let output = """
        Path =  spaced name  
        Size = 1
        """
        let entries = try ArchiveListParser.parse(output)
        #expect(entries.first?.path == " spaced name  ")
    }

    @Test func rejectsDuplicatePaths() {
        let output = """
        Path = a.txt
        Size = 1

        Path = a.txt
        Size = 1
        """
        #expect(throws: ArchiveError.duplicatePath("a.txt")) {
            try ArchiveListParser.parse(output)
        }
    }

    @Test func normalizesDotPrefixAndWindowsBackslashes() throws {
        let output = """
        Path = ./dir/a.txt
        Size = 1
        CRC = 00000000

        Path = win\\sub\\b.txt
        Size = 2
        CRC = 1234ABCD
        """
        let entries = try ArchiveListParser.parse(output)
        #expect(entries[0].path == "dir/a.txt")
        #expect(entries[0].enginePath == "./dir/a.txt")
        #expect(entries[1].path == "win/sub/b.txt")
        #expect(entries[1].enginePath == "win\\sub\\b.txt")
    }

    @Test func normalizationDoesNotHideTraversal() {
        #expect(ArchivePathValidator.normalizedDisplayPath("./../secret") == "../secret")
        #expect(ArchivePathValidator.normalizedDisplayPath("..\\secret") == "../secret")
        #expect(ArchivePathValidator.normalizedDisplayPath("/etc/passwd") == "/etc/passwd")
    }
}

@Suite("ArchiveSafety")
struct ArchiveSafetyTests {
    @Test func flagsDangerousOpenTypes() {
        #expect(ArchiveOpenSafety.requiresConfirmation(fileName: "Install.pkg"))
        #expect(ArchiveOpenSafety.requiresConfirmation(fileName: "run.command"))
        #expect(ArchiveOpenSafety.requiresConfirmation(fileName: "script.SH"))
        #expect(ArchiveOpenSafety.requiresConfirmation(fileName: "App.app"))
        #expect(!ArchiveOpenSafety.requiresConfirmation(fileName: "readme.txt"))
        #expect(!ArchiveOpenSafety.requiresConfirmation(fileName: "photo.png"))
    }

    @Test func rejectsAllZeroCrc() {
        #expect(!ArchiveChecksum.isUsableCRC32("00000000"))
        #expect(!ArchiveChecksum.isUsableCRC32(""))
        #expect(!ArchiveChecksum.isUsableCRC32(nil))
        #expect(!ArchiveChecksum.isUsableCRC32("XYZ"))
        #expect(ArchiveChecksum.isUsableCRC32("1234ABCD"))
        #expect(ArchiveChecksum.isUsableCRC32("1234abcd"))
    }

    @Test func cleanupRemovesOnlyStaleDirectories() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("juanshu-cleanup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fresh = root.appendingPathComponent("fresh", isDirectory: true)
        let stale = root.appendingPathComponent("stale", isDirectory: true)
        let file = root.appendingPathComponent("plain.txt")
        try FileManager.default.createDirectory(at: fresh, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: stale, withIntermediateDirectories: true)
        try "x".write(to: file, atomically: true, encoding: .utf8)
        let old = Date(timeIntervalSinceNow: -10 * 24 * 60 * 60)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: stale.path)

        let removed = ArchiveTemporaryCleanup.cleanupStaleDirectories(in: root)
        #expect(removed == 1)
        #expect(FileManager.default.fileExists(atPath: fresh.path))
        #expect(!FileManager.default.fileExists(atPath: stale.path))
        #expect(FileManager.default.fileExists(atPath: file.path))
    }
}

@Suite("ExtractionPlanner")
struct ExtractionPlannerTests {
    @Test func flatFilesCreateWrapper() throws {
        let archive = URL(fileURLWithPath: "/tmp/Photos.zip")
        let entries = [
            ArchiveEntry(path: "a.jpg", isDirectory: false, size: 1),
            ArchiveEntry(path: "b.jpg", isDirectory: false, size: 1)
        ]
        let plan = try ExtractionPlanner.plan(archiveURL: archive, entries: entries)
        #expect(plan.layout == .wrappedDirectory)
        #expect(plan.targetURL.lastPathComponent == "Photos")
    }

    @Test func singleFileDoesNotCreateWrapper() throws {
        let archive = URL(fileURLWithPath: "/tmp/Notes.zip")
        let entries = [ArchiveEntry(path: "readme.txt", isDirectory: false, size: 1)]
        let plan = try ExtractionPlanner.plan(archiveURL: archive, entries: entries)
        #expect(plan.layout == .singleFile)
        #expect(plan.targetURL.lastPathComponent == "readme.txt")
    }

    @Test func mixedTopLevelContentsCreateWrapper() throws {
        let archive = URL(fileURLWithPath: "/tmp/Mixed.zip")
        let entries = [
            ArchiveEntry(path: "Docs", isDirectory: true, size: 0),
            ArchiveEntry(path: "Docs/a.txt", isDirectory: false, size: 1),
            ArchiveEntry(path: "readme.txt", isDirectory: false, size: 1)
        ]
        let plan = try ExtractionPlanner.plan(archiveURL: archive, entries: entries)
        #expect(plan.layout == .wrappedDirectory)
        #expect(plan.targetURL.lastPathComponent == "Mixed")
    }

    @Test(arguments: ["Photos.zip", "Photos.tar", "Photos.tar.gz", "Photos.tgz", "Photos.tar.bz2", "Photos.tbz2", "Photos.tar.xz", "Photos.txz", "Photos.tar.zst", "Photos.tzst"])
    func wrapperNameStripsCompoundExtensions(name: String) throws {
        let archive = URL(fileURLWithPath: "/tmp/\(name)")
        let entries = [
            ArchiveEntry(path: "a.jpg", isDirectory: false, size: 1),
            ArchiveEntry(path: "b.jpg", isDirectory: false, size: 1)
        ]
        let plan = try ExtractionPlanner.plan(archiveURL: archive, entries: entries)
        #expect(plan.layout == .wrappedDirectory)
        #expect(plan.targetURL.lastPathComponent == "Photos")
    }

    @Test func singleDirectoryIsPreserved() throws {
        let archive = URL(fileURLWithPath: "/tmp/Project.zip")
        let entries = [
            ArchiveEntry(path: "Docs", isDirectory: true, size: 0),
            ArchiveEntry(path: "Docs/a.txt", isDirectory: false, size: 1)
        ]
        let plan = try ExtractionPlanner.plan(archiveURL: archive, entries: entries)
        #expect(plan.layout == .singleDirectory)
        #expect(plan.targetURL.lastPathComponent == "Docs")
    }
}

@Suite("ArchivePathValidator")
struct ArchivePathValidatorTests {
    @Test func rejectsTraversal() {
        let entry = ArchiveEntry(path: "../secret", isDirectory: false, size: 1)
        #expect(throws: ArchiveError.unsafePath("../secret")) {
            try ArchivePathValidator.validate([entry])
        }
    }

    @Test(arguments: ["/absolute", "../outside", "a/../../outside", "a\\b", "a\0b", "line\nbreak", "a//b", "a/./b"])
    func rejectsUnsafePaths(path: String) {
        let entry = ArchiveEntry(path: path, isDirectory: false, size: 1)
        #expect(throws: ArchiveError.unsafePath(path)) {
            try ArchivePathValidator.validate([entry])
        }
    }

    @Test func rejectsCanonicallyEquivalentPaths() {
        let entries = [
            ArchiveEntry(path: "café.txt", isDirectory: false, size: 1),
            ArchiveEntry(path: "cafe\u{301}.txt", isDirectory: false, size: 1)
        ]
        #expect(throws: ArchiveError.self) {
            try ArchivePathValidator.validate(entries)
        }
    }

    @Test func enforcesSecurityLimits() {
        let many = (0..<3).map { ArchiveEntry(path: "file\($0)", isDirectory: false, size: 1) }
        #expect(throws: ArchiveError.entryLimitExceeded) {
            try ArchivePathValidator.validate(many, limits: SecurityLimits(maximumEntryCount: 2))
        }
        #expect(throws: ArchiveError.sizeLimitExceeded) {
            try ArchivePathValidator.validate(many, limits: SecurityLimits(maximumUncompressedSize: 2))
        }
        let compressed = [ArchiveEntry(path: "bomb", isDirectory: false, size: 201, compressedSize: 1)]
        #expect(throws: ArchiveError.compressionRatioExceeded) {
            try ArchivePathValidator.validate(compressed)
        }
        let overflowing = [ArchiveEntry(path: "overflow", isDirectory: false, size: .max), ArchiveEntry(path: "one", isDirectory: false, size: 1)]
        #expect(throws: ArchiveError.sizeLimitExceeded) {
            try ArchivePathValidator.validate(overflowing)
        }
    }

    @Test func rejectsCaseInsensitiveCollision() {
        let entries = [
            ArchiveEntry(path: "A.txt", isDirectory: false, size: 1),
            ArchiveEntry(path: "a.txt", isDirectory: false, size: 1)
        ]
        #expect(throws: ArchiveError.caseInsensitiveCollision("a.txt")) {
            try ArchivePathValidator.validate(entries)
        }
    }

    @Test func extractedTreeRejectsHardLinks() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let original = root.appendingPathComponent("original.txt")
        try Data("x".utf8).write(to: original)
        try FileManager.default.linkItem(at: original, to: root.appendingPathComponent("linked.txt"))

        #expect(throws: ArchiveError.self) {
            try ArchivePathValidator.validateExtractedTree(at: root)
        }
    }

    @Test func listingAllowsSymbolicLinkEntries() throws {
        let entry = ArchiveEntry(
            path: "App.framework/Current",
            isDirectory: false,
            size: 1,
            attributes: " lrwxr-xr-x"
        )
        #expect(entry.isSymbolicLink)
        try ArchivePathValidator.validate([entry])
    }

    @Test func extractedTreeAllowsRelativeSymbolicLinks() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let versions = root.appendingPathComponent("Versions/A", isDirectory: true)
        try FileManager.default.createDirectory(at: versions, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try "binary".write(to: versions.appendingPathComponent("Electron Framework"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            atPath: root.appendingPathComponent("Current").path,
            withDestinationPath: "Versions/A"
        )
        try FileManager.default.createSymbolicLink(
            atPath: root.appendingPathComponent("Versions/Alias").path,
            withDestinationPath: "../A/Electron Framework"
        )

        try ArchivePathValidator.validateExtractedTree(at: root)
    }

    @Test func extractedTreeRejectsAbsoluteSymbolicLinks() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("link").path, withDestinationPath: "/etc/passwd")

        #expect(throws: ArchiveError.unsafeSymbolicLink("link")) {
            try ArchivePathValidator.validateExtractedTree(at: root)
        }
    }

    @Test func extractedTreeRejectsEscapingSymbolicLinks() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let sub = root.appendingPathComponent("sub", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createSymbolicLink(atPath: sub.appendingPathComponent("link").path, withDestinationPath: "../../outside")

        #expect(throws: ArchiveError.unsafeSymbolicLink("link")) {
            try ArchivePathValidator.validateExtractedTree(at: root)
        }
    }

    @Test func extractedTreeRejectsInaccessibleDirectories() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.appendingPathComponent("restricted").path)
            try? FileManager.default.removeItem(at: root)
        }
        let restricted = root.appendingPathComponent("restricted", isDirectory: true)
        try FileManager.default.createDirectory(at: restricted, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: restricted.path)

        #expect(throws: ArchiveError.corruptedArchive) {
            try ArchivePathValidator.validateExtractedTree(at: root)
        }
    }

    @Test func extractedTreeRejectsFIFOs() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(mkfifo(root.appendingPathComponent("pipe").path, 0o600) == 0)

        #expect(throws: ArchiveError.unsupportedEntryType("pipe")) {
            try ArchivePathValidator.validateExtractedTree(at: root)
        }
    }
}
