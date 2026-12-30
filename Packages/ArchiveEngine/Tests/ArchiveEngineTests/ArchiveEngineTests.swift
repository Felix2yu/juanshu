import Foundation
import Testing
@testable import ArchiveEngine
@testable import ArchiveCore

@Suite("SevenZipEngine")
struct SevenZipEngineTests {
    @Test func previewWriterRejectsDataBeyondLimit() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = try PreviewFileWriter(destinationURL: directory.appendingPathComponent("preview.bin"), maximumSize: 4)

        #expect(writer.append(Data("1234".utf8)))
        #expect(!writer.append(Data("5".utf8)))
        #expect(throws: ArchiveError.sizeLimitExceeded) {
            try writer.finish()
        }
    }

    @Test func zipRoundTrip() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let first = directory.appendingPathComponent("a.txt")
        let second = directory.appendingPathComponent("b.txt")
        try "alpha".write(to: first, atomically: true, encoding: .utf8)
        try "beta".write(to: second, atomically: true, encoding: .utf8)

        let engine = SevenZipEngine(executableURL: sevenZipExecutableURL())
        let archive = directory.appendingPathComponent("sample.zip")
        try await engine.createArchive(format: .zip, inputURLs: [first, second], outputURL: archive, compressionLevel: 5, password: nil, encryptHeaders: false)

        let entries = try await engine.listArchive(at: archive, password: nil)
        #expect(Set(entries.map(\.name)) == ["a.txt", "b.txt"])

        let output = directory.appendingPathComponent("output", isDirectory: true)
        try await engine.extractAll(from: archive, password: nil, to: output)
        #expect(try String(contentsOf: output.appendingPathComponent("a.txt"), encoding: .utf8) == "alpha")
        #expect(try String(contentsOf: output.appendingPathComponent("b.txt"), encoding: .utf8) == "beta")
        _ = try runCommand("/usr/bin/unzip", arguments: ["-t", archive.path])
    }

    @Test func tarRoundTrip() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let input = directory.appendingPathComponent("note.txt")
        try "tar content".write(to: input, atomically: true, encoding: .utf8)
        let engine = SevenZipEngine(executableURL: sevenZipExecutableURL())
        let archive = directory.appendingPathComponent("sample.tar")
        try await engine.createArchive(format: .tar, inputURLs: [input], outputURL: archive, compressionLevel: 5, password: nil, encryptHeaders: false)

        let entries = try await engine.listArchive(at: archive, password: nil)
        #expect(entries.first?.name == "note.txt")
        let output = directory.appendingPathComponent("output", isDirectory: true)
        try await engine.extractAll(from: archive, password: nil, to: output)
        #expect(try String(contentsOf: output.appendingPathComponent("note.txt"), encoding: .utf8) == "tar content")
        _ = try runCommand("/usr/bin/tar", arguments: ["-tf", archive.path])
    }

    @Test func zipWithRelativeSymbolicLinksRoundTrips() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let root = directory.appendingPathComponent("App.framework", isDirectory: true)
        let version = root.appendingPathComponent("Versions/A", isDirectory: true)
        try FileManager.default.createDirectory(at: version, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try "binary".write(to: version.appendingPathComponent("Electron Framework"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            atPath: root.appendingPathComponent("Electron Framework").path,
            withDestinationPath: "Versions/A/Electron Framework"
        )
        try FileManager.default.createSymbolicLink(
            atPath: root.appendingPathComponent("Versions/Current").path,
            withDestinationPath: "A"
        )

        let archive = directory.appendingPathComponent("sample.zip")
        _ = try runCommand("/usr/bin/zip", arguments: ["-qry", archive.path, root.lastPathComponent], currentDirectoryURL: directory)
        let engine = SevenZipEngine(executableURL: sevenZipExecutableURL())
        let entries = try await engine.listArchive(at: archive, password: nil)
        let link = try #require(entries.first { $0.path == "App.framework/Electron Framework" })
        #expect(link.isSymbolicLink)

        let result = try await ArchiveExtractor(engine: engine).extract(
            archiveURL: archive,
            entries: entries,
            password: nil,
            destinationDirectory: directory
        )
        let extractedLink = result.finalURL.appendingPathComponent("Electron Framework")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: extractedLink.path) == "Versions/A/Electron Framework")
        #expect(try String(contentsOf: result.finalURL.appendingPathComponent("Versions/A/Electron Framework"), encoding: .utf8) == "binary")

        await #expect(throws: ArchiveError.self) {
            try await engine.extractEntry(
                link,
                from: archive,
                password: nil,
                to: directory.appendingPathComponent("preview.bin"),
                maximumSize: 1024
            )
        }
    }

    @Test func zipWithSymbolicLinkChainedThroughDirectoryLinkExtracts() async throws {
        // 典型 .app framework 结构：Sparkle -> Versions/Current/Sparkle，Versions/Current -> A。
        // 7zz 26 会把这些链接视为「经过另一个链接的危险链接」跳过，引擎需要在校验后补建。
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let root = directory.appendingPathComponent("App.framework", isDirectory: true)
        let version = root.appendingPathComponent("Versions/A", isDirectory: true)
        try FileManager.default.createDirectory(at: version, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try "binary".write(to: version.appendingPathComponent("Sparkle"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            atPath: root.appendingPathComponent("Versions/Current").path,
            withDestinationPath: "A"
        )
        try FileManager.default.createSymbolicLink(
            atPath: root.appendingPathComponent("Sparkle").path,
            withDestinationPath: "Versions/Current/Sparkle"
        )

        let archive = directory.appendingPathComponent("sample.zip")
        _ = try runCommand("/usr/bin/zip", arguments: ["-qry", archive.path, root.lastPathComponent], currentDirectoryURL: directory)
        let engine = SevenZipEngine(executableURL: sevenZipExecutableURL())
        let entries = try await engine.listArchive(at: archive, password: nil)

        let result = try await ArchiveExtractor(engine: engine).extract(
            archiveURL: archive,
            entries: entries,
            password: nil,
            destinationDirectory: directory
        )
        let extractedLink = result.finalURL.appendingPathComponent("Sparkle")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: extractedLink.path) == "Versions/Current/Sparkle")
        #expect(try String(contentsOf: result.finalURL.appendingPathComponent("Versions/Current/Sparkle"), encoding: .utf8) == "binary")
    }

    @Test func creatingArchivePreservesRelativeSymbolicLinks() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let root = directory.appendingPathComponent("App.framework", isDirectory: true)
        let version = root.appendingPathComponent("Versions/A", isDirectory: true)
        try FileManager.default.createDirectory(at: version, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try "binary".write(to: version.appendingPathComponent("Electron Framework"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            atPath: root.appendingPathComponent("Electron Framework").path,
            withDestinationPath: "Versions/A/Electron Framework"
        )

        let engine = SevenZipEngine(executableURL: sevenZipExecutableURL())
        let archive = directory.appendingPathComponent("created.zip")
        try await engine.createArchive(
            format: .zip,
            inputURLs: [root],
            outputURL: archive,
            compressionLevel: 5,
            password: nil,
            encryptHeaders: false
        )
        let entries = try await engine.listArchive(at: archive, password: nil)
        #expect(entries.first { $0.path == "App.framework/Electron Framework" }?.isSymbolicLink == true)

        let result = try await ArchiveExtractor(engine: engine).extract(
            archiveURL: archive,
            entries: entries,
            password: nil,
            destinationDirectory: directory
        )
        #expect(try FileManager.default.destinationOfSymbolicLink(
            atPath: result.finalURL.appendingPathComponent("Electron Framework").path
        ) == "Versions/A/Electron Framework")
    }

    @Test(arguments: ["tar.gz", "tgz"])
    func compoundTarIsExpandedInOnePass(_ ext: String) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let source = directory.appendingPathComponent("source", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try "compound".write(to: source.appendingPathComponent("note.txt"), atomically: true, encoding: .utf8)

        let archive = directory.appendingPathComponent("sample.\(ext)")
        _ = try runCommand("/usr/bin/tar", arguments: ["-czf", archive.path, "-C", source.path, "note.txt"])

        let engine = SevenZipEngine(executableURL: sevenZipExecutableURL())
        let entries = try await engine.listArchive(at: archive, password: nil)
        // 浏览时应直接看到内层文件，而不是中间产物 sample.tar；BSD tar 的 ._ 元数据不参与断言。
        let visibleEntries = entries.filter { !$0.isMetadata }
        #expect(visibleEntries.map(\.path) == ["note.txt"])

        let output = directory.appendingPathComponent("output", isDirectory: true)
        try await engine.extractAll(from: archive, password: nil, to: output)
        #expect(!FileManager.default.fileExists(atPath: output.appendingPathComponent("sample.tar").path))
        #expect(try String(contentsOf: output.appendingPathComponent("note.txt"), encoding: .utf8) == "compound")

        let entry = try #require(visibleEntries.first)
        let preview = directory.appendingPathComponent("preview.txt")
        try await engine.extractEntry(entry, from: archive, password: nil, to: preview, maximumSize: 1024)
        #expect(try String(contentsOf: preview, encoding: .utf8) == "compound")

        let extractionDirectory = directory.appendingPathComponent("planned", isDirectory: true)
        try FileManager.default.createDirectory(at: extractionDirectory, withIntermediateDirectories: true)
        let result = try await ArchiveExtractor(engine: engine).extract(
            archiveURL: archive,
            entries: entries,
            password: nil,
            destinationDirectory: extractionDirectory
        )
        #expect(result.finalURL.lastPathComponent == "note.txt")
        #expect(try String(contentsOf: result.finalURL, encoding: .utf8) == "compound")
    }

    @Test func zipAESRequiresCorrectPassword() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let input = directory.appendingPathComponent("secret.txt")
        try "classified".write(to: input, atomically: true, encoding: .utf8)
        let engine = SevenZipEngine(executableURL: sevenZipExecutableURL())
        let archive = directory.appendingPathComponent("secret.zip")
        try await engine.createArchive(format: .zip, inputURLs: [input], outputURL: archive, compressionLevel: 5, password: "correct horse", encryptHeaders: false)

        let unauthenticatedEntries = try await engine.listArchive(at: archive, password: nil)
        #expect(unauthenticatedEntries.first?.isEncrypted == true)
        await #expect(throws: ArchiveError.passwordRequired) {
            try await engine.extractAll(from: archive, password: nil, to: directory.appendingPathComponent("no-password-output"))
        }
        await #expect(throws: ArchiveError.incorrectPassword) {
            try await engine.extractAll(from: archive, password: "wrong", to: directory.appendingPathComponent("wrong-output"))
        }
        let entries = try await engine.listArchive(at: archive, password: "correct horse")
        #expect(entries.first?.name == "secret.txt")
        let output = directory.appendingPathComponent("output", isDirectory: true)
        try await engine.extractAll(from: archive, password: "correct horse", to: output)
        #expect(try String(contentsOf: output.appendingPathComponent("secret.txt"), encoding: .utf8) == "classified")
    }

    @Test func sevenZipHeaderEncryptionUsesStandardInputPassword() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let input = directory.appendingPathComponent("secret.txt")
        try "header encrypted".write(to: input, atomically: true, encoding: .utf8)
        let engine = SevenZipEngine(executableURL: sevenZipExecutableURL())
        let archive = directory.appendingPathComponent("locked.7z")
        let options = ArchiveCreationOptions(
            compressionLevel: 5,
            password: "stdin secret",
            encryptHeaders: true,
            testAfterCreation: false
        )
        _ = try await engine.createArchive(
            format: .sevenZip,
            inputURLs: [input],
            outputURL: archive,
            options: options,
            onProgress: nil
        )

        // 头加密时无密码连目录都读不到；密码经 stdin 传入后可读。
        await #expect(throws: (any Error).self) {
            _ = try await engine.listArchive(at: archive, password: nil)
        }
        let entries = try await engine.listArchive(at: archive, password: "stdin secret")
        #expect(entries.first?.name == "secret.txt")
        let output = directory.appendingPathComponent("output", isDirectory: true)
        try await engine.extractAll(from: archive, password: "stdin secret", to: output)
        #expect(try String(contentsOf: output.appendingPathComponent("secret.txt"), encoding: .utf8) == "header encrypted")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["JUANSHU_TEST_RAR"] != nil))
    func rarReadOnlyRoundTrip() async throws {
        let samplePath = try #require(ProcessInfo.processInfo.environment["JUANSHU_TEST_RAR"])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = SevenZipEngine(executableURL: sevenZipExecutableURL())
        let entries = try await engine.listArchive(at: URL(fileURLWithPath: samplePath), password: nil)
        #expect(!entries.isEmpty)
        let entry = try #require(entries.first)
        let preview = directory.appendingPathComponent("preview.txt")
        try await engine.extractEntry(entry, from: URL(fileURLWithPath: samplePath), password: nil, to: preview, maximumSize: 1024)
        #expect(try Data(contentsOf: preview).isEmpty)

        let output = directory.appendingPathComponent("output", isDirectory: true)
        try await engine.extractAll(from: URL(fileURLWithPath: samplePath), password: nil, to: output)
        #expect(try FileManager.default.contentsOfDirectory(atPath: output.path).isEmpty == false)
    }

    @Test func corruptedArchiveIsMapped() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = directory.appendingPathComponent("broken.zip")
        try Data("not an archive".utf8).write(to: archive)

        await #expect(throws: ArchiveError.corruptedArchive) {
            try await SevenZipEngine(executableURL: sevenZipExecutableURL()).listArchive(at: archive, password: nil)
        }
    }

    @Test func excessiveCompressionRatioIsRejectedBeforeExtraction() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let input = directory.appendingPathComponent("zeros.bin")
        try Data(repeating: 0, count: 1024 * 1024).write(to: input)
        let engine = SevenZipEngine(executableURL: sevenZipExecutableURL())
        let archive = directory.appendingPathComponent("bomb.zip")
        try await engine.createArchive(format: .zip, inputURLs: [input], outputURL: archive, compressionLevel: 9, password: nil, encryptHeaders: false)
        await #expect(throws: ArchiveError.compressionRatioExceeded) {
            _ = try await engine.listArchive(at: archive, password: nil)
        }
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent(".JuanshuStaging").path))
    }

    @Test func cancellationForceKillsUnresponsiveProcess() async throws {
        let runner = ProcessRunner()
        let start = ContinuousClock.now
        let task = Task {
            try await runner.run(
                executableURL: URL(fileURLWithPath: "/usr/bin/perl"),
                arguments: ["-e", "$SIG{TERM} = 'IGNORE'; sleep 60;"]
            )
        }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        let result = try await task.value
        #expect(result.exitCode != 0)
        // 取消后 2 秒 SIGTERM 升级为 SIGKILL；CI 并发跑测试时调度会慢一些，阈值留余量。
        #expect(start.duration(to: .now) < .seconds(10))
    }

    @Test func singleFileWithSurroundingSpacesRoundTrips() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let input = directory.appendingPathComponent(" spaced name .txt")
        try "spaced".write(to: input, atomically: true, encoding: .utf8)
        let engine = SevenZipEngine(executableURL: sevenZipExecutableURL())
        let archive = directory.appendingPathComponent("spaces.zip")
        try await engine.createArchive(format: .zip, inputURLs: [input], outputURL: archive, compressionLevel: 5, password: nil, encryptHeaders: false)
        let entries = try await engine.listArchive(at: archive, password: nil)
        #expect(entries.first?.path == " spaced name .txt")

        let output = directory.appendingPathComponent("output", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let result = try await ArchiveExtractor(engine: engine).extract(archiveURL: archive, entries: entries, password: nil, destinationDirectory: output)
        #expect(result.finalURL.lastPathComponent == " spaced name .txt")
        #expect(try String(contentsOf: result.finalURL, encoding: .utf8) == "spaced")
    }

    @Test func inheritedOutputPipesHaveBoundedDrainTimeout() async throws {
        let start = ContinuousClock.now
        let result = try await ProcessRunner().run(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "sleep 30 &"]
        )
        #expect(result.exitCode == 0)
        #expect(start.duration(to: .now) < .seconds(8))
    }

    @Test func everyCreatableFormatAcceptsFullOptionSet() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let input = directory.appendingPathComponent("payload.txt")
        try "payload".write(to: input, atomically: true, encoding: .utf8)
        let engine = SevenZipEngine(executableURL: sevenZipExecutableURL())
        // UI 可能携带全部默认值；引擎必须按能力表裁剪，不能把 -md 传给 zip/gzip。
        let fullOptions = ArchiveCreationOptions(
            compressionLevel: 6,
            solid: true,
            dictionarySizeBytes: 16 * 1024 * 1024,
            threadCount: 4,
            volumeSizeBytes: 0
        )

        for format in ArchiveFormat.allCases where format.isCreatable {
            let archive = directory.appendingPathComponent("\(format.rawValue).\(format.fileExtension)")
            let result = try await engine.createArchive(
                format: format,
                inputURLs: [input],
                outputURL: archive,
                options: fullOptions,
                onProgress: nil
            )
            #expect(!result.outputURLs.isEmpty, "\(format.rawValue) 应创建成功")
            let verifiedEntries = try await engine.listArchive(at: result.outputURLs[0], password: nil)
            #expect(!verifiedEntries.isEmpty, "\(format.rawValue) 应可列出条目")
        }
    }

    @Test func singleStreamFormatsRoundTrip() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let input = directory.appendingPathComponent("payload.txt")
        try "stream payload".write(to: input, atomically: true, encoding: .utf8)
        let engine = SevenZipEngine(executableURL: sevenZipExecutableURL())

        for (format, ext) in [(ArchiveFormat.gzip, "gz"), (.bzip2, "bz2"), (.xz, "xz")] {
            let archive = directory.appendingPathComponent("out.\(ext)")
            try await engine.createArchive(
                format: format,
                inputURLs: [input],
                outputURL: archive,
                compressionLevel: 6,
                password: nil,
                encryptHeaders: false
            )
            let entries = try await engine.listArchive(at: archive, password: nil)
            #expect(entries.count == 1)
            // gzip 头保留原文件名；bzip2/xz 是裸流，7zz 以归档名作条目名。
            let expectedName = ext == "gz" ? "payload.txt" : "out"
            #expect(entries.first?.name == expectedName)
            let output = directory.appendingPathComponent("out-\(ext)", isDirectory: true)
            try await engine.extractAll(from: archive, password: nil, to: output)
            #expect(try String(contentsOf: output.appendingPathComponent(expectedName), encoding: .utf8) == "stream payload")
        }
    }

    @Test func singleStreamFormatsRejectMultipleFilesAndPasswords() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let first = directory.appendingPathComponent("a.txt")
        let second = directory.appendingPathComponent("b.txt")
        try "a".write(to: first, atomically: true, encoding: .utf8)
        try "b".write(to: second, atomically: true, encoding: .utf8)
        let engine = SevenZipEngine(executableURL: sevenZipExecutableURL())

        do {
            try await engine.createArchive(
                format: .gzip,
                inputURLs: [first, second],
                outputURL: directory.appendingPathComponent("multi.gz"),
                compressionLevel: 6,
                password: nil,
                encryptHeaders: false
            )
            #expect(Bool(false), "多文件创建单流格式应当失败")
        } catch let error as ArchiveError {
            #expect(error == .singleStreamRequiresSingleFile("Gzip"))
        }

        do {
            try await engine.createArchive(
                format: .xz,
                inputURLs: [first],
                outputURL: directory.appendingPathComponent("secret.xz"),
                compressionLevel: 6,
                password: "should-be-rejected",
                encryptHeaders: false
            )
            #expect(Bool(false), "单流格式带密码应当失败")
        } catch let error as ArchiveError {
            guard case .unsupportedOperation = error else {
                #expect(Bool(false), "应抛 unsupportedOperation，实际为 \(error)")
                return
            }
        }
    }

    @Test func encryptedSevenZipRequiresCorrectPassword() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let input = directory.appendingPathComponent("secret.txt")
        try "classified".write(to: input, atomically: true, encoding: .utf8)
        let engine = SevenZipEngine(executableURL: sevenZipExecutableURL())
        let archive = directory.appendingPathComponent("secret.7z")
        try await engine.createArchive(format: .sevenZip, inputURLs: [input], outputURL: archive, compressionLevel: 5, password: "correct horse", encryptHeaders: true)

        await #expect(throws: ArchiveError.passwordRequired) {
            try await engine.listArchive(at: archive, password: nil)
        }
        let entries = try await engine.listArchive(at: archive, password: "correct horse")
        #expect(entries.first?.name == "secret.txt")
        await #expect(throws: ArchiveError.incorrectPassword) {
            try await engine.listArchive(at: archive, password: "wrong")
        }
        let output = directory.appendingPathComponent("output", isDirectory: true)
        try await engine.extractAll(from: archive, password: "correct horse", to: output)
        #expect(try String(contentsOf: output.appendingPathComponent("secret.txt"), encoding: .utf8) == "classified")
        await #expect(throws: ArchiveError.incorrectPassword) {
            try await engine.extractAll(from: archive, password: "wrong", to: directory.appendingPathComponent("wrong-output"))
        }
    }
}

