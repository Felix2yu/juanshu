import Foundation
import Testing
@testable import ArchiveCore

@Suite("ArchiveCreationEnumerator")
struct ArchiveCreationEnumeratorTests {
    @Test func privacyDefaultsExcludeMetadataAndCountContents() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let root = directory.appendingPathComponent("payload", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("__MACOSX"), withIntermediateDirectories: true)
        try "keep".write(to: root.appendingPathComponent("keep.txt"), atomically: true, encoding: .utf8)
        try "drop".write(to: root.appendingPathComponent(".DS_Store"), atomically: true, encoding: .utf8)
        try "drop".write(to: root.appendingPathComponent("._keep.txt"), atomically: true, encoding: .utf8)
        try "drop".write(to: root.appendingPathComponent("__MACOSX/._keep.txt"), atomically: true, encoding: .utf8)

        let manifest = try ArchiveCreationEnumerator.enumerate(inputURLs: [root], rules: .privacyDefaults)
        #expect(manifest.includedFileCount == 1)
        #expect(manifest.excludedFileCount == 3)
        #expect(manifest.included.contains { $0.relativePath == "payload/keep.txt" })
        #expect(!manifest.included.contains { $0.relativePath.contains("__MACOSX") })
    }

    @Test func customRulesExcludeByPathSizeAndExtension() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let root = directory.appendingPathComponent("payload", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 100).write(to: root.appendingPathComponent("large.bin"))
        try "tiny".write(to: root.appendingPathComponent("small.tmp"), atomically: true, encoding: .utf8)
        try "keep".write(to: root.appendingPathComponent("keep.txt"), atomically: true, encoding: .utf8)

        let rules = ArchiveFilterRuleSet(rules: [
            ArchiveFilterRule(kind: .pathExtension, value: "tmp"),
            ArchiveFilterRule(kind: .maximumSize, value: "50")
        ], excludeMetadata: false)
        let manifest = try ArchiveCreationEnumerator.enumerate(inputURLs: [root], rules: rules)
        #expect(manifest.includedFileCount == 1)
        #expect(manifest.included.first { !$0.isDirectory }?.relativePath == "payload/keep.txt")
        #expect(manifest.excludedFileCount == 2)
    }

    @Test func relativeSymlinkedInputIsIncluded() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let root = directory.appendingPathComponent("payload/Versions/A", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try "binary".write(to: root.appendingPathComponent("Electron Framework"), atomically: true, encoding: .utf8)
        let link = directory.appendingPathComponent("payload/current")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "Versions/A/Electron Framework")

        let manifest = try ArchiveCreationEnumerator.enumerate(
            inputURLs: [directory.appendingPathComponent("payload")],
            rules: .privacyDefaults
        )
        let item = try #require(manifest.included.first { $0.relativePath == "payload/current" })
        #expect(item.isSymbolicLink)
        #expect(item.symbolicLinkTarget == "Versions/A/Electron Framework")
    }

    @Test func rejectingSymlinkedInputDoesNotEscape() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let external = directory.appendingPathComponent("external.txt")
        try "secret".write(to: external, atomically: true, encoding: .utf8)
        let link = directory.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: external)

        #expect(throws: ArchiveError.unsafeSymbolicLink("link.txt")) {
            try ArchiveCreationEnumerator.enumerate(inputURLs: [link], rules: .privacyDefaults)
        }
    }

    @Test func rejectingEscapingRelativeSymlinkedInput() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let root = directory.appendingPathComponent("payload/sub", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createSymbolicLink(
            atPath: root.appendingPathComponent("link").path,
            withDestinationPath: "../../../outside"
        )

        #expect(throws: ArchiveError.unsafeSymbolicLink("payload/sub/link")) {
            try ArchiveCreationEnumerator.enumerate(inputURLs: [directory.appendingPathComponent("payload")], rules: .privacyDefaults)
        }
    }
}

@Suite("ArchiveFormat 识别")
struct ArchiveFormatDetectionTests {
    @Test func detectsEveryDeclaredExtension() {
        for format in ArchiveFormat.allCases {
            for ext in format.pathExtensions {
                let url = URL(fileURLWithPath: "/tmp/sample.\(ext)")
                #expect(ArchiveFormat.detect(from: url) == format, ".\(ext) 应识别为 \(format.rawValue)")
            }
        }
    }

