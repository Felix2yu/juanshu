import Foundation

public struct ArchiveListing: Sendable {
    public let entries: [ArchiveEntry]
    /// 实际用于显示路径的编码（自动模式下为检测到的编码）。
    public let encoding: ArchiveFilenameEncoding

    public init(entries: [ArchiveEntry], encoding: ArchiveFilenameEncoding) {
        self.entries = entries
        self.encoding = encoding
    }
}

public enum ArchiveListParser {
    public static func parse(_ output: String) throws -> [ArchiveEntry] {
        try parseListing(output, encoding: .auto).entries
    }

    /// 解析 7zz `l -slt -ba -sccUTF-8` 输出，并按文件名编码还原非 UTF-8 条目名。
    public static func parseListing(
        _ output: String,
        encoding: ArchiveFilenameEncoding = .auto
    ) throws -> ArchiveListing {
        var stream = StreamParser(encoding: encoding)
        stream.consume(Data(output.utf8))
        return try stream.finish()
    }

    /// 逐块消费 7zz `-slt` 输出。按字节切行保证 UTF-8 多字节字符跨块时不会损坏，
    /// 且只保留解析后的紧凑记录，避免 10 万条目归档同时持有整份 stdout 与切分数组。
    public final class StreamParser: @unchecked Sendable {
        private let encoding: ArchiveFilenameEncoding
        private let lock = NSLock()
        private let dateFormatter: DateFormatter = {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone.current
            formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSSSSS"
            return formatter
        }()
        private var pendingBytes: [UInt8] = []
        private var recordLines: [[UInt8]] = []
        private var rawRecords: [RawRecord] = []

        public init(encoding: ArchiveFilenameEncoding = .auto) {
            self.encoding = encoding
        }

        public func consume(_ data: Data) {
            lock.lock()
            defer { lock.unlock() }
            data.withUnsafeBytes { raw in
                pendingBytes.reserveCapacity(pendingBytes.count + data.count)
                var start = 0
                for index in 0..<raw.count {
                    let byte = raw[index]
                    if byte == 0x0A || byte == 0x0D {
                        if index > start {
                            pendingBytes.append(contentsOf: raw[start..<index])
                        }
                        flushLine()
                        // \r\n 时 \r 已结束一行，紧随的 \n 仅触发一次空行刷新。
                        start = index + 1
                    }
                }
                if start < raw.count {
                    pendingBytes.append(contentsOf: raw[start..<raw.count])
                }
            }
        }

        public func finish() throws -> ArchiveListing {
            lock.lock()
            defer { lock.unlock() }
            if !pendingBytes.isEmpty { flushLine() }
            flushRecord()
            return try buildListing(from: rawRecords, encoding: encoding)
        }

        private func flushLine() {
            if pendingBytes.contains(where: { $0 != 0x20 && $0 != 0x09 && $0 != 0x0D }) {
                recordLines.append(pendingBytes)
            } else {
                flushRecord()
            }
            pendingBytes.removeAll(keepingCapacity: true)
        }

        private func flushRecord() {
            guard !recordLines.isEmpty else { return }
            if let record = parseRecord(recordLines) {
                rawRecords.append(record)
            }
            recordLines.removeAll(keepingCapacity: true)
        }

        /// 直接按 UTF-8 字节切分键值，避免逐字段触发 Character 索引与 ICU 空白裁剪。
        private func parseRecord(_ lines: [[UInt8]]) -> RawRecord? {
            var fields: [String: String] = [:]
            fields.reserveCapacity(lines.count)
            var utf8Flagged = false
            for rawLine in lines {
                guard let separator = rawLine.firstIndex(of: 0x3D) else { continue } // '='
                let key = String(decoding: trimASCIIWhitespace(rawLine[..<separator]), as: UTF8.self)
                let valueSlice = rawLine[(separator + 1)...]
                let value: String
                if key == "Path" {
                    // 7zz 固定输出 "Path = <路径>"，只去掉分隔后的一个空格，保留文件名前导空格。
                    let slice = valueSlice.first == 0x20 ? valueSlice.dropFirst() : valueSlice
                    value = String(decoding: slice, as: UTF8.self)
                } else {
                    let trimmed = trimASCIIWhitespace(valueSlice)
                    value = String(decoding: trimmed, as: UTF8.self)
                    if key == "Characteristics", containsASCIIUTF8Flag(trimmed) {
                        utf8Flagged = true
                    }
                }
                if fields.updateValue(value, forKey: key) != nil {
                    // 单条记录重复字段仍按目录表损坏处理；交由 finish 统一抛出。
                    return RawRecord(invalid: true)
                }
            }
            guard let rawPathField = fields["Path"], !rawPathField.isEmpty else { return nil }
            var rawPath = rawPathField
            if rawPath.hasSuffix("/") { rawPath.removeLast() }
            guard !rawPath.isEmpty else { return nil }
            return RawRecord(
                rawPath: rawPath,
                pathHasTrailingSlash: rawPathField.hasSuffix("/"),
                folder: fields["Folder"],
                size: fields["Size"],
                packedSize: fields["Packed Size"],
                modified: fields["Modified"],
                encrypted: fields["Encrypted"],
                method: fields["Method"],
                attributes: fields["Attributes"],
                crc: fields["CRC"],
                utf8Flagged: utf8Flagged,
                invalid: false
            )
        }

