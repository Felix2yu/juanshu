import Foundation
import Testing
@testable import ArchiveEngine
@testable import ArchiveCore

@Suite("归档局部修改")
struct ArchiveMutationTests {
    @Test func deleteRenameAndAddRoundTrip() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let root = directory.appendingPathComponent("payload", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try "one".write(to: root.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try "two".write(to: root.appendingPathComponent("b.txt"), atomically: true, encoding: .utf8)
        try "three".write(to: root.appendingPathComponent("sub/c.txt"), atomically: true, encoding: .utf8)

        let engine = SevenZipEngine(executableURL: mutationSevenZipExecutableURL())
        let archive = directory.appendingPathComponent("data.zip")
        try await engine.createArchive(
            format: .zip,
            inputURLs: [root],
            outputURL: archive,
            compressionLevel: 6,
            password: nil,
            encryptHeaders: false
        )
        _ = try await engine.applyMutation(.delete(paths: ["./payload/b.txt"]), to: archive, password: nil)
        _ = try await engine.applyMutation(.rename(path: "payload/a.txt", to: "payload/renamed.txt"), to: archive, password: nil)
        let addition = directory.appendingPathComponent("new.txt")
        try "four".write(to: addition, atomically: true, encoding: .utf8)
        let result = try await engine.applyMutation(
            .add(files: [addition], paths: ["sub/new.txt"]),
            to: archive,
            password: nil
        )

        let paths = Set(result.entries.map(\.path))
        #expect(paths.contains("payload/renamed.txt"))
        #expect(paths.contains("payload/sub/c.txt"))
        #expect(paths.contains("sub/new.txt"))
        #expect(!paths.contains("payload/a.txt"))
        #expect(!paths.contains("payload/b.txt"))

        let destination = directory.appendingPathComponent("unpacked", isDirectory: true)
        try await engine.extractAll(from: archive, password: nil, to: destination)
        #expect(try String(contentsOf: destination.appendingPathComponent("payload/renamed.txt"), encoding: .utf8) == "one")
        #expect(try String(contentsOf: destination.appendingPathComponent("sub/new.txt"), encoding: .utf8) == "four")
    }

    @Test func unsafePathsAreRejectedWithoutTouchingArchive() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let input = directory.appendingPathComponent("one.txt")
        try "one".write(to: input, atomically: true, encoding: .utf8)
        let engine = SevenZipEngine(executableURL: mutationSevenZipExecutableURL())
        let archive = directory.appendingPathComponent("data.7z")
        try await engine.createArchive(
            format: .sevenZip,
            inputURLs: [input],
            outputURL: archive,
            compressionLevel: 6,
            password: nil,
            encryptHeaders: false
        )
        let before = try await engine.listArchive(at: archive, password: nil)
        await #expect(throws: ArchiveError.unsafePath("../escape.txt")) {
            try await engine.applyMutation(.delete(paths: ["../escape.txt"]), to: archive, password: nil)
        }
        await #expect(throws: ArchiveError.unsafePath("/tmp/escape.txt")) {
            try await engine.applyMutation(.rename(path: "one.txt", to: "/tmp/escape.txt"), to: archive, password: nil)
        }
        await #expect(throws: ArchiveError.self) {
            try await engine.applyMutation(.add(files: [input], paths: ["a.txt", "b.txt"]), to: archive, password: nil)
        }
        await #expect(throws: ArchiveError.self) {
            try await engine.applyMutation(.delete(paths: ["missing.txt"]), to: archive, password: nil)
        }
        #expect(try await engine.listArchive(at: archive, password: nil) == before)
    }

    @Test func encryptedArchiveCanBeMutatedWithPassword() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let input = directory.appendingPathComponent("secret.txt")
        try "secret".write(to: input, atomically: true, encoding: .utf8)
        let engine = SevenZipEngine(executableURL: mutationSevenZipExecutableURL())
        let archive = directory.appendingPathComponent("secret.7z")
        try await engine.createArchive(
            format: .sevenZip,
            inputURLs: [input],
            outputURL: archive,
            compressionLevel: 6,
            password: "pass123",
            encryptHeaders: true
        )
        let result = try await engine.applyMutation(
            .rename(path: "secret.txt", to: "renamed.txt"),
            to: archive,
            password: "pass123"
        )
        #expect(result.entries.map(\.path) == ["renamed.txt"])
    }

    @Test func addedSymbolicLinkIsPreserved() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let input = directory.appendingPathComponent("target.txt")
        try "data".write(to: input, atomically: true, encoding: .utf8)
        let engine = SevenZipEngine(executableURL: mutationSevenZipExecutableURL())
        let archive = directory.appendingPathComponent("links.zip")
        try await engine.createArchive(
            format: .zip,
            inputURLs: [input],
            outputURL: archive,
            compressionLevel: 6,
            password: nil,
            encryptHeaders: false
        )

        let staged = directory.appendingPathComponent("staging", isDirectory: true)
        try FileManager.default.createDirectory(at: staged, withIntermediateDirectories: true)
        try "data".write(to: staged.appendingPathComponent("target.txt"), atomically: true, encoding: .utf8)
        let link = staged.appendingPathComponent("alias.txt")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "target.txt")
        _ = try await engine.applyMutation(.add(files: [link], paths: ["alias.txt"]), to: archive, password: nil)

        let entries = try await engine.listArchive(at: archive, password: nil)
        #expect(entries.first { $0.path == "alias.txt" }?.isSymbolicLink == true)
        let destination = directory.appendingPathComponent("unpacked", isDirectory: true)
        try await engine.extractAll(from: archive, password: nil, to: destination)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: destination.appendingPathComponent("alias.txt").path) == "target.txt")
    }

    private func makeTemporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func mutationSevenZipExecutableURL() -> URL {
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
