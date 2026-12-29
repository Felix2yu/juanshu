import Foundation
import Testing
@testable import ArchiveEngine
@testable import ArchiveCore

@Suite("P1 能力：grep / convert / 条目哈希与 diff")
struct P1CapabilityTests {
    @Test func grepFindsMatchesInTextEntriesAndSkipsBinary() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let root = directory.appendingPathComponent("payload", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try "hello world\nsecond line\n".write(to: root.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try "HELLO again\n".write(to: root.appendingPathComponent("b.md"), atomically: true, encoding: .utf8)
        try Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x68, 0x65, 0x6C, 0x6C, 0x6F]).write(to: root.appendingPathComponent("image.png"))

        let engine = SevenZipEngine(executableURL: sevenZipURL())
        let archive = directory.appendingPathComponent("docs.zip")
        _ = try await engine.createArchive(
            format: .zip, inputURLs: [root], outputURL: archive,
            options: ArchiveCreationOptions(compressionLevel: 0, testAfterCreation: false), onProgress: nil
        )

        let result = try await engine.grep(
            at: archive, password: nil,
            options: ArchiveGrepOptions(pattern: "hello", isCaseSensitive: false)
        )
        #expect(result.matches.count == 2)
        #expect(result.scannedEntries == 2)
        #expect(result.matches.allSatisfy { $0.entryPath.hasSuffix(".txt") || $0.entryPath.hasSuffix(".md") })
        #expect(result.matches.first?.lineNumber == 1)
        #expect(!result.truncated)