        private func isASCIIWhitespace(_ byte: UInt8) -> Bool {
            byte == 0x20 || byte == 0x09 || byte == 0x0D
        }

        private func trimASCIIWhitespace(_ bytes: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
            var head = bytes.startIndex
            var tail = bytes.endIndex
            while head < tail, isASCIIWhitespace(bytes[head]) { head += 1 }
            while tail > head, isASCIIWhitespace(bytes[tail - 1]) { tail -= 1 }
            return bytes[head..<tail]
        }

        private func containsASCIIUTF8Flag(_ values: ArraySlice<UInt8>) -> Bool {
            let token: [UInt8] = [0x55, 0x54, 0x46, 0x38] // UTF8
            guard values.count >= token.count else { return false }
            for index in values.startIndex...(values.endIndex - token.count) {
                var matched = true
                for offset in 0..<token.count {
                    let byte = values[index + offset]
                    let normalized = byte >= 0x61 && byte <= 0x7A ? byte - 0x20 : byte
                    if normalized != token[offset] { matched = false; break }
                }
                if matched { return true }
            }
            return false
        }

        private struct RawRecord {
            var rawPath: String = ""
            var pathHasTrailingSlash: Bool = false
            var folder: String?
            var size: String?
            var packedSize: String?
            var modified: String?
            var encrypted: String?
            var method: String?
            var attributes: String?
            var crc: String?
            var utf8Flagged: Bool = false
            var invalid: Bool = false
        }

        private func buildListing(
            from records: [RawRecord],
            encoding: ArchiveFilenameEncoding
        ) throws -> ArchiveListing {
            if records.contains(where: \.invalid) { throw ArchiveError.invalidListing }
            let resolvedEncoding: ArchiveFilenameEncoding = encoding == .auto
                ? ArchiveFilenameEncoding.detect(
                    rawPaths: records.map(\.rawPath),
                    utf8Flagged: records.map(\.utf8Flagged)
                )
                : encoding

            var entries: [ArchiveEntry] = []
            entries.reserveCapacity(records.count)
            var seenPaths = Set<String>()
            var seenRawPaths = Set<String>()
            seenPaths.reserveCapacity(records.count)
            seenRawPaths.reserveCapacity(records.count)

            for item in records {
                let decodedPath = resolvedEncoding == .utf8 ? item.rawPath : resolvedEncoding.decode(rawPath: item.rawPath)
                // 展示路径统一斜杠并去掉 `./` 前缀，避免 Windows ZIP / 带 `./` 的 TAR 在
                // 浏览、解压映射与 diff 中与普通路径对不上；传给 7zz 的原始路径保留在 rawPath。
                let displayPath = ArchivePathValidator.normalizedDisplayPath(decodedPath)
                guard seenPaths.insert(displayPath).inserted else { throw ArchiveError.duplicatePath(displayPath) }
                guard seenRawPaths.insert(item.rawPath).inserted else { throw ArchiveError.duplicatePath(item.rawPath) }

                let rawIsDirectory = item.folder == "+" || item.pathHasTrailingSlash
                let isDirectory = rawIsDirectory || isDirectoryAttribute(item.attributes)
                entries.append(
                    ArchiveEntry(
                        path: displayPath,
                        isDirectory: isDirectory,
                        size: UInt64(item.size ?? "0") ?? 0,
                        compressedSize: UInt64(item.packedSize ?? "") ?? nil,
                        modifiedDate: parseDate(item.modified ?? ""),
                        isEncrypted: item.encrypted == "+",
                        method: item.method,
                        attributes: item.attributes,
                        rawPath: displayPath == item.rawPath ? nil : item.rawPath,
                        crc32: item.crc
                    )
                )
            }

            guard !entries.isEmpty else { throw ArchiveError.emptyArchive }
            return ArchiveListing(entries: entries, encoding: encoding == .auto ? resolvedEncoding : encoding)
        }

        /// 部分 7zz 版本只在 Attributes 里用 `D`/`d` 标记目录，不输出 `Folder = +`。
        private func isDirectoryAttribute(_ attributes: String?) -> Bool {
            guard let attributes else { return false }
            let tokens = attributes.split(whereSeparator: \.isWhitespace)
            let unixMode = tokens.first { $0.first.map(String.init) != "A" } ?? tokens.first
            return tokens.contains { $0 == "D" || $0.hasPrefix("D_") } || unixMode?.hasPrefix("d") == true
        }

        private func parseDate(_ value: String) -> Date? {
            guard !value.isEmpty else { return nil }
            return dateFormatter.date(from: value)
        }
    }
}
