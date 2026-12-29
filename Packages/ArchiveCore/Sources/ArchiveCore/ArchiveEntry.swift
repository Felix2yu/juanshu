import Foundation

public enum ArchiveFormat: String, Codable, Sendable, CaseIterable, Identifiable {
    // 可创建格式（界面 Picker 仅暴露前三项）
    case zip
    case tar
    case sevenZip
    case rar
    // 只读格式：7zz 可列出并解压，但本应用不提供创建界面
    case gzip
    case bzip2
    case xz
    case zstd
    case lz4
    case brotli
    case lzfse
    case lzma
    case cab
    case ar
    case rpm
    case lzh
    case iso
    case dmg
    case xar
    case wim
    case chm
    case cpio
    case arj
    case z
    case msi

    public var id: String { rawValue }

    /// 本应用界面是否提供创建该格式。只读格式即使 7zz 能写也不暴露。
    public var isCreatable: Bool {
        switch self {
        case .zip, .tar, .sevenZip, .gzip, .bzip2, .xz, .zstd, .lz4, .brotli, .lzfse: true
        default: false
        }
    }

    /// 单流压缩格式：只能处理一个文件，不支持密码与目录。
    public var isSingleStream: Bool {
        switch self {
        case .gzip, .bzip2, .xz, .zstd, .lz4, .brotli, .lzfse: true
        default: false
        }
    }

    /// 单流压缩格式对应的过滤器类型；非单流格式返回 nil。
    public var streamFilter: StreamFilterKind? {
        switch self {
        case .gzip: .gzip
        case .bzip2: .bzip2
        case .xz: .xz
        case .zstd: .zstd
        case .lz4: .lz4
        case .brotli: .brotli
        case .lzfse: .lzfse
        default: nil
        }
    }

    public var displayName: String {
        switch self {
        case .zip: "ZIP"
        case .tar: "TAR"
        case .sevenZip: "7z"
        case .rar: "RAR"
        case .gzip: "Gzip"
        case .bzip2: "Bzip2"
        case .xz: "XZ"
        case .zstd: "Zstandard"
        case .lz4: "LZ4"
        case .brotli: "Brotli"
        case .lzfse: "LZFSE"
        case .lzma: "LZMA"
        case .cab: "CAB"
        case .ar: "AR / DEB"
        case .rpm: "RPM"
        case .lzh: "LZH"
        case .iso: "ISO"
        case .dmg: "DMG"
        case .xar: "XAR / PKG"
        case .wim: "WIM"
        case .chm: "CHM"
        case .cpio: "CPIO"
        case .arj: "ARJ"
        case .z: "Z"
        case .msi: "MSI"
        }
    }

    public var fileExtension: String {
        switch self {
        case .zip: "zip"
        case .tar: "tar"
        case .sevenZip: "7z"
        case .rar: "rar"
        case .gzip: "gz"
        case .bzip2: "bz2"
        case .xz: "xz"
        case .zstd: "zst"
        case .lz4: "lz4"
        case .brotli: "br"
        case .lzfse: "lzfse"
        case .lzma: "lzma"
        case .cab: "cab"
        case .ar: "a"
        case .rpm: "rpm"
        case .lzh: "lzh"
        case .iso: "iso"
        case .dmg: "dmg"
        case .xar: "xar"
        case .wim: "wim"
        case .chm: "chm"
        case .cpio: "cpio"
        case .arj: "arj"
        case .z: "Z"
        case .msi: "msi"
        }
    }