    @Test func compoundTarExtensionsMapToTar() {
        for ext in ["tar.gz", "tgz", "tar.bz2", "tbz2", "tar.xz", "txz", "tar.zst", "tzst",
                    "tar.lz4", "tlz4", "tar.br", "tbr", "tar.lzfse", "tlzfse"] {
            let url = URL(fileURLWithPath: "/tmp/sample.\(ext)")
            #expect(ArchiveFormat.detect(from: url) == .tar, ".\(ext) 应识别为 tar")
            #expect(ArchiveFormat.compoundTarFilter(at: url) != nil, ".\(ext) 应识别外层过滤器")
        }
    }

    @Test func streamFilterMagicDetection() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cases: [(String, [UInt8], ArchiveFormat)] = [
            ("sample.lz4", [0x04, 0x22, 0x4D, 0x18], .lz4),
            ("sample.tar.lz4", [0x04, 0x22, 0x4D, 0x18], .tar),
            ("sample.lzfse", Array("bvxn".utf8), .lzfse),
            ("sample.tar.lzfse", Array("bvx2".utf8), .tar)
        ]
        for (name, bytes, expected) in cases {
            let url = directory.appendingPathComponent(name)
            try Data(bytes).write(to: url)
            #expect(ArchiveFormat.detect(from: url) == expected, "\(name) 魔数识别")
        }
    }

    @Test func creatableFormatsAndSingleStreamFlags() {
        #expect(ArchiveFormat.allCases.filter(\.isCreatable) == [
            .zip, .tar, .sevenZip, .gzip, .bzip2, .xz, .zstd, .lz4, .brotli, .lzfse
        ])
        #expect(ArchiveFormat.allCases.filter(\.isSingleStream) == [
            .gzip, .bzip2, .xz, .zstd, .lz4, .brotli, .lzfse
        ])
        for format in ArchiveFormat.allCases where !format.isCreatable {
            #expect(CompressionPreset.presets(for: format).isEmpty)
        }
        for format in ArchiveFormat.allCases where format.isSingleStream {
            #expect(CompressionPreset.presets(for: format).contains { $0.id.hasSuffix("recommended") })
        }
    }

    @Test func unknownExtensionReturnsNil() {
        #expect(ArchiveFormat.detect(from: URL(fileURLWithPath: "/tmp/sample.txt")) == nil)
    }

    @Test func fallsBackToContentForUnknownExtensions() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let signatures: [(ArchiveFormat, [UInt8])] = [
            (.zip, [0x50, 0x4B, 0x03, 0x04]),
            (.sevenZip, [0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C]),
            (.rar, [0x52, 0x61, 0x72, 0x21, 0x1A, 0x07]),
            (.gzip, [0x1F, 0x8B]),
            (.bzip2, Array("BZh9".utf8)),
            (.xz, [0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00]),
            (.zstd, [0x28, 0xB5, 0x2F, 0xFD]),
            (.z, [0x1F, 0x9D]),
            (.ar, Array("!<arch>\n".utf8)),
            (.rpm, [0xED, 0xAB, 0xEE, 0xDB]),
            (.cab, Array("MSCF".utf8)),
            (.chm, Array("ITSF".utf8)),
            (.wim, Array("MSWIM".utf8)),
            (.xar, Array("xar!".utf8)),
            (.cpio, Array("070701".utf8))
        ]
        for (format, signature) in signatures {
            let url = directory.appendingPathComponent("payload.bin")
            try Data(signature).write(to: url)
            #expect(ArchiveFormat.detect(from: url) == format, "签名应识别为 \(format.rawValue)")
        }

        for name in ["payload.ipa", "payload.jar", "payload.apk", "payload.docx"] {
            let url = directory.appendingPathComponent(name)
            try Data([0x50, 0x4B, 0x03, 0x04]).write(to: url)
            #expect(ArchiveFormat.detect(from: url) == .zip, "\(name) 应按 ZIP 打开")
        }

        var iso = Data(repeating: 0, count: 32_774)
        iso.replaceSubrange(32_769..<32_774, with: Array("CD001".utf8))
        let isoURL = directory.appendingPathComponent("disc.bin")
        try iso.write(to: isoURL)
        #expect(ArchiveFormat.detect(from: isoURL) == .iso)

        var dmg = Data(repeating: 0, count: 1024)
        dmg.replaceSubrange(512..<516, with: Array("koly".utf8))
        let dmgURL = directory.appendingPathComponent("image.bin")
        try dmg.write(to: dmgURL)
        #expect(ArchiveFormat.detect(from: dmgURL) == .dmg)

        let unknown = directory.appendingPathComponent("plain.bin")
        try Data("plain text".utf8).write(to: unknown)
        #expect(ArchiveFormat.detect(from: unknown) == nil)
    }

    @Test func magicWinsOverWrongExtension() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let cases: [(String, [UInt8], ArchiveFormat)] = [
            ("mislabeled.zip", [0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C], .sevenZip),
            ("mislabeled.7z", [0x50, 0x4B, 0x03, 0x04], .zip),
            ("mislabeled.rar", [0x1F, 0x8B], .gzip),
            ("noextension", [0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C], .sevenZip)
        ]
        for (name, signature, expected) in cases {
            let url = directory.appendingPathComponent(name)
            try Data(signature).write(to: url)
            #expect(ArchiveFormat.detect(from: url) == expected, "\(name) 应按魔数识别为 \(expected.rawValue)")
        }
    }

    @Test func sharedStreamMagicDisambiguatedByExtension() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let cases: [(ext: String, short: String, single: ArchiveFormat, magic: [UInt8])] = [
            ("gz", "tgz", .gzip, [0x1F, 0x8B]),
            ("bz2", "tbz2", .bzip2, Array("BZh9".utf8)),
            ("xz", "txz", .xz, [0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00]),
            ("zst", "tzst", .zstd, [0x28, 0xB5, 0x2F, 0xFD])
        ]
        for item in cases {
            let body = Data(item.magic)
            let plain = directory.appendingPathComponent("data.\(item.ext)")
            let tar = directory.appendingPathComponent("data.tar.\(item.ext)")
            let tarShort = directory.appendingPathComponent("data.\(item.short)")
            let volume = directory.appendingPathComponent("data.tar.\(item.ext).001")
            for url in [plain, tar, tarShort, volume] { try body.write(to: url) }
            #expect(ArchiveFormat.detect(from: plain) == item.single, ".\(item.ext) 应为单流")
            #expect(ArchiveFormat.detect(from: tar) == .tar, ".tar.\(item.ext) 应为复合 tar")
            #expect(ArchiveFormat.detect(from: tarShort) == .tar, ".\(item.short) 应为复合 tar")
            #expect(ArchiveFormat.detect(from: volume) == .tar, "分卷复合后缀应为复合 tar")
            #expect(ArchiveFormat.isCompoundTar(at: tar) == true)
            #expect(ArchiveFormat.isCompoundTar(at: plain) == false)
        }
    }
}