@Suite("ArchiveExtractor")
struct ArchiveExtractorTests {
    @Test func flatArchiveCreatesUniqueWrapperAndCleansStaging() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let first = directory.appendingPathComponent("a.txt")
        let second = directory.appendingPathComponent("b.txt")
        try "alpha".write(to: first, atomically: true, encoding: .utf8)
        try "beta".write(to: second, atomically: true, encoding: .utf8)
        let engine = SevenZipEngine(executableURL: sevenZipExecutableURL())
        let archive = directory.appendingPathComponent("sample.zip")
        try await engine.createArchive(format: .zip, inputURLs: [first, second], outputURL: archive, compressionLevel: 5, password: nil, encryptHeaders: false)
        let entries = try await engine.listArchive(at: archive, password: nil)
        let extractor = ArchiveExtractor(engine: engine)

        let firstResult = try await extractor.extract(archiveURL: archive, entries: entries, password: nil, destinationDirectory: directory)
        #expect(firstResult.finalURL.lastPathComponent == "sample")
        #expect(!FileManager.default.fileExists(atPath: firstResult.finalURL.appendingPathComponent(".owner").path))
        #expect(try String(contentsOf: firstResult.finalURL.appendingPathComponent("a.txt"), encoding: .utf8) == "alpha")

        let secondResult = try await extractor.extract(archiveURL: archive, entries: entries, password: nil, destinationDirectory: directory)
        #expect(secondResult.finalURL.lastPathComponent == "sample 2")
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent(".JuanshuStaging").path))
    }

    @Test func singleFileKeepsBothOnCollision() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let sourceDirectory = directory.appendingPathComponent("source", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDirectory, withIntermediateDirectories: true)
        let input = sourceDirectory.appendingPathComponent("note.txt")
        try "new".write(to: input, atomically: true, encoding: .utf8)
        try "old".write(to: directory.appendingPathComponent("note.txt"), atomically: true, encoding: .utf8)
        let engine = SevenZipEngine(executableURL: sevenZipExecutableURL())
        let archive = directory.appendingPathComponent("notes.zip")
        try await engine.createArchive(format: .zip, inputURLs: [input], outputURL: archive, compressionLevel: 5, password: nil, encryptHeaders: false)
        let entries = try await engine.listArchive(at: archive, password: nil)

        let result = try await ArchiveExtractor(engine: engine).extract(archiveURL: archive, entries: entries, password: nil, destinationDirectory: directory)
        #expect(result.finalURL.lastPathComponent == "note 2.txt")
        #expect(try String(contentsOf: directory.appendingPathComponent("note.txt"), encoding: .utf8) == "old")
        #expect(try String(contentsOf: result.finalURL, encoding: .utf8) == "new")
    }

    @Test func extractedItemsHaveArchiveACLsRemoved() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let input = directory.appendingPathComponent("note.txt")
        try "safe".write(to: input, atomically: true, encoding: .utf8)
        let archiveURL = directory.appendingPathComponent("notes.zip")
        let entries = [ArchiveEntry(path: "note.txt", isDirectory: false, size: 4)]
        let engine = ACLInjectingEngine(sourceURL: input)

        let result = try await ArchiveExtractor(engine: engine).extract(archiveURL: archiveURL, entries: entries, password: nil, destinationDirectory: directory)
        let resultListing = try runCommand("/bin/ls", arguments: ["-lde", result.finalURL.path])
        #expect(!resultListing.contains("0: user:daemon:"))
        #expect(try String(contentsOf: result.finalURL, encoding: .utf8) == "safe")
    }

    @Test func externalSymbolicLinkIsRejectedBeforeSanitization() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let external = directory.appendingPathComponent("external.txt")
        try "outside".write(to: external, atomically: true, encoding: .utf8)
        let entries = [ArchiveEntry(path: "link", isDirectory: false, size: 0)]

        await #expect(throws: ArchiveError.unsafeSymbolicLink("link")) {
            try await ArchiveExtractor(engine: SymlinkInjectingEngine(destinationPath: external.path)).extract(
                archiveURL: directory.appendingPathComponent("malicious.zip"),
                entries: entries,
                password: nil,
                destinationDirectory: directory
            )
        }
        #expect(try String(contentsOf: external, encoding: .utf8) == "outside")
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent(".JuanshuStaging").path))
    }

    @Test func cancellationStopsExtractionAndCleansStaging() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = BlockingEngine()
        let entries = [ArchiveEntry(path: "note.txt", isDirectory: false, size: 1)]
        let task = Task {
            try await ArchiveExtractor(engine: engine).extract(
                archiveURL: directory.appendingPathComponent("notes.zip"),
                entries: entries,
                password: nil,
                destinationDirectory: directory
            )
        }

        await engine.waitForStart()
        task.cancel()
        await #expect(throws: ArchiveError.cancelled) {
            try await task.value
        }
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent(".JuanshuStaging").path))
    }

    @Test func cleanupStagingPreservesLiveTasks() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let root = directory.appendingPathComponent(".JuanshuStaging", isDirectory: true)
        let active = root.appendingPathComponent("\(ProcessInfo.processInfo.processIdentifier)-active", isDirectory: true)
        let stale = root.appendingPathComponent("\(Int32.max)-stale", isDirectory: true)
        try FileManager.default.createDirectory(at: active, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: stale, withIntermediateDirectories: true)

        ArchiveExtractor.cleanupStaging(in: directory)

        #expect(FileManager.default.fileExists(atPath: active.path))
        #expect(!FileManager.default.fileExists(atPath: stale.path))
    }

    @Test func extractionFailurePreservesOtherLiveStagingTask() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let root = directory.appendingPathComponent(".JuanshuStaging", isDirectory: true)
        let active = root.appendingPathComponent("\(ProcessInfo.processInfo.processIdentifier)-active", isDirectory: true)
        try FileManager.default.createDirectory(at: active, withIntermediateDirectories: true)
        let entries = [ArchiveEntry(path: "note.txt", isDirectory: false, size: 1)]

        do {
            _ = try await ArchiveExtractor(engine: NoOutputEngine()).extract(
                archiveURL: directory.appendingPathComponent("notes.zip"),
                entries: entries,
                password: nil,
                destinationDirectory: directory
            )
            Issue.record("Expected extraction to fail because the engine produced no file")
        } catch {}

        #expect(FileManager.default.fileExists(atPath: active.path))
    }

    @Test func failedReplaceRestoresOriginalFile() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let target = directory.appendingPathComponent("note.txt")
        try "original".write(to: target, atomically: true, encoding: .utf8)
        let entries = [ArchiveEntry(path: "note.txt", isDirectory: false, size: 1)]

        do {
            _ = try await ArchiveExtractor(engine: NoOutputEngine()).extract(
                archiveURL: directory.appendingPathComponent("notes.zip"),
                entries: entries,
                password: nil,
                destinationDirectory: directory,
                collisionPolicy: .replace
            )
            Issue.record("Expected extraction to fail because the engine produced no file")
        } catch {}

        #expect(try String(contentsOf: target, encoding: .utf8) == "original")
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent(".JuanshuStaging").path))
    }
}

