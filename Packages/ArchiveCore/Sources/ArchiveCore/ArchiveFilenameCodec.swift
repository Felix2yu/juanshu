import CoreFoundation
import Foundation

/// 归档文件名的字符编码。7zz 以 `-sccUTF-8` 输出目录时，对未按 UTF-8 标记的文件名
/// 会把原始字节逐字节展开成 Latin-1 区间的 Unicode 字符（例如 GBK 的 `中文` 变成 `ÖÐÎÄ`）。
/// 该过程可逆：把这些字符还原成字节，再用原编码解码即可得到正确文件名。
public enum ArchiveFilenameEncoding: String, CaseIterable, Identifiable, Sendable, Hashable {
    case auto
    case utf8
    case gb18030
    case big5
    case shiftJIS
    case eucKR
    case windows1252
    case windows1251

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: "自动检测"
        case .utf8: "UTF-8"
        case .gb18030: "GB18030 / GBK"
        case .big5: "Big5"
        case .shiftJIS: "Shift-JIS"
        case .eucKR: "EUC-KR"
        case .windows1252: "Windows-1252"
        case .windows1251: "Windows-1251"
        }
    }

    public var foundationEncoding: String.Encoding? {
        switch self {
        case .auto, .utf8: .utf8
        case .gb18030: Self.cfEncoding(.GB_18030_2000)
        case .big5: Self.cfEncoding(.big5)
        case .shiftJIS: Self.cfEncoding(.shiftJIS)
        case .eucKR: Self.cfEncoding(.EUC_KR)
        case .windows1252: .windowsCP1252
        case .windows1251: .windowsCP1251
        }
    }

    /// 按该编码解释 7zz 输出的路径；已是正常 UTF-8（含 > U+00FF 字符）时保持不变。
    public func decode(rawPath: String) -> String {
        guard let bytes = Self.rawBytes(from: rawPath),
              let encoding = foundationEncoding,
              let decoded = String(data: bytes, encoding: encoding),
              Self.isAcceptable(decoded) else {
            return rawPath
        }
        return decoded
    }

    /// 从多个条目里推断最可能的编码；没有需要还原的条目时返回 `.utf8`。
    /// 自动模式以中文编码优先，繁体/日文/韩文等可手动切换覆盖。
    public static func detect(rawPaths: [String], utf8Flagged: [Bool]) -> ArchiveFilenameEncoding {
        let payloads = zip(rawPaths, utf8Flagged).compactMap { path, flagged -> Data? in
            guard !flagged else { return nil }
            return rawBytes(from: path)
        }
        guard !payloads.isEmpty else { return .utf8 }
        let candidates: [ArchiveFilenameEncoding] = [
            .gb18030, .big5, .shiftJIS, .eucKR, .windows1251, .windows1252
        ]
        for candidate in candidates {
            guard let encoding = candidate.foundationEncoding else { continue }
            var improved = false
            var valid = true
            for bytes in payloads {
                guard let decoded = String(data: bytes, encoding: encoding), isAcceptable(decoded) else {
                    valid = false
                    break
                }
                if decoded != String(decoding: bytes, as: UTF8.self) { improved = true }
            }
            if valid, improved { return candidate }
        }
        return .utf8
    }

    /// 仅当路径的所有字符都落在 Latin-1 区间且含高位字节时，才视为逐字节展开的乱码。
    /// 正常 UTF-8 中文路径至少含一个 > U+00FF 的字符，因而不会被误处理。
    public static func rawBytes(from path: String) -> Data? {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(path.utf8.count)
        var hasHighByte = false
        for scalar in path.unicodeScalars {
            guard scalar.value <= 0xFF else { return nil }
            let byte = UInt8(scalar.value)
            if byte > 0x7F { hasHighByte = true }
            bytes.append(byte)
        }
        return hasHighByte ? Data(bytes) : nil
    }

    private static func isAcceptable(_ text: String) -> Bool {
        guard !text.isEmpty, !text.contains("\u{FFFD}") else { return false }
        return !text.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    private static func cfEncoding(_ value: CFStringEncodings) -> String.Encoding? {
        let cfValue = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(value.rawValue))
        guard cfValue != kCFStringEncodingInvalidId else { return nil }
        return String.Encoding(rawValue: cfValue)
    }
}