@Suite("FormatCapabilities")
struct FormatCapabilitiesTests {
    @Test func everyCreatableFormatHasCapabilities() {
        for format in ArchiveFormat.allCases where format.isCreatable {
            #expect(format.capabilities != nil, "\(format.rawValue) 应有能力表")
        }
        for format in ArchiveFormat.allCases where !format.isCreatable {
            #expect(format.capabilities == nil, "\(format.rawValue) 不应有能力表")
        }
    }

    @Test func capabilityRulesMatchSevenZip() {
        let sevenZip = ArchiveFormat.sevenZip.capabilities!
        #expect(sevenZip.supportsSolid)
        #expect(sevenZip.supportsHeaderEncryption)
        #expect(sevenZip.dictionaryOptions != nil)

        let zip = ArchiveFormat.zip.capabilities!
        #expect(!zip.supportsSolid)
        #expect(zip.dictionaryOptions == nil) // 实测 zip 传 -md 失败
        #expect(zip.supportsPassword)

        let tar = ArchiveFormat.tar.capabilities!
        #expect(tar.levelRange == nil)
        #expect(!tar.supportsThreads)
        #expect(!tar.supportsPassword)

        for format in [ArchiveFormat.gzip, .bzip2, .xz] {
            let caps = format.capabilities!
            #expect(caps.requiresSingleFile)
            #expect(!caps.supportsPassword)
        }
        #expect(ArchiveFormat.bzip2.capabilities!.dictionaryOptions != nil)
        #expect(ArchiveFormat.gzip.capabilities!.dictionaryOptions == nil)
        #expect(ArchiveFormat.xz.capabilities!.supportsSolid)
    }
}

@Suite("CompressionPreset")
struct CompressionPresetTests {
    @Test func formatSpecificPresets() {
        #expect(CompressionPreset.presets(for: .zip).map(\.compressionLevel) == [0, 6, 9])
        #expect(CompressionPreset.presets(for: .tar).count == 1)
        #expect(CompressionPreset.presets(for: .sevenZip).contains { $0.solid && $0.volumeSizeBytes > 0 })
        #expect(CompressionPreset.presets(for: .rar).isEmpty)
    }
}