    /// 该格式可被识别的全部文件扩展名（小写比较）。
    public var pathExtensions: [String] {
        switch self {
        case .zip: ["zip", "zipx"]
        // 复合 tar 后缀统一归在 tar 名下，与 detect 的优先判定保持一致。
        case .tar: [
            "tar", "ova", "tar.gz", "tgz", "tar.bz2", "tbz2", "tar.xz", "txz",
            "tar.zst", "tzst", "tar.lz4", "tlz4", "tar.br", "tbr", "tar.lzfse", "tlzfse"
        ]
        case .sevenZip: ["7z"]
        case .rar: ["rar", "r00"]
        case .gzip: ["gz", "gzip"]
        case .bzip2: ["bz2", "bzip2"]
        case .xz: ["xz"]
        case .zstd: ["zst", "zstd"]
        case .lz4: ["lz4"]
        case .brotli: ["br", "brotli"]
        case .lzfse: ["lzfse"]
        case .lzma: ["lzma", "lzma86"]
        case .cab: ["cab"]
        case .ar: ["a", "deb", "udeb", "lib"]
        case .rpm: ["rpm"]
        case .lzh: ["lzh", "lha"]
        case .iso: ["iso"]
        case .dmg: ["dmg"]
        case .xar: ["xar", "pkg", "xip"]
        case .wim: ["wim", "swm", "esd"]
        case .chm: ["chm", "chi", "chq", "chw"]
        case .cpio: ["cpio"]
        case .arj: ["arj"]
        case .z: ["z"]
        case .msi: ["msi", "msp", "msm"]
        }
    }

    /// 复合 tar 后缀：外层是压缩流，内层是 tar（如 .tar.gz、.tgz）。
    /// 7zz 处理这类文件时只解外层，应用需要再展开一层，浏览与解压才能一次到位。
    public static let compoundTarSuffixes = StreamFilterKind.allCases.flatMap {
        [$0.tarSuffix, ".\($0.shortTarSuffix)"]
    }

    /// 是否为复合 tar 归档（扩展名判定，与 `detect` 保持一致）。
    public static func isCompoundTar(at url: URL) -> Bool {
        isCompoundTarName(url.path.lowercased())
    }

    /// 复合 tar 的外层压缩过滤器；纯 tar 返回 nil。
    public static func compoundTarFilter(at url: URL) -> StreamFilterKind? {
        guard isCompoundTar(at: url) else { return nil }
        return StreamFilterKind.detectCompoundTarFilter(in: url.lastPathComponent)
    }

    private static func isCompoundTarName(_ lowerName: String) -> Bool {
        compoundTarSuffixes.contains { lowerName.hasSuffix($0) }
    }

    /// 去掉 `.001` / `.z01` / `.r00` 等分卷尾缀，供共享压缩流魔数消歧。
    private static func stripVolumeSuffix(_ lowerName: String) -> String {
        if lowerName.count > 4, lowerName.suffix(3).allSatisfy(\.isNumber),
           lowerName.dropLast(3).hasSuffix(".") {
            return String(lowerName.dropLast(4))
        }
        if lowerName.count > 4, lowerName.suffix(2).allSatisfy(\.isNumber) {
            let stem = lowerName.dropLast(2)
            if stem.hasSuffix(".z") || stem.hasSuffix(".r") {
                return String(stem.dropLast(2))
            }
        }
        return lowerName
    }

    public static func detect(from url: URL) -> ArchiveFormat? {
        // 分卷归一到首卷/主卷后再识别格式，使 .7z.002 / .z01 / .r00 等任意卷都可用。
        let canonical = ArchiveVolumeSet.canonicalURL(for: url)
        // 魔数优先：无歧义容器签名直接定格式，修正错误扩展名与无扩展名归档。
        if let byMagic = detectFromContent(at: canonical) { return byMagic }
        // 共享压缩流头（.gz 与 .tar.gz 等）需扩展名消歧；签名在更远偏移时也回退扩展名。
        return detectFromExtension(at: canonical)
    }

    /// 由扩展名（不带点）判断格式，供分卷与容器识别复用。
    public static func detectFromExtensionHint(_ ext: String) -> ArchiveFormat? {
        let lower = ext.lowercased()
        return allCases.first { $0.pathExtensions.contains(lower) }
    }

