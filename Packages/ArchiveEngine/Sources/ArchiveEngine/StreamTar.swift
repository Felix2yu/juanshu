import Darwin
import Foundation
import ArchiveCore

/// 无中间落盘的 POSIX ustar / PAX 流式读写器，供流式压缩过滤器直接串联。
public enum StreamTar {
    public static let blockSize = 512
    private static let chunkSize = 64 * 1024

    public struct Record: Sendable {
        public let path: String
        public let isDirectory: Bool
        public let isSymbolicLink: Bool
        public let size: UInt64
        public let mode: UInt16
        public let modifiedDate: Date?
        public let linkTarget: String?

        public var archiveEntry: ArchiveEntry {
            ArchiveEntry(
                path: path,
                isDirectory: isDirectory,
                size: size,
                modifiedDate: modifiedDate,
                attributes: isSymbolicLink ? "lrwxrwxrwx" : (isDirectory ? "drwxr-xr-x" : "-rw-r--r--")
            )
        }
    }

    /// 创建 POSIX pipe；调用方负责关闭不使用的端。
    public struct Pipe: Sendable {
        public let readFD: Int32
        public let writeFD: Int32

        public init() throws {
            var descriptors = [Int32](repeating: -1, count: 2)
            guard pipe(&descriptors) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EPIPE)
            }
            readFD = descriptors[0]
            writeFD = descriptors[1]
        }

        public func closeRead() { _ = Darwin.close(readFD) }
        public func closeWrite() { _ = Darwin.close(writeFD) }
    }

    // MARK: - 写入

    public static func write(
        items: [ArchiveFileItem],
        to outputFD: Int32,
        progress: (@Sendable (UInt64) -> Bool)? = nil,
        shouldCancel: (@Sendable () -> Bool)? = nil
    ) throws {
        var writtenBytes: UInt64 = 0
        for item in items {
            try checkCancel(shouldCancel)
            var name = item.relativePath
            let linkTarget = item.symbolicLinkTarget
            var size: UInt64 = 0
            if item.isDirectory { name += "/" }
            else if !item.isSymbolicLink { size = item.size }

            let mode: UInt16 = item.isDirectory ? 0o755 : (item.isSymbolicLink ? 0o777 : 0o644)
            let mtime = Int64(item.modifiedDate?.timeIntervalSince1970 ?? 0)
            var pax: [String] = []
            if name.utf8.count > 100 {
                pax.append(paxRecord(key: "path", value: name))
            }
            if let linkTarget, linkTarget.utf8.count > 100 {
                pax.append(paxRecord(key: "linkpath", value: linkTarget))
            }
            if size > 0o777_777_777_77 {
                pax.append(paxRecord(key: "size", value: String(size)))
            }
            if !pax.isEmpty {
                let headerName = "PaxHeaders/\((name as NSString).lastPathComponent)"
                try writePAX(pax.joined(), name: headerName, to: outputFD, shouldCancel: shouldCancel)
            }

            var header = [UInt8](repeating: 0, count: blockSize)
            let (prefix, shortName) = splitName(name)
            writeString(shortName, into: &header, at: 0, length: 100)
            writeOctal(UInt64(mode), into: &header, at: 100, length: 8)
            writeOctal(0, into: &header, at: 108, length: 8)
            writeOctal(0, into: &header, at: 116, length: 8)
            if size <= 0o777_777_777_77 {
                writeOctal(size, into: &header, at: 124, length: 12)
            } else {
                // PAX 头已记录真实大小，基础头留空表示由扩展头覆盖。
                writeOctal(0, into: &header, at: 124, length: 12)
            }
            writeOctal(UInt64(max(0, mtime)), into: &header, at: 136, length: 12)
            for index in 148..<156 { header[index] = 0x20 }
            header[156] = item.isDirectory ? 0x35 : (item.isSymbolicLink ? 0x32 : 0x30)
            if let linkTarget {
                writeString(linkTarget, into: &header, at: 157, length: 100)
            }
            writeString("ustar", into: &header, at: 257, length: 6)
            header[263] = 0x30
            header[264] = 0x30
            writeString(prefix, into: &header, at: 345, length: 155)
            let checksum = header.reduce(UInt64(0)) { $0 + UInt64($1) }
            writeOctal(checksum, into: &header, at: 148, length: 7)
            try writeAll(outputFD, header)
            writtenBytes += UInt64(blockSize)

            if item.isDirectory || item.isSymbolicLink {
                continue
            }
            let handle = try FileHandle(forReadingFrom: item.url)
            defer { try? handle.close() }
            var remaining = size
            while remaining > 0 {
                try checkCancel(shouldCancel)
                let chunk = try handle.read(upToCount: Int(min(remaining, UInt64(chunkSize)))) ?? Data()
                guard !chunk.isEmpty else { throw ArchiveError.corruptedArchive }
                try chunk.withUnsafeBytes { raw in
                    try writeAll(outputFD, raw.bindMemory(to: UInt8.self))
                }
                remaining -= UInt64(chunk.count)
                writtenBytes += UInt64(chunk.count)
                if let progress, !progress(writtenBytes) { throw ArchiveError.cancelled }
            }
            let remainder = Int(size % UInt64(blockSize))
            let padding = remainder == 0 ? 0 : blockSize - remainder
            if padding > 0 {
                try writeAll(outputFD, [UInt8](repeating: 0, count: padding))
            }
        }
        try writeAll(outputFD, [UInt8](repeating: 0, count: blockSize * 2))
    }

    // MARK: - 读取

    public static func read(
        from inputFD: Int32,
        shouldCancel: (@Sendable () -> Bool)? = nil,
        onStart: (Record) throws -> Void,
        onData: (Record, UnsafePointer<UInt8>, Int) throws -> Void,
        onEnd: (Record) throws -> Void
    ) throws {
        var pax: [String: String] = [:]
        var gnuLongName: String?
        var gnuLongLink: String?
        var recordCount = 0

        while true {
            try checkCancel(shouldCancel)
            var block = [UInt8](repeating: 0, count: blockSize)
            let readBytes = try readExact(inputFD, into: &block)
            if readBytes == 0 { break }
            guard readBytes == blockSize else { throw ArchiveError.corruptedArchive }
            if block.allSatisfy({ $0 == 0 }) { break }

            guard let header = parseHeader(block) else {
                let field = block[148..<156].map { String(format: "%02x", $0) }.joined()
                var expected: UInt64 = 0
                for i in 0..<blockSize { expected += UInt64((i >= 148 && i < 156) ? 0x20 : block[i]) }
                throw ArchiveError.corruptedArchive
            }
            let type = header.typeFlag
            let dataBlocks = Int((header.size + UInt64(blockSize - 1)) / UInt64(blockSize))

            if type == 0x78 || type == 0x67 { // x / g PAX 扩展头
                let payload = try readPayload(inputFD, byteCount: Int(header.size), shouldCancel: shouldCancel)
                if type == 0x78 {
                    pax.merge(parsePAX(payload), uniquingKeysWith: { _, new in new })
                }
                continue
            }
            if type == 0x4C || type == 0x4B { // L / K GNU 长名
                let payload = try readPayload(inputFD, byteCount: Int(header.size), shouldCancel: shouldCancel)
                let text = String(decoding: payload.prefix(while: { $0 != 0 }), as: UTF8.self)
                if type == 0x4C { gnuLongName = text } else { gnuLongLink = text }
                continue
            }

            guard type == 0x30 || type == 0x00 || type == 0x35 || type == 0x32 else {
                throw ArchiveError.unsupportedEntryType(header.name)
            }
            recordCount += 1
            guard recordCount <= ArchivePathValidator.defaultLimits.maximumEntryCount else {
                throw ArchiveError.entryLimitExceeded
            }
            var name = pax["path"] ?? gnuLongName ?? header.name
            let isDirectory = type == 0x35 || name.hasSuffix("/")
            if isDirectory && !name.hasSuffix("/") { name += "/" }
            let linkTarget = pax["linkpath"] ?? gnuLongLink ?? header.linkName
            let size = pax["size"].flatMap(UInt64.init) ?? header.size
            let record = Record(
                path: name,
                isDirectory: isDirectory,
                isSymbolicLink: type == 0x32,
                size: size,
                mode: UInt16(truncatingIfNeeded: header.mode & 0o7777),
                modifiedDate: header.mtime > 0 ? Date(timeIntervalSince1970: TimeInterval(header.mtime)) : nil,
                linkTarget: linkTarget.isEmpty ? nil : linkTarget
            )

            // PAX 头仅对紧随其后的记录生效。
            pax.removeAll()
            gnuLongName = nil
            gnuLongLink = nil

            try onStart(record)
            var remainingBlocks = dataBlocks
            var consumed = 0
            while remainingBlocks > 0 {
                try checkCancel(shouldCancel)
                var dataBlock = [UInt8](repeating: 0, count: blockSize)
                let count = try readExact(inputFD, into: &dataBlock)
                guard count == blockSize else { throw ArchiveError.corruptedArchive }
                let usable = max(0, min(blockSize, Int(clamping: size) - consumed))
                if usable > 0 {
                    try dataBlock.withUnsafeBytes { raw in
                        try onData(record, raw.baseAddress!.assumingMemoryBound(to: UInt8.self), usable)
                    }
                }
                consumed += usable
                remainingBlocks -= 1
            }
            try onEnd(record)
        }
    }

    // MARK: - 底层工具

    private static func checkCancel(_ shouldCancel: (@Sendable () -> Bool)?) throws {
        if shouldCancel?() == true { throw ArchiveError.cancelled }
    }

    private static func writeAll(_ fd: Int32, _ bytes: [UInt8]) throws {
        try bytes.withUnsafeBytes { raw in try writeAll(fd, raw.bindMemory(to: UInt8.self)) }
    }

    private static func writeAll(_ fd: Int32, _ bytes: UnsafeBufferPointer<UInt8>) throws {
        var offset = 0
        while offset < bytes.count {
            let written = Darwin.write(fd, bytes.baseAddress! + offset, bytes.count - offset)
            if written < 0 {
                if errno == EINTR { continue }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EPIPE)
            }
            if written == 0 { throw ArchiveError.corruptedArchive }
            offset += written
        }
    }

    private static func readExact(_ fd: Int32, into buffer: inout [UInt8]) throws -> Int {
        var offset = 0
        let capacity = buffer.count
        while offset < capacity {
            let count = buffer.withUnsafeMutableBytes { raw in
                Darwin.read(fd, raw.baseAddress! + offset, capacity - offset)
            }
            if count < 0 {
                if errno == EINTR { continue }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            if count == 0 { break }
            offset += count
        }
        return offset
    }

    private static func readPayload(
        _ fd: Int32,
        byteCount: Int,
        shouldCancel: (@Sendable () -> Bool)?
    ) throws -> [UInt8] {
        var payload = [UInt8](repeating: 0, count: byteCount)
        var offset = 0
        while offset < byteCount {
            try checkCancel(shouldCancel)
            let count = payload.withUnsafeMutableBytes { raw in
                Darwin.read(fd, raw.baseAddress! + offset, byteCount - offset)
            }
            if count < 0 {
                if errno == EINTR { continue }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            if count == 0 { throw ArchiveError.corruptedArchive }
            offset += count
        }
        let padding = (blockSize - (byteCount % blockSize)) % blockSize
        if padding > 0 {
            var sink = [UInt8](repeating: 0, count: padding)
            _ = try readExact(fd, into: &sink)
        }
        return payload
    }

    private struct Header {
        let name: String
        let mode: UInt64
        let size: UInt64
        let mtime: Int64
        let typeFlag: UInt8
        let linkName: String
    }

    private static func parseHeader(_ block: [UInt8]) -> Header? {
        var expected: UInt64 = 0
        for index in 0..<blockSize {
            let byte = (index >= 148 && index < 156) ? 0x20 : block[index]
            expected += UInt64(byte)
        }
        guard let checksum = parseOctal(block[148..<156]), checksum == expected else { return nil }
        let name = cString(block[0..<100])
        let prefix = cString(block[345..<500])
        let fullName = prefix.isEmpty ? name : "\(prefix)/\(name)"
        guard !fullName.isEmpty else { return nil }
        return Header(
            name: fullName,
            mode: parseOctal(block[100..<108]) ?? 0,
            size: parseOctal(block[124..<136]) ?? 0,
            mtime: Int64(parseOctal(block[136..<148]) ?? 0),
            typeFlag: block[156],
            linkName: cString(block[157..<257])
        )
    }

    private static func cString(_ slice: ArraySlice<UInt8>) -> String {
        let bytes = Array(slice.prefix(while: { $0 != 0 }))
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func parseOctal(_ slice: ArraySlice<UInt8>) -> UInt64? {
        var trimmed = slice.drop(while: { $0 == 0x20 || $0 == 0 })
        while let last = trimmed.last, last == 0x20 || last == 0 { trimmed = trimmed.dropLast() }
        guard !trimmed.isEmpty else { return 0 }
        var value: UInt64 = 0
        for byte in trimmed {
            guard byte >= 0x30, byte <= 0x37 else { return nil }
            value = value * 8 + UInt64(byte - 0x30)
        }
        return value
    }

    private static func parsePAX(_ payload: [UInt8]) -> [String: String] {
        var result: [String: String] = [:]
        var offset = 0
        while offset < payload.count {
            var spaceIndex = offset
            while spaceIndex < payload.count, payload[spaceIndex] != 0x20 { spaceIndex += 1 }
            guard spaceIndex < payload.count,
                  let length = Int(String(decoding: payload[offset..<spaceIndex], as: UTF8.self)),
                  length > 0, offset + length <= payload.count else { break }
            let record = String(decoding: payload[spaceIndex + 1 ..< offset + length], as: UTF8.self)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\n"))
            if let equals = record.firstIndex(of: "=") {
                result[String(record[..<equals])] = String(record[record.index(after: equals)...])
            }
            offset += length
        }
        return result
    }

    private static func paxRecord(key: String, value: String) -> String {
        let body = " \(key)=\(value)\n"
        var length = body.utf8.count + 1
        while length.description.utf8.count + body.utf8.count != length {
            length = length.description.utf8.count + body.utf8.count
        }
        return "\(length)\(body)"
    }

    private static func writeString(_ value: String, into header: inout [UInt8], at offset: Int, length: Int) {
        let bytes = Array(value.utf8.prefix(length))
        for index in 0..<bytes.count { header[offset + index] = bytes[index] }
    }

    private static func writeOctal(_ value: UInt64, into header: inout [UInt8], at offset: Int, length: Int) {
        var digits = String(value, radix: 8)
        let capacity = length - 1
        if digits.count > capacity { digits = String(digits.suffix(capacity)) }
        let padded = String(repeating: "0", count: capacity - digits.count) + digits
        let bytes = Array(padded.utf8)
        for index in 0..<capacity { header[offset + index] = bytes[index] }
        header[offset + capacity] = 0
    }

    private static func splitName(_ name: String) -> (String, String) {
        let bytes = Array(name.utf8)
        if bytes.count <= 100 { return ("", name) }
        let components = name.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        var bestPrefix = ""
        var bestName = name
        for index in 1..<components.count {
            let prefix = components[0..<index].joined(separator: "/")
            let suffix = components[index...].joined(separator: "/")
            if prefix.utf8.count <= 155, suffix.utf8.count <= 100 {
                bestPrefix = prefix
                bestName = suffix
                break
            }
        }
        return (bestPrefix, bestName)
    }

    private static func writePAX(
        _ records: String,
        name: String,
        to outputFD: Int32,
        shouldCancel: (@Sendable () -> Bool)?
    ) throws {
        let payload = Array(records.utf8)
        guard payload.count <= 4096 else { throw ArchiveError.corruptedArchive }
        var header = [UInt8](repeating: 0, count: blockSize)
        writeString(String(name.prefix(99)), into: &header, at: 0, length: 100)
        writeOctal(0o644, into: &header, at: 100, length: 8)
        writeOctal(0, into: &header, at: 108, length: 8)
        writeOctal(0, into: &header, at: 116, length: 8)
        writeOctal(UInt64(payload.count), into: &header, at: 124, length: 12)
        writeOctal(0, into: &header, at: 136, length: 12)
        for index in 148..<156 { header[index] = 0x20 }
        header[156] = 0x78
        writeString("ustar", into: &header, at: 257, length: 6)
        header[263] = 0x30
        header[264] = 0x30
        let checksum = header.reduce(UInt64(0)) { $0 + UInt64($1) }
        writeOctal(checksum, into: &header, at: 148, length: 7)
        try writeAll(outputFD, header)
        try checkCancel(shouldCancel)
        try writeAll(outputFD, payload)
        let padding = (blockSize - (payload.count % blockSize)) % blockSize
        if padding > 0 { try writeAll(outputFD, [UInt8](repeating: 0, count: padding)) }
    }
}
