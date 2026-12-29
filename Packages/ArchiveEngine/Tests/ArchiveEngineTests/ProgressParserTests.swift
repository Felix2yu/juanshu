import Foundation
import Testing
@testable import ArchiveEngine

@Suite("SevenZipProgressParser")
struct ProgressParserTests {
    @Test func readsPercentageFieldInsteadOfTrailingFilenameDigits() {
        let parser = SevenZipProgressParser()
        // 真实 7zz 输出：“ 30% 1 - src/data99.bin”，文件名里的 99 不能被当成百分比。
        #expect(parser.consume(Data(" 30% 1 - src/data99.bin".utf8)) == 0.30)
        #expect(parser.consume(Data("\u{08}\u{08}  45% 2 - src/data100.bin".utf8)) == 0.45)
    }

    @Test func percentageSplitAcrossChunksIsStillRecognized() {
        let parser = SevenZipProgressParser()
        #expect(parser.consume(Data("\n  0%\u{08}\u{08}    \u{08}\u{08}  8".utf8)) == 0)
        #expect(parser.consume(Data("% 1 - src/data1.bin".utf8)) == 0.08)
        #expect(parser.consume(Data("\u{08}\u{08} 59% 2 - src/data2.bin".utf8)) == 0.59)
    }

    @Test func percentSignInsideFileNameIsIgnored() {
        let parser = SevenZipProgressParser()
        #expect(parser.consume(Data(" 12% 1 - 100%done.txt".utf8)) == 0.12)
        #expect(parser.consume(Data("\u{08}\u{08}  \u{08}\u{08} 100% 2".utf8)) == 1.0)
    }

    @Test func malformedOrLargeNumbersDoNotMoveProgress() {
        let parser = SevenZipProgressParser()
        #expect(parser.consume(Data("\n 12345% 1 - file".utf8)) == 0)
        #expect(parser.consume(Data("\n 999% 1 - file".utf8)) == 0)
        #expect(parser.consume(Data("\n 42 % 1 - file".utf8)) == 0)
    }
}