        let regexResult = try await engine.grep(
            at: archive, password: nil,
            options: ArchiveGrepOptions(pattern: "second|again", isRegularExpression: true)
        )
        #expect(regexResult.matches.count == 2)
    }

    @Test func entryDigestsAndDiffDetectContentChanges() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let leftRoot = directory.appendingPathComponent("left/payload", isDirectory: true)
        let rightRoot = directory.appendingPathComponent("right/payload", isDirectory: true)
        try FileManager.default.createDirectory(at: leftRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: rightRoot, withIntermediateDirectories: true)
        for root in [leftRoot, rightRoot] {
            try "same".write(to: root.appendingPathComponent("same.txt"), atomically: true, encoding: .utf8)
        }
        try "old".write(to: leftRoot.appendingPathComponent("changed.txt"), atomically: true, encoding: .utf8)
        try "new".write(to: rightRoot.appendingPathComponent("changed.txt"), atomically: true, encoding: .utf8)
        try "only left".write(to: leftRoot.appendingPathComponent("only-left.txt"), atomically: true, encoding: .utf8)
        try "only right".write(to: rightRoot.appendingPathComponent("only-right.txt"), atomically: true, encoding: .utf8)

        let engine = SevenZipEngine(executableURL: sevenZipURL())
        let left = directory.appendingPathComponent("left.zip")
        let right = directory.appendingPathComponent("right.zip")
        for (root, output) in [(leftRoot, left), (rightRoot, right)] {
            _ = try await engine.createArchive(
                format: .zip, inputURLs: [root], outputURL: output,
                options: ArchiveCreationOptions(compressionLevel: 0, testAfterCreation: false), onProgress: nil
            )
        }

        let digests = try await engine.entryDigests(at: left, password: nil)
        #expect(digests.count == 3)
        #expect(digests.allSatisfy { $0.crc32 != nil && $0.sha256?.count == 64 })

        let diff = try await engine.diffArchives(left: left, right: right)
        #expect(diff.addedCount == 1)
        #expect(diff.removedCount == 1)
        #expect(diff.modifiedCount == 1)
        #expect(diff.unchangedCount == 1)
        #expect(diff.entries.first { $0.path == "payload/only-right.txt" }?.change == .added)
        #expect(diff.entries.first { $0.path == "payload/only-left.txt" }?.change == .removed)
    }

    @Test func convertArchiveTranscodesToSevenZipAndRejectsSingleStreamWithMultipleFiles() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let root = directory.appendingPathComponent("payload", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try "one".write(to: root.appendingPathComponent("one.txt"), atomically: true, encoding: .utf8)
        try "two".write(to: root.appendingPathComponent("two.txt"), atomically: true, encoding: .utf8)

        let engine = SevenZipEngine(executableURL: sevenZipURL())
        let source = directory.appendingPathComponent("source.zip")
        _ = try await engine.createArchive(
            format: .zip, inputURLs: [root], outputURL: source,
            options: ArchiveCreationOptions(compressionLevel: 0, testAfterCreation: false), onProgress: nil
        )
        let converted = directory.appendingPathComponent("converted.7z")
        let result = try await engine.convertArchive(at: source, to: .sevenZip, outputURL: converted)
        #expect(result.outputURLs == [converted])
        let entries = try await engine.listArchive(at: converted, password: nil)
        #expect(entries.filter { !$0.isDirectory }.count == 2)

        await #expect(throws: ArchiveError.singleStreamRequiresSingleFile("Gzip")) {
            _ = try await engine.convertArchive(at: source, to: .gzip, outputURL: directory.appendingPathComponent("bad.gz"))
        }
    }

    @Test func compoundTarAnalysisUsesStreamingPipeline() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let root = directory.appendingPathComponent("payload", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try "needle in haystack\n".write(to: root.appendingPathComponent("note.txt"), atomically: true, encoding: .utf8)

        let archive = directory.appendingPathComponent("sample.tar.gz")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        process.arguments = ["-czf", archive.path, "-C", root.path, "note.txt"]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)

        func hasCompoundTempDirectory() -> Bool {
            let contents = (try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)) ?? []
            return contents.contains { $0.hasPrefix("Juanshu-Compound-") }
        }

        let engine = SevenZipEngine(executableURL: sevenZipURL())
        let entries = try await engine.listArchive(at: archive, password: nil)
        #expect(entries.filter { !$0.isMetadata }.map(\.path) == ["note.txt"])
        #expect(!hasCompoundTempDirectory())

        let grep = try await engine.grep(at: archive, password: nil, options: ArchiveGrepOptions(pattern: "needle"))
        #expect(grep.matches.map(\.entryPath) == ["note.txt"])
        #expect(!hasCompoundTempDirectory())

        let digests = try await engine.entryDigests(at: archive, password: nil, includeSHA256: true)
        #expect(digests.count == 1)
        #expect(digests.first?.sha256?.count == 64)
        #expect(!hasCompoundTempDirectory())

        let diff = try await engine.diffArchives(left: archive, right: archive)
        #expect(diff.unchangedCount == 1)
        #expect(!hasCompoundTempDirectory())

        let corrupted = directory.appendingPathComponent("broken.tar.gz")
        try Data([0x1F, 0x8B, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x03, 0xFF, 0xFF]).write(to: corrupted)
        await #expect(throws: ArchiveError.corruptedArchive) {
            _ = try await engine.listArchive(at: corrupted, password: nil)
        }
    }

    @Test func encryptedZipWithZeroCrcIsComparedByContent() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = SevenZipEngine(executableURL: sevenZipURL())
        let leftRoot = directory.appendingPathComponent("a/payload", isDirectory: true)
        let rightRoot = directory.appendingPathComponent("b/payload", isDirectory: true)
        for root in [leftRoot, rightRoot] {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }
        try "AAAA".write(to: leftRoot.appendingPathComponent("same.txt"), atomically: true, encoding: .utf8)
        try "AAAA".write(to: rightRoot.appendingPathComponent("same.txt"), atomically: true, encoding: .utf8)
        // 同长度但内容不同：AE-2 加密 ZIP 的 CRC 是全零，必须解密后比较才不会误判。
        try "1234".write(to: leftRoot.appendingPathComponent("changed.txt"), atomically: true, encoding: .utf8)
        try "5678".write(to: rightRoot.appendingPathComponent("changed.txt"), atomically: true, encoding: .utf8)

        let left = directory.appendingPathComponent("left.zip")
        let right = directory.appendingPathComponent("right.zip")
        for (root, output) in [(leftRoot, left), (rightRoot, right)] {
            _ = try await engine.createArchive(
                format: .zip, inputURLs: [root], outputURL: output,
                options: ArchiveCreationOptions(
                    compressionLevel: 0, password: "secret", testAfterCreation: false
                ),
                onProgress: nil
            )
        }
        let entries = try await engine.listArchive(at: left, password: "secret")
        // 确认这是会触发问题的 AE-2 场景：所有 CRC 要么缺失要么全零。
        #expect(entries.filter { !$0.isDirectory }.allSatisfy {
            !ArchiveChecksum.isUsableCRC32($0.crc32)
        })

        let diff = try await engine.diffArchives(
            left: left, right: right, leftPassword: "secret", rightPassword: "secret"
        )
        #expect(diff.modifiedCount == 1)
        #expect(diff.unchangedCount == 1)
        #expect(diff.entries.first { $0.path.hasSuffix("changed.txt") }?.change == .modified)
        #expect(diff.entries.first { $0.path.hasSuffix("same.txt") }?.change == .unchanged)

        await #expect(throws: ArchiveError.incorrectPassword) {
            _ = try await engine.diffArchives(
                left: left, right: right, leftPassword: "secret", rightPassword: "wrong"
            )
        }
    }

    @Test func tarWithDotPrefixUsesNormalizedDisplayPathAndRawEnginePath() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let root = directory.appendingPathComponent("root", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("dir"), withIntermediateDirectories: true)
        try "dot-content".write(to: root.appendingPathComponent("dir/a.txt"), atomically: true, encoding: .utf8)
        try "other".write(to: root.appendingPathComponent("dir/b.txt"), atomically: true, encoding: .utf8)
        let archive = directory.appendingPathComponent("dot.tar")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        process.arguments = ["-cf", archive.path, "-C", root.path, "./dir"]
        process.environment = ["COPYFILE_DISABLE": "1", "PATH": "/usr/bin:/bin"]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)

        let engine = SevenZipEngine(executableURL: sevenZipURL())
        let entries = try await engine.listArchive(at: archive, password: nil)
        let target = try #require(entries.first { $0.path == "dir/a.txt" })
        #expect(target.enginePath == "./dir/a.txt")

        // 调用方传展示路径（不带 ./）也应能选中并正确解出。
        let destination = directory.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        _ = try await ArchiveExtractor(engine: engine).extract(
            archiveURL: archive,
            entries: entries,
            password: nil,
            destinationDirectory: destination,
            options: .default,
            selectedPaths: ["dir/a.txt"],
            onProgress: nil
        )
        let extracted = destination.appendingPathComponent("dir/a.txt")
        #expect(try String(contentsOf: extracted, encoding: .utf8) == "dot-content")
    }

    private func makeTemporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func sevenZipURL() -> URL {
        if let path = ProcessInfo.processInfo.environment["JUANSHU_7ZZ"] {
            return URL(fileURLWithPath: path)
        }
        return URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("App/Resources/Tools/7zz")
    }
}