private actor NoOutputEngine: ArchiveEngine {
    func extractAll(from archiveURL: URL, password: String?, to destinationURL: URL) async throws {}
    func listArchive(at url: URL, password: String?) async throws -> [ArchiveEntry] { [] }
    func extractEntry(_ entry: ArchiveEntry, from archiveURL: URL, password: String?, to destinationURL: URL, maximumSize: UInt64) async throws {}
    func createArchive(format: ArchiveFormat, inputURLs: [URL], outputURL: URL, compressionLevel: Int, password: String?, encryptHeaders: Bool) async throws {}
}

private actor SymlinkInjectingEngine: ArchiveEngine {
    let destinationPath: String

    init(destinationPath: String) { self.destinationPath = destinationPath }

    func extractAll(from archiveURL: URL, password: String?, to destinationURL: URL) async throws {
        try FileManager.default.createDirectory(at: destinationURL, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: destinationURL.appendingPathComponent("link").path,
            withDestinationPath: destinationPath
        )
    }

    func listArchive(at url: URL, password: String?) async throws -> [ArchiveEntry] { [] }
    func extractEntry(_ entry: ArchiveEntry, from archiveURL: URL, password: String?, to destinationURL: URL, maximumSize: UInt64) async throws {}
    func createArchive(format: ArchiveFormat, inputURLs: [URL], outputURL: URL, compressionLevel: Int, password: String?, encryptHeaders: Bool) async throws {}
}