    private static func detectFromExtension(at url: URL) -> ArchiveFormat? {
        let path = url.path.lowercased()
        // 复合 tar 优先：本质是 tar 归档，按 tar 展示，解压链路相同。
        if isCompoundTarName(path) {
            return .tar
        }
        for format in allCases {
            if format.pathExtensions.contains(where: { path.hasSuffix(".\($0.lowercased())") }) {
                return format
            }
        }
        // 分卷首片：.7z.001 / .zip.001 / .tar.001 等，去掉 .001 后再判一次。
        if let stem = path.split(separator: "/").last, stem.hasSuffix(".001") {
            let base = String(stem.dropLast(4))
            if let inner = allCases.first(where: { format in
                format.pathExtensions.contains { base.hasSuffix(".\($0.lowercased())") }
            }) {
                return inner
            }
        }
        return nil
    }

    /// 读取文件头（以及 ISO/DMG 的固定偏移）识别格式，只读取少量字节，不解压内容。
    /// 对 gzip/bzip2/xz/zstd 这类共享魔数的压缩流，结合文件名区分复合 tar 与单流格式。
    public static func detectFromContent(at url: URL) -> ArchiveFormat? {
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values?.isRegularFile == true, let size = values?.fileSize, size > 0 else { return nil }
        let handle: FileHandle
        do { handle = try FileHandle(forReadingFrom: url) } catch { return nil }
        defer { try? handle.close() }
        // 所有头部签名与 tar 的 ustar 偏移（257）都落在前 512 字节内。
        let data = (try? handle.read(upToCount: 512)) ?? Data()

        func has(_ signature: [UInt8], at offset: Int = 0) -> Bool {
            guard data.count >= offset + signature.count else { return false }
            return data[offset..<(offset + signature.count)].elementsEqual(signature)
        }

        if has([0x50, 0x4B, 0x03, 0x04]) || has([0x50, 0x4B, 0x05, 0x06]) || has([0x50, 0x4B, 0x07, 0x08]) {
            return .zip
        }
        if has([0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C]) { return .sevenZip }
        if has([0x52, 0x61, 0x72, 0x21, 0x1A, 0x07]) { return .rar }
        if has([0x1F, 0x9D]) || has([0x1F, 0xA0]) { return .z }
        if has(Array("!<arch>\n".utf8)) { return .ar }
        if has([0xED, 0xAB, 0xEE, 0xDB]) { return .rpm }
        if has(Array("MSCF".utf8)) { return .cab }
        if has(Array("ITSF".utf8)) { return .chm }
        if has(Array("MSWIM".utf8)) { return .wim }
        if has(Array("xar!".utf8)) { return .xar }
        if has(Array("070701".utf8)) || has(Array("070702".utf8)) || has(Array("070707".utf8)) { return .cpio }
        if has(Array("ustar".utf8), at: 257) { return .tar }

        // 这四种魔数可能是单流压缩，也可能是复合 tar 的外层；由文件名（去分卷尾缀后）消歧。
        let name = stripVolumeSuffix(url.lastPathComponent.lowercased())
        if has([0x1F, 0x8B]) {
            return isCompoundTarName(name) ? .tar : .gzip
        }
        if has(Array("BZh".utf8)), data.count > 3 {
            let digit = data[data.index(data.startIndex, offsetBy: 3)]
            if digit >= 0x31, digit <= 0x39 {
                return isCompoundTarName(name) ? .tar : .bzip2
            }
        }
        if has([0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00]) {
            return isCompoundTarName(name) ? .tar : .xz
        }
        if has([0x28, 0xB5, 0x2F, 0xFD]) {
            return isCompoundTarName(name) ? .tar : .zstd
        }
        // LZ4 frame 魔数；复合 tar 外层同样是 LZ4 帧。
        if has([0x04, 0x22, 0x4D, 0x18]) {
            return isCompoundTarName(name) ? .tar : .lz4
        }
        // LZFSE 帧头（bvxn / bvx2 / bvx- / bvx$）。
        if has(Array("bvx".utf8)), let marker = data.dropFirst(3).first,
           [0x6E, 0x32, 0x2D, 0x24].contains(marker) {
            return isCompoundTarName(name) ? .tar : .lzfse
        }

        if size > 32_773, (try? handle.seek(toOffset: 32_769)) != nil,
           let signature = try? handle.read(upToCount: 5),
           signature.elementsEqual(Array("CD001".utf8)) {
            return .iso
        }
        if size >= 512, (try? handle.seek(toOffset: UInt64(size - 512))) != nil,
           let tail = try? handle.read(upToCount: 512), tail.count >= 512,
           Array(tail[tail.startIndex..<tail.index(tail.startIndex, offsetBy: 4)]).elementsEqual(Array("koly".utf8)) {
            return .dmg
        }
        return nil
    }
}

