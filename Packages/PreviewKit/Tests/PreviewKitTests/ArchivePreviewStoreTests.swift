import Foundation
import Testing
@testable import PreviewKit
import ArchiveCore
import ArchiveEngine

@MainActor
@Suite("ArchivePreviewStore")
struct ArchivePreviewStoreTests {
    @Test func textPreviewLoadsExtractedContent() async {
        let engine = PreviewTestEngine()
        let store = ArchivePreviewStore(engine: engine)
        let entry = ArchiveEntry(path: "note.txt", isDirectory: false, size: 12)

        await store.prepare(entry: entry, archiveURL: URL(fileURLWithPath: "/tmp/test.zip"), password: nil)

        #expect(store.textContent == "hello preview")
        #expect(store.previewURL == nil)
        #expect(store.errorMessage == nil)
        store.cleanup()
    }

    @Test func actualFileSizeEnforcesPreviewLimit() async {
        let engine = PreviewTestEngine()
        let store = ArchivePreviewStore(engine: engine, maximumEntrySize: 4)
        let entry = ArchiveEntry(path: "note.txt", isDirectory: false, size: 1)

        await store.prepare(entry: entry, archiveURL: URL(fileURLWithPath: "/tmp/test.zip"), password: nil)

        #expect(store.textContent == nil)
        #expect(store.previewURL == nil)
        #expect(store.errorMessage?.contains("预览限制") == true)
        #expect(!store.isLoading)
        store.cleanup()
    }

    @Test func configuredLimitIsPassedToEngine() async {
        let engine = PreviewTestEngine()
        let store = ArchivePreviewStore(engine: engine, maximumEntrySize: 13)
        let entry = ArchiveEntry(path: "note.txt", isDirectory: false, size: 13)

        await store.prepare(entry: entry, archiveURL: URL(fileURLWithPath: "/tmp/test.zip"), password: nil)

        #expect(store.textContent == "hello preview")
        #expect(await engine.receivedMaximumSize == 13)
        store.cleanup()
    }

    @Test func staleCompletionDoesNotReplaceLatestPreview() async {
        let engine = ControlledPreviewEngine()
        let store = ArchivePreviewStore(engine: engine)
        let slow = ArchiveEntry(path: "slow.txt", isDirectory: false, size: 4)
        let fast = ArchiveEntry(path: "fast.txt", isDirectory: false, size: 4)
        let archiveURL = URL(fileURLWithPath: "/tmp/test.zip")
        let slowTask = Task { @MainActor in
            await store.prepare(entry: slow, archiveURL: archiveURL, password: nil)
        }
        await engine.waitForSlowRequest()

        await store.prepare(entry: fast, archiveURL: archiveURL, password: nil)
        #expect(store.textContent == "fast.txt")
        await engine.releaseSlow()
        await slowTask.value

        #expect(store.textContent == "fast.txt")
        #expect(store.errorMessage == nil)
        #expect(!store.isLoading)
        store.cleanup()
    }
}

private actor ControlledPreviewEngine: ArchiveEngine {
    private var slowRequested: CheckedContinuation<Void, Never>?
    private var slowRelease: CheckedContinuation<Void, Never>?

    func waitForSlowRequest() async {
        await withCheckedContinuation { slowRequested = $0 }
    }

    func releaseSlow() {
        slowRelease?.resume()
        slowRelease = nil
    }

    func listArchive(at url: URL, password: String?) async throws -> [ArchiveEntry] { [] }

    func extractEntry(_ entry: ArchiveEntry, from archiveURL: URL, password: String?, to destinationURL: URL, maximumSize: UInt64) async throws {
        if entry.name == "slow.txt" {
            slowRequested?.resume()
            slowRequested = nil
            await withCheckedContinuation { slowRelease = $0 }
        }
        try FileManager.default.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(entry.name.utf8).write(to: destinationURL)
    }

    func extractAll(from archiveURL: URL, password: String?, to destinationURL: URL) async throws {}
    func createArchive(format: ArchiveFormat, inputURLs: [URL], outputURL: URL, compressionLevel: Int, password: String?, encryptHeaders: Bool) async throws {}
}

private actor PreviewTestEngine: ArchiveEngine {
    private(set) var receivedMaximumSize: UInt64?

    func listArchive(at url: URL, password: String?) async throws -> [ArchiveEntry] { [] }

    func extractEntry(_ entry: ArchiveEntry, from archiveURL: URL, password: String?, to destinationURL: URL, maximumSize: UInt64) async throws {
        receivedMaximumSize = maximumSize
        try FileManager.default.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("hello preview".utf8).write(to: destinationURL)
    }

    func extractAll(from archiveURL: URL, password: String?, to destinationURL: URL) async throws {}

    func createArchive(format: ArchiveFormat, inputURLs: [URL], outputURL: URL, compressionLevel: Int, password: String?, encryptHeaders: Bool) async throws {}
}
