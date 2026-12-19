import Foundation
import ArchiveCore

public struct ArchiveHashValues: Sendable {
    public let byteCount: UInt64
    public let values: [ArchiveHashAlgorithm: String]

    public init(byteCount: UInt64, values: [ArchiveHashAlgorithm: String]) {
        self.byteCount = byteCount
        self.values = values
    }
}

/// 用 7zz 的 `h -scrc*` 一次算出全部哈希；单靠应用自己实现无法覆盖 XXH64/BLAKE2sp 等算法。
public struct ArchiveHashService: Sendable {
    private let executableURL: URL
    private let processRunner = ProcessRunner()

    public init(executableURL: URL) {
        self.executableURL = executableURL
    }

    public func hashes(at url: URL) async throws -> ArchiveHashValues {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: url.path) else { throw ArchiveError.fileNotFound }
        let attributes = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard attributes.isRegularFile == true, let size = attributes.fileSize else { throw ArchiveError.fileNotFound }

        let result = try await processRunner.run(
            executableURL: executableURL,
            arguments: ["h", "-scrc*", "--", url.path]
        )
        try Task.checkCancellation()
        guard result.exitCode == 0 else {
            throw ArchiveError.processFailed(
                result.exitCode,
                result.standardErrorText.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }

        var values: [ArchiveHashAlgorithm: String] = [:]
        for line in result.standardOutputText.split(separator: "\n") {
            let tokens = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard tokens.count >= 4,
                  tokens[1].caseInsensitiveCompare("for") == .orderedSame,
                  tokens[2].replacingOccurrences(of: ":", with: "").caseInsensitiveCompare("data") == .orderedSame,
                  let algorithm = ArchiveHashAlgorithm.allCases.first(where: {
                      $0.sevenZipName.caseInsensitiveCompare(tokens[0]) == .orderedSame
                  }),
                  tokens[3].allSatisfy(\.isHexDigit) else { continue }
            values[algorithm] = tokens[3].uppercased()
        }
        guard !values.isEmpty else { throw ArchiveError.invalidListing }
        return ArchiveHashValues(byteCount: UInt64(max(0, size)), values: values)
    }
}
