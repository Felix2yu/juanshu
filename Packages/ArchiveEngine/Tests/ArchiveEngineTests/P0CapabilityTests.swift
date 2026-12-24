import Foundation
import Testing
@testable import ArchiveEngine
@testable import ArchiveCore

@Suite("P0 能力：选中解压 / 编码 / 抢救 / 分卷")
struct P0CapabilityTests {
    @Test func selectedExtractionOnlyWritesChosenEntries() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let root = directory.appendingPathComponent("payload", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try "A".write(to: root.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try "B".write(to: root.appendingPathComponent("b.txt"), atomically: true, encoding: .utf8)
        try "C".write(to: root.appendingPathComponent("c.txt"), atomically: true, encoding: .utf8)

        let engine = SevenZipEngine(executableURL: sevenZipURL())
        let archive = directory.appendingPathComponent("selected.zip")
        _ = try await engine.createArchive(
            format: .zip, inputURLs: [root], outputURL: archive,
            options: ArchiveCreationOptions(compressionLevel: 0, testAfterCreation: false), onProgress: nil
        )
        let entries = try await engine.listArchive(at: archive, password: nil)
        let chosen = entries.filter { $0.path == "payload/b.txt" }
        #expect(chosen.count == 1)

        let output = directory.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let result = try await ArchiveExtractor(engine: engine).extract(
            archiveURL: archive,
            entries: entries,
            password: nil,
            destinationDirectory: output,
            selectedPaths: chosen.map(\.enginePath)
        )
        #expect(result.finalURL.lastPathComponent == "payload")
        #expect(try String(contentsOf: result.finalURL.appendingPathComponent("b.txt"), encoding: .utf8) == "B")
        #expect(!FileManager.default.fileExists(atPath: result.finalURL.appendingPathComponent("a.txt").path))
        #expect(!FileManager.default.fileExists(atPath: result.finalURL.appendingPathComponent("c.txt").path))
    }

    @Test func gbkZipRecoversChineseNamesAndExtractsToChinesePaths() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = directory.appendingPathComponent("gbk.zip")
        try runPython("""
        import zipfile, struct, sys
        path = sys.argv[1]
        with zipfile.ZipFile(path, 'w', compression=zipfile.ZIP_DEFLATED) as z:
            name = '中文目录/测试文件.txt'.encode('gbk')
            info = zipfile.ZipInfo('dummy')
            info.filename = name.decode('latin1')
            info.compress_type = zipfile.ZIP_DEFLATED
            info.flag_bits = 0
            z.writestr(info, b'hello gbk')
        data = bytearray(open(path, 'rb').read())
        for offset, field in [(data.find(b'PK\\x03\\x04') + 6, None), (data.find(b'PK\\x01\\x02') + 8, None)]:
            flag = struct.unpack_from('<H', data, offset)[0]
            struct.pack_into('<H', data, offset, flag & ~0x800)
        open(path, 'wb').write(data)
        """, archive.path)

        let engine = SevenZipEngine(executableURL: sevenZipURL())
        let listing = try await engine.listArchive(at: archive, password: nil, encoding: .auto)
        #expect(listing.encoding == .gb18030)
        #expect(listing.entries.map(\.path) == ["中文目录/测试文件.txt"])
        #expect(listing.entries[0].rawPath == "ÖÐÎÄÄ¿Â¼/²âÊÔÎÄ¼þ.txt")

        let output = directory.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let result = try await ArchiveExtractor(engine: engine).extract(
            archiveURL: archive, entries: listing.entries, password: nil, destinationDirectory: output
        )
        let chineseFile = result.finalURL.appendingPathComponent("测试文件.txt")
        #expect(FileManager.default.fileExists(atPath: chineseFile.path))
        #expect(try String(contentsOf: chineseFile, encoding: .utf8) == "hello gbk")
        #expect(!FileManager.default.fileExists(atPath: result.finalURL.appendingPathComponent("²âÊÔÎÄ¼þ.txt").path))
    }

    @Test func salvageKeepsGoodEntriesWhenKeepBrokenEnabled() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = directory.appendingPathComponent("corrupt.zip")
        try runPython("""
        import zipfile, sys
        path = sys.argv[1]
        with zipfile.ZipFile(path, 'w', compression=zipfile.ZIP_DEFLATED) as z:
            z.writestr('good/hello.txt', b'hello world good' * 20)
            z.writestr('bad/broken.txt', b'corrupt me please' * 20)
        data = bytearray(open(path, 'rb').read())
        with zipfile.ZipFile(path) as z:
            for info in z.infolist():
                if info.filename == 'bad/broken.txt':
                    start = info.header_offset + 30 + len(info.filename.encode('latin1'))
                    for k in range(start, min(start + info.compress_size, len(data))):
                        data[k] ^= 0x55
        open(path, 'wb').write(data)
        """, archive.path)