public struct ArchiveEntry: Identifiable, Hashable, Sendable {
    /// 展示给用户的路径（已按文件名编码还原并规范化分隔符与 `./` 前缀）。
    public let path: String
    /// 7zz 识别的原始路径；当编码还原或路径规范化导致与 `path` 不同时保存，传给引擎时必须使用它。
    public let rawPath: String?
    public let isDirectory: Bool
    public let size: UInt64
    public let compressedSize: UInt64?
    public let modifiedDate: Date?
    public let isEncrypted: Bool
    public let method: String?
    public let attributes: String?
    /// 7zz 列表中的 CRC32 值（十六进制），用于条目级哈希清单与快速差异判断。
    public let crc32: String?

    public init(
        path: String,
        isDirectory: Bool,
        size: UInt64,
        compressedSize: UInt64? = nil,
        modifiedDate: Date? = nil,
        isEncrypted: Bool = false,
        method: String? = nil,
        attributes: String? = nil,
        rawPath: String? = nil,
        crc32: String? = nil
    ) {
        self.path = path
        self.rawPath = rawPath
        self.isDirectory = isDirectory
        self.size = size
        self.compressedSize = compressedSize
        self.modifiedDate = modifiedDate
        self.isEncrypted = isEncrypted
        self.method = method
        self.attributes = attributes
        self.crc32 = crc32
    }

    /// 传给 7zz 的条目路径。
    public var enginePath: String { rawPath ?? path }

    public var id: String { path }

    public var name: String {
        ArchiveEntry.name(for: path)
    }

    public var pathExtension: String {
        (name as NSString).pathExtension.lowercased()
    }

    public var parentPath: String? {
        guard let index = path.lastIndex(of: "/"), index > path.startIndex else { return nil }
        return String(path[..<index])
    }

    public var pathComponents: [String] {
        path.split(separator: "/").map(String.init)
    }

    public var isSymbolicLink: Bool {
        guard let attributes else { return false }
        let trimmed = attributes.trimmingCharacters(in: .whitespaces)
        let permissions = trimmed.hasPrefix("A ") ? String(trimmed.dropFirst(2)) : trimmed
        return permissions.first == "l"
    }

    public var isMetadata: Bool {
        ArchiveFilterRuleSet.isPrivacyMetadata(path)
    }

    public static func name(for path: String) -> String {
        let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
        return trimmed.split(separator: "/").last.map(String.init) ?? trimmed
    }
}

public struct ArchiveSnapshot: Sendable {
    public let url: URL
    public let format: ArchiveFormat
    public let entries: [ArchiveEntry]
    /// 当前列表采用的编码；`.auto` 表示由引擎自动检测后已还原。
    public let filenameEncoding: ArchiveFilenameEncoding

    public init(
        url: URL,
        format: ArchiveFormat,
        entries: [ArchiveEntry],
        filenameEncoding: ArchiveFilenameEncoding = .auto
    ) {
        self.url = url
        self.format = format
        self.entries = entries
        self.filenameEncoding = filenameEncoding
    }