private actor BlockingEngine: ArchiveEngine {
    private let (starts, startContinuation) = AsyncStream<Void>.makeStream()

    func waitForStart() async {
        for await _ in starts { return }
    }

    func extractAll(from archiveURL: URL, password: String?, to destinationURL: URL) async throws {
        startContinuation.yield()
        try await Task.sleep(for: .seconds(60))
    }

    func listArchive(at url: URL, password: String?) async throws -> [ArchiveEntry] { [] }
    func extractEntry(_ entry: ArchiveEntry, from archiveURL: URL, password: String?, to destinationURL: URL, maximumSize: UInt64) async throws {}
    func createArchive(format: ArchiveFormat, inputURLs: [URL], outputURL: URL, compressionLevel: Int, password: String?, encryptHeaders: Bool) async throws {}
}

private actor ACLInjectingEngine: ArchiveEngine {
    let sourceURL: URL

    init(sourceURL: URL) { self.sourceURL = sourceURL }

    func extractAll(from archiveURL: URL, password: String?, to destinationURL: URL) async throws {
        try FileManager.default.createDirectory(at: destinationURL, withIntermediateDirectories: true)
        let destination = destinationURL.appendingPathComponent(sourceURL.lastPathComponent)
        try FileManager.default.copyItem(at: sourceURL, to: destination)
        _ = try runCommand("/bin/chmod", arguments: ["+a#", "0", "user:daemon deny read", destination.path])
    }

    func listArchive(at url: URL, password: String?) async throws -> [ArchiveEntry] { [] }
    func extractEntry(_ entry: ArchiveEntry, from archiveURL: URL, password: String?, to destinationURL: URL, maximumSize: UInt64) async throws {}
    func createArchive(format: ArchiveFormat, inputURLs: [URL], outputURL: URL, compressionLevel: Int, password: String?, encryptHeaders: Bool) async throws {}
}