        let engine = SevenZipEngine(executableURL: sevenZipURL())
        let entries = try await engine.listArchive(at: archive, password: nil)
        let output = directory.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let result = try await ArchiveExtractor(engine: engine).extract(
            archiveURL: archive,
            entries: entries,
            password: nil,
            destinationDirectory: output,
            options: ArchiveExtractionOptions(keepBroken: true)
        )
        #expect(result.isPartial)
        #expect(result.failedPaths.contains("bad/broken.txt"))
        #expect(try String(contentsOf: result.finalURL.appendingPathComponent("good/hello.txt"), encoding: .utf8) == String(repeating: "hello world good", count: 20))
        #expect(!FileManager.default.fileExists(atPath: result.finalURL.appendingPathComponent("bad/broken.txt").path))

        let strictOutput = directory.appendingPathComponent("strict", isDirectory: true)
        try FileManager.default.createDirectory(at: strictOutput, withIntermediateDirectories: true)
        await #expect(throws: ArchiveError.self) {
            try await ArchiveExtractor(engine: engine).extract(
                archiveURL: archive, entries: entries, password: nil, destinationDirectory: strictOutput
            )
        }
    }

    @Test func volumeSetResolvesFromAnyVolumeAndReportsMissingOnes() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let input = directory.appendingPathComponent("data.bin")
        try Data((0..<262_144).map { _ in UInt8.random(in: .min ... .max) }).write(to: input)

        let engine = SevenZipEngine(executableURL: sevenZipURL())
        let output = directory.appendingPathComponent("split.7z")
        let created = try await engine.createArchive(
            format: .sevenZip, inputURLs: [input], outputURL: output,
            options: ArchiveCreationOptions(compressionLevel: 0, volumeSizeBytes: 64 * 1024, testAfterCreation: false),
            onProgress: nil
        )
        #expect(created.outputURLs.count >= 3)
        let secondVolume = created.outputURLs[1]
        let set = try #require(ArchiveVolumeSet.detect(for: secondVolume))
        #expect(set.isVolumeSet)
        #expect(set.archiveURL == created.outputURLs[0])
        #expect(set.missingVolumes.isEmpty)
        let entriesFromSecond = try await engine.listArchive(at: secondVolume, password: nil)
        #expect(entriesFromSecond.map(\.name) == ["data.bin"])

        try FileManager.default.removeItem(at: created.outputURLs[1])
        await #expect(throws: ArchiveError.missingVolumes([created.outputURLs[1].lastPathComponent])) {
            try await engine.listArchive(at: created.outputURLs[0], password: nil)
        }
    }

    @Test func replaceExistingDirectoryMovesOriginalToTrash() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let root = directory.appendingPathComponent("payload", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try "new".write(to: root.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)

        let engine = SevenZipEngine(executableURL: sevenZipURL())
        let archive = directory.appendingPathComponent("single-dir.zip")
        _ = try await engine.createArchive(
            format: .zip, inputURLs: [root], outputURL: archive,
            options: ArchiveCreationOptions(compressionLevel: 0, testAfterCreation: false), onProgress: nil
        )
        let entries = try await engine.listArchive(at: archive, password: nil)

        let output = directory.appendingPathComponent("out", isDirectory: true)
        let existing = output.appendingPathComponent("payload", isDirectory: true)
        try FileManager.default.createDirectory(at: existing, withIntermediateDirectories: true)
        try "old".write(to: existing.appendingPathComponent("old.txt"), atomically: true, encoding: .utf8)

        let extractor = ArchiveExtractor(engine: engine)
        let kept = try await extractor.extract(
            archiveURL: archive, entries: entries, password: nil,
            destinationDirectory: output, collisionPolicy: .keepBoth
        )
        #expect(kept.finalURL.lastPathComponent == "payload 2")
        #expect(FileManager.default.fileExists(atPath: existing.appendingPathComponent("old.txt").path))

        let replaced = try await extractor.extract(
            archiveURL: archive, entries: entries, password: nil,
            destinationDirectory: output, collisionPolicy: .replace
        )
        #expect(replaced.finalURL == existing)
        #expect(FileManager.default.fileExists(atPath: existing.appendingPathComponent("new.txt").path))
        #expect(!FileManager.default.fileExists(atPath: existing.appendingPathComponent("old.txt").path))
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

    private func runPython(_ script: String, _ argument: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-c", script, argument]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.standardError
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }
}