    public var visibleEntries: [ArchiveEntry] {
        entries.filter { !$0.isMetadata }
    }

    public var fileCount: Int {
        visibleEntries.filter { !$0.isDirectory }.count
    }

    public var directoryCount: Int {
        visibleEntries.filter(\.isDirectory).count
    }

    public var uncompressedSize: UInt64 {
        visibleEntries.reduce(0) { $0 + $1.size }
    }

    public var compressedSize: UInt64? {
        let sizes = visibleEntries.compactMap(\.compressedSize)
        return sizes.isEmpty ? nil : sizes.reduce(0, +)
    }

    public var isEncrypted: Bool {
        visibleEntries.contains { $0.isEncrypted }
    }
}

public enum ArchiveError: LocalizedError, Sendable, Equatable {
    case unsupportedFormat
    case emptyArchive
    case invalidListing
    case unsafePath(String)
    case duplicatePath(String)
    case caseInsensitiveCollision(String)
    case unsupportedEntryType(String)
    case unsafeSymbolicLink(String)
    case entryLimitExceeded
    case sizeLimitExceeded
    case compressionRatioExceeded
    case insufficientDiskSpace
    case passwordRequired
    case incorrectPassword
    case corruptedArchive
    case processFailed(Int32, String)
    case cancelled
    case fileNotFound
    case collision(String)
    case sanitizationFailed(String)
    case allFilesFiltered
    case archiveTestFailed
    case unsupportedOperation(String)
    case singleStreamRequiresSingleFile(String)
    /// 部分条目损坏，但可用文件已保留在目标位置；关联失败条目路径。
    case partiallyCorrupted(failedPaths: [String])
    /// 分卷归档缺少指定的卷文件。
    case missingVolumes([String])

    public var errorDescription: String? {
        switch self {
        case .unsupportedFormat:
            "不支持的归档格式"
        case .emptyArchive:
            "归档中没有可处理的文件"
        case .invalidListing:
            "无法解析归档目录"
        case .unsafePath(let path):
            "归档包含不安全路径：\(path)"
        case .duplicatePath(let path):
            "归档包含重复路径：\(path)"
        case .caseInsensitiveCollision(let path):
            "归档包含大小写冲突路径：\(path)"
        case .unsupportedEntryType(let path):
            "归档包含不支持的特殊文件：\(path)"
        case .unsafeSymbolicLink(let path):
            "归档包含不安全的链接：\(path)"
        case .entryLimitExceeded:
            "归档条目数量超过安全限制"
        case .sizeLimitExceeded:
            "归档解压后的大小超过安全限制"
        case .compressionRatioExceeded:
            "归档压缩比异常，已停止处理"
        case .insufficientDiskSpace:
            "目标磁盘空间不足"
        case .passwordRequired:
            "此归档需要密码"
        case .incorrectPassword:
            "密码错误"
        case .corruptedArchive:
            "归档已损坏或无法读取"
        case .processFailed(let code, let message):
            "归档引擎执行失败（\(code)）\(message)"
        case .cancelled:
            "操作已取消"
        case .fileNotFound:
            "文件不存在"
        case .collision(let name):
            "目标位置已存在：\(name)"
        case .sanitizationFailed(let message):
            "无法清理解压文件的安全属性：\(message)"
        case .allFilesFiltered:
            "所有文件都被过滤规则排除，没有可创建的内容"
        case .archiveTestFailed:
            "归档完整性测试失败"
        case .unsupportedOperation(let message):
            message
        case .singleStreamRequiresSingleFile(let name):
            "\(name) 是单流压缩格式，只能压缩一个文件。如需打包多个文件或文件夹，请改用 ZIP、TAR 或 7z。"
        case .partiallyCorrupted(let failedPaths):
            "归档部分损坏，已保留可用文件（\(failedPaths.count) 个条目未能解压）"
        case .missingVolumes(let names):
            "分卷归档缺少卷文件：\(names.joined(separator: "、"))"
        }
    }
}
