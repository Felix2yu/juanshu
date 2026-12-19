import Foundation
import Testing
@testable import ArchiveEngine
@testable import ArchiveCore

@Suite("Advanced archive operations")
struct AdvancedArchiveOperationTests {
    @Test func creationAppliesPrivacyFilters() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let root = directory.appendingPathComponent("payload", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("__MACOSX"), withIntermediateDirectories: true)
        try "keep".write(to: root.appendingPathComponent("keep.txt"), atomically: true, encoding: .utf8)
        try "drop".write(to: root.appendingPathComponent(".DS_Store"), atomically: true, encoding: .utf8)
        try "drop".write(to: root.appendingPathComponent("._keep.txt"), atomically: true, encoding: .utf8)
        try "drop".write(to: root.appendingPathComponent("__MACOSX/._keep.txt"), atomically: true, encoding: .utf8)

        let engine = SevenZipEngine(executableURL: advancedSevenZipExecutableURL())
        let output = directory.appendingPathComponent("filtered.zip")
        let result = try await engine.createArchive(
            format: .zip,
            inputURLs: [root],
            outputURL: output,
            options: ArchiveCreationOptions(compressionLevel: 6, testAfterCreation: true),
            onProgress: nil
        )
        #expect(result.tested)
        #expect(result.manifest.includedFileCount == 1)
        #expect(result.manifest.excludedFileCount == 3)
        let entries = try await engine.listArchive(at: output, password: nil)
        #expect(entries.filter { !$0.isDirectory }.map(\.name) == ["keep.txt"])
        #expect(entries.allSatisfy { !$0.isMetadata })
    }

    @Test func creationSupportsSevenZipVolumesAndTesting() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let input = directory.appendingPathComponent("data.bin")
        try Data((0..<262_144).map { _ in UInt8.random(in: .min ... .max) }).write(to: input)
        let engine = SevenZipEngine(executableURL: advancedSevenZipExecutableURL())
        let output = directory.appendingPathComponent("split.7z")
        let result = try await engine.createArchive(
            format: .sevenZip,
            inputURLs: [input],
            outputURL: output,
            options: ArchiveCreationOptions(
                compressionLevel: 5,
                solid: true,
                dictionarySizeBytes: 1024 * 1024,
                threadCount: 2,
                volumeSizeBytes: 64 * 1024,
                testAfterCreation: true
            ),
            onProgress: nil
        )
        #expect(result.outputURLs.count > 1)
        #expect(result.outputURLs.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        #expect(result.tested)
    }

    @Test func extractionFlattensAndUsesWindowsSafeNames() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let root = directory.appendingPathComponent("source", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("nested/deeper"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("empty"), withIntermediateDirectories: true)
        try "one".write(to: root.appendingPathComponent("nested/deeper/one.txt"), atomically: true, encoding: .utf8)
        try "two".write(to: root.appendingPathComponent("bad:name.txt"), atomically: true, encoding: .utf8)

        let engine = SevenZipEngine(executableURL: advancedSevenZipExecutableURL())
        let archive = directory.appendingPathComponent("options.zip")
        _ = try await engine.createArchive(
            format: .zip,
            inputURLs: [root],
            outputURL: archive,
            options: ArchiveCreationOptions(compressionLevel: 0, testAfterCreation: false),
            onProgress: nil
        )
        let entries = try await engine.listArchive(at: archive, password: nil)
        let output = directory.appendingPathComponent("output", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let result = try await ArchiveExtractor(engine: engine).extract(
            archiveURL: archive,
            entries: entries,
            password: nil,
            destinationDirectory: output,
            options: ArchiveExtractionOptions(
                skipEmptyDirectories: true,
                flattenDirectories: true,
                windowsSafeNames: true
            )
        )
        #expect(result.finalURL.lastPathComponent == "source")
        #expect(ArchiveExtractor.windowsSafeName("CON.txt") == "_CON.txt")
        #expect(ArchiveExtractor.windowsSafeName("bad:name?.txt") == "bad_name_.txt")
        #expect(try String(contentsOf: result.finalURL.appendingPathComponent("one.txt"), encoding: .utf8) == "one")
        #expect(try String(contentsOf: result.finalURL.appendingPathComponent("bad_name.txt"), encoding: .utf8) == "two")
        #expect(!FileManager.default.fileExists(atPath: result.finalURL.appendingPathComponent("empty").path))
        #expect(!FileManager.default.fileExists(atPath: result.finalURL.appendingPathComponent("nested").path))
    }

    @Test func checksumMatchesKnownValues() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("check.txt")
        try Data("123456789".utf8).write(to: file)
        let result = try await SevenZipEngine(executableURL: advancedSevenZipExecutableURL()).checksum(at: file, onProgress: nil)
        #expect(result.byteCount == 9)
        #expect(result.crc32 == "CBF43926")
        #expect(result.sha256 == "15e2b0d3c33891ebb0f1ef609ec419420c20e320ce94c65fbc8c3312448eb225")
    }

    @Test func checksumComputesEverySevenZipAlgorithm() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("check.txt")
        try Data("123456789".utf8).write(to: file)
        let engine = SevenZipEngine(executableURL: advancedSevenZipExecutableURL())
        let result = try await engine.checksum(
            at: file,
            algorithms: ArchiveHashAlgorithm.allCases,
            onProgress: nil
        )
        #expect(result.values.count == 10)
        #expect(result.values[.crc32] == "CBF43926")
        #expect(result.values[.crc64] == "995DC9BBDF1939FA")
        #expect(result.values[.sha1] == "F7C3BC1D808E04732ADF679965CCC34CA7AE3441")
        #expect(result.values[.md5] == "25F9E794323B453885F5181F1B624D0B")
        #expect(result.values[.xxh64] == "8CB841DB40E6AE83")
        #expect(result.values[.sha3_256] == "87CD084D190E436F147322B90E7384F6A8E0676C99D21EF519EA718E51D45F9C")
        #expect(result.orderedValues.map(\.0) == ArchiveHashAlgorithm.allCases)
        #expect(ArchiveHashAlgorithm.parse("sha3-256") == .sha3_256)
        #expect(ArchiveHashAlgorithm.parse("BLAKE2sp") == .blake2sp)
    }

    @Test func integrityTestDetectsCorruption() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = SevenZipEngine(executableURL: advancedSevenZipExecutableURL())
        let archive = directory.appendingPathComponent("broken.zip")
        try Data("not an archive".utf8).write(to: archive)
        await #expect(throws: ArchiveError.self) {
            try await engine.testArchive(at: archive, password: nil, onProgress: nil)
        }
    }

    private func makeTemporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func advancedSevenZipExecutableURL() -> URL {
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
