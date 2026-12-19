import Foundation
import ArchiveCore

public typealias ArchiveProgressHandler = @Sendable (ArchiveProgress) -> Void

public protocol ArchiveEngine: Actor {
    func listArchive(at url: URL, password: String?) async throws -> [ArchiveEntry]
    func extractEntry(_ entry: ArchiveEntry, from archiveURL: URL, password: String?, to destinationURL: URL, maximumSize: UInt64) async throws
    func extractAll(from archiveURL: URL, password: String?, to destinationURL: URL) async throws
    func createArchive(format: ArchiveFormat, inputURLs: [URL], outputURL: URL, compressionLevel: Int, password: String?, encryptHeaders: Bool) async throws

    func createArchive(
        format: ArchiveFormat,
        inputURLs: [URL],
        outputURL: URL,
        options: ArchiveCreationOptions,
        onProgress: ArchiveProgressHandler?
    ) async throws -> ArchiveCreationResult

    func extractAll(
        from archiveURL: URL,
        password: String?,
        to destinationURL: URL,
        options: ArchiveExtractionOptions,
        onProgress: ArchiveProgressHandler?
    ) async throws

    func testArchive(at url: URL, password: String?, onProgress: ArchiveProgressHandler?) async throws
    func checksum(at url: URL, onProgress: ArchiveProgressHandler?) async throws -> ArchiveChecksumResult
    func checksum(at url: URL, algorithms: [ArchiveHashAlgorithm], onProgress: ArchiveProgressHandler?) async throws -> ArchiveChecksumResult
    func applyMutation(_ mutation: ArchiveMutation, to archiveURL: URL, password: String?) async throws -> ArchiveMutationResult
}

public extension ArchiveEngine {
    func createArchive(
        format: ArchiveFormat,
        inputURLs: [URL],
        outputURL: URL,
        options: ArchiveCreationOptions,
        onProgress: ArchiveProgressHandler?
    ) async throws -> ArchiveCreationResult {
        let manifest = try ArchiveCreationEnumerator.enumerate(inputURLs: inputURLs, rules: options.filters)
        guard manifest.includedFileCount > 0 else { throw ArchiveError.allFilesFiltered }
        try await createArchive(
            format: format,
            inputURLs: inputURLs,
            outputURL: outputURL,
            compressionLevel: options.compressionLevel,
            password: options.password,
            encryptHeaders: options.encryptHeaders
        )
        onProgress?(ArchiveProgress(fractionCompleted: 1))
        return ArchiveCreationResult(outputURLs: [outputURL], manifest: manifest, tested: false)
    }

    func extractAll(
        from archiveURL: URL,
        password: String?,
        to destinationURL: URL,
        options: ArchiveExtractionOptions,
        onProgress: ArchiveProgressHandler?
    ) async throws {
        try await extractAll(from: archiveURL, password: password, to: destinationURL)
        onProgress?(ArchiveProgress(fractionCompleted: 1))
    }

    func testArchive(at url: URL, password: String?, onProgress: ArchiveProgressHandler?) async throws {
        throw ArchiveError.unsupportedOperation("此归档引擎不支持完整性测试")
    }

    func checksum(at url: URL, onProgress: ArchiveProgressHandler?) async throws -> ArchiveChecksumResult {
        throw ArchiveError.unsupportedOperation("此归档引擎不支持哈希计算")
    }

    func checksum(at url: URL, algorithms: [ArchiveHashAlgorithm], onProgress: ArchiveProgressHandler?) async throws -> ArchiveChecksumResult {
        let result = try await checksum(at: url, onProgress: onProgress)
        let requested = Set(algorithms)
        return ArchiveChecksumResult(
            byteCount: result.byteCount,
            sha256: result.sha256,
            crc32: result.crc32,
            values: result.values.filter { requested.contains($0.key) }
        )
    }

    func applyMutation(_ mutation: ArchiveMutation, to archiveURL: URL, password: String?) async throws -> ArchiveMutationResult {
        throw ArchiveError.unsupportedOperation("此归档引擎不支持修改归档内容")
    }
}
