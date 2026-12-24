import Foundation
import Testing
@testable import ArchiveCore

struct ArchiveListStreamParserTests {
    private let sample = """
    Path = good/a.txt
    Folder = -
    Size = 5
    Packed Size = 5
    Modified = 2026-12-24 12:00:00.0000000
    CRC = 3C11A8D1
    Encrypted = -
    Method = Store
    Characteristics = UTF8

    Path = good/
    Folder = +
    Size = 0
    Packed Size = 0
    Modified = 2026-12-24 12:00:00.0000000
    Encrypted = -
    Method = Store

    """

    @Test func chunkedStreamMatchesBatchParse() throws {
        let expected = try ArchiveListParser.parseListing(sample, encoding: .auto)
        for chunkSize in [1, 2, 7, 13, 64] {
            let parser = ArchiveListParser.StreamParser(encoding: .auto)
            let bytes = Array(sample.utf8)
            var offset = 0
            while offset < bytes.count {
                let end = min(offset + chunkSize, bytes.count)
                parser.consume(Data(bytes[offset..<end]))
                offset = end
            }
            let actual = try parser.finish()
            #expect(actual.encoding == expected.encoding)
            #expect(actual.entries.count == expected.entries.count)
            for (lhs, rhs) in zip(actual.entries, expected.entries) {
                #expect(lhs.path == rhs.path)
                #expect(lhs.isDirectory == rhs.isDirectory)
                #expect(lhs.size == rhs.size)
                #expect(lhs.crc32 == rhs.crc32)
                #expect(lhs.method == rhs.method)
                #expect(lhs.modifiedDate == rhs.modifiedDate)
            }
        }
    }

    @Test func crlfAndMultiByteUTF8AcrossChunkBoundary() throws {
        let text = sample
            .replacingOccurrences(of: "\n", with: "\r\n")
            .replacingOccurrences(of: "good/a.txt", with: "中文目录/测试文件.txt")
        let bytes = Array(text.utf8)
        let parser = ArchiveListParser.StreamParser(encoding: .auto)
        for index in stride(from: 0, to: bytes.count, by: 3) {
            parser.consume(Data(bytes[index..<min(index + 3, bytes.count)]))
        }
        let listing = try parser.finish()
        #expect(listing.entries.count == 2)
        #expect(listing.entries.first?.path == "中文目录/测试文件.txt")
    }

    @Test func emptyOutputThrowsEmptyArchive() {
        let parser = ArchiveListParser.StreamParser(encoding: .auto)
        #expect(throws: ArchiveError.emptyArchive) { try parser.finish() }
    }

    @Test func duplicatePathThrows() {
        let parser = ArchiveListParser.StreamParser(encoding: .auto)
        parser.consume(Data((sample + sample).utf8))
        #expect(throws: ArchiveError.self) { try parser.finish() }
    }
}
