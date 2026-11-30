import Foundation
import ArchiveCore
import CryptoKit

public struct ArchiveChecksumService: Sendable {
    private static let crcTable: [UInt32] = (0..<256).map { value in
        var crc = UInt32(value)
        for _ in 0..<8 {
            crc = (crc >> 1) ^ (crc & 1 == 0 ? 0 : 0xEDB8_8320)
        }
        return crc
    }

    public init() {}

    public func checksum(at url: URL, onProgress: ArchiveProgressHandler?) async throws -> ArchiveChecksumResult {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: url.path) else { throw ArchiveError.fileNotFound }
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true, let total = values.fileSize else { throw ArchiveError.fileNotFound }
        let totalBytes = UInt64(max(0, total))
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }

        var hasher = SHA256()
        var crc: UInt32 = 0xFFFF_FFFF
        var processed: UInt64 = 0
        let estimator = ArchiveProgressEstimator()
        let chunkSize = 1024 * 1024

        while true {
            try Task.checkCancellation()
            guard let data = try input.read(upToCount: chunkSize), !data.isEmpty else { break }
            hasher.update(data: data)
            crc = Self.updateCRC32(crc, data: data)
            processed += UInt64(data.count)
            onProgress?(estimator.update(totalBytes == 0 ? 1 : Double(processed) / Double(totalBytes)))
        }
        onProgress?(estimator.finish())
        return ArchiveChecksumResult(
            byteCount: totalBytes,
            sha256: hasher.finalize().map { String(format: "%02x", $0) }.joined(),
            crc32: String(format: "%08X", ~crc)
        )
    }

    private static func updateCRC32(_ initial: UInt32, data: Data) -> UInt32 {
        var crc = initial
        for byte in data {
            crc = (crc >> 8) ^ crcTable[Int((crc ^ UInt32(byte)) & 0xFF)]
        }
        return crc
    }
}