private func runCommand(_ executable: String, arguments: [String], currentDirectoryURL: URL? = nil) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.currentDirectoryURL = currentDirectoryURL
    let output = Pipe()
    process.standardOutput = output
    try process.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw ArchiveError.processFailed(process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
    return String(decoding: data, as: UTF8.self)
}

@Suite("流式压缩过滤器")
struct StreamFilterEngineTests {
    private func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    @Test func singleStreamFormatsRoundTrip() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let input = directory.appendingPathComponent("payload.txt")
        let payload = String(repeating: "流式压缩往返测试 ABC123\n", count: 600)
        try payload.write(to: input, atomically: true, encoding: .utf8)
        let engine = SevenZipEngine(executableURL: sevenZipExecutableURL())

        for (format, ext) in [
            (ArchiveFormat.zstd, "zst"), (.lz4, "lz4"), (.brotli, "br"), (.lzfse, "lzfse")
        ] {
            let archive = directory.appendingPathComponent("payload.txt.\(ext)")
            try await engine.createArchive(
                format: format, inputURLs: [input], outputURL: archive,
                options: ArchiveCreationOptions(compressionLevel: 6, testAfterCreation: true), onProgress: nil
            )
            let entries = try await engine.listArchive(at: archive, password: nil)
            #expect(entries.count == 1, "\(ext) 应列出唯一条目")
            #expect(entries[0].path == "payload.txt")
            let extracted = directory.appendingPathComponent("extracted-\(ext)")
            try await engine.extractAll(from: archive, password: nil, to: extracted)
            #expect(try String(contentsOf: extracted.appendingPathComponent("payload.txt"), encoding: .utf8) == payload)
        }
    }

    @Test func compoundTarFormatsRoundTrip() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("source", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let nested = source.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let first = source.appendingPathComponent("a.txt")
        let second = nested.appendingPathComponent("b.txt")
        let content = String(repeating: "复合 tar 流式往返 0123456789\n", count: 400)
        try "alpha".write(to: first, atomically: true, encoding: .utf8)
        try content.write(to: second, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            atPath: source.appendingPathComponent("link.txt").path, withDestinationPath: "a.txt"
        )
        let engine = SevenZipEngine(executableURL: sevenZipExecutableURL())

        for filter in ["zst", "lz4", "br", "lzfse"] {
            let archive = directory.appendingPathComponent("bundle.tar.\(filter)")
            _ = try await engine.createArchive(
                format: .tar, inputURLs: [source], outputURL: archive,
                options: ArchiveCreationOptions(compressionLevel: 6, testAfterCreation: true), onProgress: nil
            )
            #expect(ArchiveFormat.detect(from: archive) == .tar)
            #expect(ArchiveFormat.compoundTarFilter(at: archive) != nil)
            let entries = try await engine.listArchive(at: archive, password: nil)
            #expect(entries.contains { $0.path.hasSuffix("a.txt") })
            #expect(entries.contains { $0.path.hasSuffix("b.txt") })
            #expect(entries.contains { $0.isSymbolicLink })
            let output = directory.appendingPathComponent("out-\(filter)")
            try await engine.extractAll(from: archive, password: nil, to: output)
            let root = output.appendingPathComponent("source")
            #expect(try String(contentsOf: root.appendingPathComponent("a.txt"), encoding: .utf8) == "alpha")
            #expect(try String(contentsOf: root.appendingPathComponent("nested/b.txt"), encoding: .utf8) == content)
            #expect(try FileManager.default.destinationOfSymbolicLink(atPath: root.appendingPathComponent("link.txt").path) == "a.txt")
        }
    }

    @Test func compoundTarSupportsPAXLongNames() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let longName = String(repeating: "长文件名", count: 40) + ".txt"
        let input = directory.appendingPathComponent(longName)
        try "pax payload".write(to: input, atomically: true, encoding: .utf8)
        let engine = SevenZipEngine(executableURL: sevenZipExecutableURL())
        let archive = directory.appendingPathComponent("long.tar.br")
        _ = try await engine.createArchive(format: .tar, inputURLs: [input], outputURL: archive, options: .default, onProgress: nil)

        let entries = try await engine.listArchive(at: archive, password: nil)
        #expect(entries.count == 1)
        #expect(entries[0].path == longName)
        let output = directory.appendingPathComponent("extracted")
        try await engine.extractAll(from: archive, password: nil, to: output)
        #expect(try String(contentsOf: output.appendingPathComponent(longName), encoding: .utf8) == "pax payload")
    }

    @Test func compoundTarAnalysisCommands() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let input = directory.appendingPathComponent("notes.txt")
        try "first line\nneedle match\nlast line\n".write(to: input, atomically: true, encoding: .utf8)
        let engine = SevenZipEngine(executableURL: sevenZipExecutableURL())
        let archive = directory.appendingPathComponent("notes.tar.lz4")
        _ = try await engine.createArchive(format: .tar, inputURLs: [input], outputURL: archive, options: .default, onProgress: nil)

        let grep = try await engine.grep(
            at: archive, password: nil, entries: nil,
            options: ArchiveGrepOptions(pattern: "needle", isRegularExpression: false, isCaseSensitive: true, maxMatches: 10, includedExtensions: ["txt"]),
            onProgress: nil
        )
        #expect(grep.matches.count == 1)
        #expect(grep.matches[0].line.contains("needle match"))

        let digests = try await engine.entryDigests(
            at: archive, password: nil, entries: nil, includeSHA256: true,
            maximumEntrySize: 1024 * 1024, onProgress: nil
        )
        #expect(digests.count == 1)
        #expect(digests[0].sha256 != nil)

        let converted = directory.appendingPathComponent("converted.zip")
        _ = try await engine.convertArchive(
            at: archive, to: .zip, outputURL: converted, password: nil,
            creationOptions: .default, onProgress: nil
        )
        #expect(try await engine.listArchive(at: converted, password: nil).count == 1)
    }

    @Test func legacyCompoundTarCreationRoundTrip() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("source", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let first = source.appendingPathComponent("a.txt")
        let second = source.appendingPathComponent("b.txt")
        try "alpha".write(to: first, atomically: true, encoding: .utf8)
        try "beta".write(to: second, atomically: true, encoding: .utf8)
        let engine = SevenZipEngine(executableURL: sevenZipExecutableURL())

        for filter in ["gz", "bz2", "xz"] {
            let archive = directory.appendingPathComponent("bundle.tar.\(filter)")
            _ = try await engine.createArchive(
                format: .tar, inputURLs: [source], outputURL: archive,
                options: ArchiveCreationOptions(compressionLevel: 6, testAfterCreation: true), onProgress: nil
            )
            // 外层必须是压缩流（不是未压缩 tar 的 "source/" 头），否则复合 tar 流水线无法读取。
            let header = try Data(contentsOf: archive).prefix(8)
            #expect(header != Data("source/\0\0".utf8), "tar.\(filter) 必须由外层压缩器生成")
            let entries = try await engine.listArchive(at: archive, password: nil)
            #expect(entries.contains { $0.path.hasSuffix("a.txt") })
            #expect(entries.contains { $0.path.hasSuffix("b.txt") })
            let output = directory.appendingPathComponent("out-\(filter)")
            try await engine.extractAll(from: archive, password: nil, to: output)
            let root = output.appendingPathComponent("source")
            #expect(try String(contentsOf: root.appendingPathComponent("a.txt"), encoding: .utf8) == "alpha")
            #expect(try String(contentsOf: root.appendingPathComponent("b.txt"), encoding: .utf8) == "beta")
        }
    }
}

private func sevenZipExecutableURL() -> URL {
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
