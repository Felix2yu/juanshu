@preconcurrency import AppIntents
import Foundation
import ArchiveCore
import ArchiveEngine

struct CreateArchiveIntent: AppIntent {
    static let title: LocalizedStringResource = "创建归档"
    static let description = IntentDescription("使用卷舒创建 ZIP、TAR 或 7z 归档，默认过滤隐私元数据并在创建后测试完整性。")

    @Parameter(title: "输入路径", description: "要压缩的文件或文件夹路径，可提供多个。")
    var inputs: [String]

    @Parameter(title: "输出路径", description: "归档输出路径；留空时根据第一个输入自动命名。")
    var output: String?

    @Parameter(title: "格式", description: "zip、tar 或 7z。", default: "zip")
    var format: String

    @Parameter(title: "压缩级别", description: "0 到 9；留空时使用预设或 6。")
    var level: Int?

    @Parameter(title: "压缩预设")
    var preset: String?

    @Parameter(title: "排除规则", description: "可重复；普通值按路径子串匹配，.tmp 按扩展名，也支持 path:、name:、ext:、size>:、size<:、before:、after:。", default: [])
    var exclusions: [String]

    @Parameter(title: "密码")
    var password: String?

    @Parameter(title: "固实压缩", description: "仅 7z 有效；留空使用预设。")
    var solid: Bool?

    @Parameter(title: "分卷大小", description: "例如 4G 或 512M；TAR 不支持分卷。")
    var split: String?

    @Parameter(title: "隐私过滤", description: "过滤 .DS_Store、__MACOSX、._* 等元数据。", default: true)
    var privacyFiltering: Bool

    static var parameterSummary: Summary { Summary("创建 \(\.$format) 归档：\(\.$inputs)") }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let format = try JuanshuAutomationSupport.format(named: format)
        let inputs = try JuanshuAutomationSupport.inputURLs(inputs)
        let outputURL = try output.flatMap { try JuanshuAutomationSupport.fileURL($0, label: "输出路径") }
            ?? JuanshuAutomationSupport.defaultOutputURL(inputs: inputs, format: format)
        let options = try JuanshuAutomationSupport.creationOptions(
            format: format,
            level: level,
            presetID: preset,
            exclusions: exclusions,
            password: try JuanshuAutomationSupport.password(password),
            solid: solid,
            split: split,
            privacyFiltering: privacyFiltering
        )
        let result = try await JuanshuAutomationSupport.create(format: format, inputs: inputs, output: outputURL, options: options)
        let summary = JuanshuAutomationSupport.creationSummary(result)
        return .result(dialog: IntentDialog(stringLiteral: summary))
    }
}

struct ExtractArchiveIntent: AppIntent {
    static let title: LocalizedStringResource = "解压归档"
    static let description = IntentDescription("通过卷舒安全解压归档，校验路径、清理元数据并自动避免覆盖已有文件。")

    @Parameter(title: "归档路径")
    var archive: String

    @Parameter(title: "输出目录", description: "留空时解压到归档所在目录。")
    var output: String?

    @Parameter(title: "密码")
    var password: String?

    @Parameter(title: "扁平化目录", default: false)
    var flatten: Bool

    @Parameter(title: "跳过空目录", default: false)
    var skipEmpty: Bool

    @Parameter(title: "Windows 安全文件名", default: true)
    var windowsSafe: Bool

    static var parameterSummary: Summary { Summary("解压 \(\.$archive)") }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let archiveURL = try JuanshuAutomationSupport.existingFileURL(archive, label: "归档")
        let destination = try output.flatMap { try JuanshuAutomationSupport.fileURL($0, label: "输出目录") }
        let options = ArchiveExtractionOptions(
            skipEmptyDirectories: skipEmpty,
            flattenDirectories: flatten,
            windowsSafeNames: windowsSafe
        )
        let result = try await JuanshuAutomationSupport.extract(
            archiveURL: archiveURL,
            password: try JuanshuAutomationSupport.password(password),
            destinationDirectory: destination,
            options: options
        )
        let summary = "已解压：\(result.finalURL.path)\n\(result.plan.summary)"
        return .result(dialog: IntentDialog(stringLiteral: summary))
    }
}

struct TestArchiveIntent: AppIntent {
    static let title: LocalizedStringResource = "测试归档"
    static let description = IntentDescription("测试归档完整性；加密归档需要提供密码。")

    @Parameter(title: "归档路径")
    var archive: String

    @Parameter(title: "密码")
    var password: String?

    static var parameterSummary: Summary { Summary("测试 \(\.$archive)") }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let url = try JuanshuAutomationSupport.existingFileURL(archive, label: "归档")
        try await JuanshuAutomationSupport.test(at: url, password: try JuanshuAutomationSupport.password(password))
        return .result(dialog: IntentDialog(stringLiteral: "完整性测试通过：\(url.path)"))
    }
}

struct HashArchiveIntent: AppIntent {
    static let title: LocalizedStringResource = "计算归档哈希"
    static let description = IntentDescription("计算文件或归档的哈希；除 SHA-256 与 CRC32 外还支持 CRC64、MD5、SHA-1、SHA-384、SHA-512、SHA3-256、XXH64、BLAKE2sp。")

    @Parameter(title: "文件路径")
    var archive: String

    @Parameter(title: "SHA-256", default: true)
    var sha256: Bool

    @Parameter(title: "CRC32", default: false)
    var crc32: Bool

    @Parameter(title: "算法", description: "可指定 SHA-256、CRC64、SHA3-256 等；留空时使用上面的开关。", default: [])
    var algorithms: [String]

    static var parameterSummary: Summary { Summary("计算 \(\.$archive) 的哈希") }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let url = try JuanshuAutomationSupport.existingFileURL(archive, label: "文件")
        let selected: [ArchiveHashAlgorithm]
        if algorithms.isEmpty {
            var values: [ArchiveHashAlgorithm] = []
            if sha256 { values.append(.sha256) }
            if crc32 { values.append(.crc32) }
            selected = values
        } else {
            selected = algorithms.compactMap { ArchiveHashAlgorithm.parse($0) }
        }
        let result = try await JuanshuAutomationSupport.checksum(at: url, algorithms: selected)
        let summary = JuanshuAutomationSupport.checksumSummary(archive: url, result: result, algorithms: selected)
        return .result(dialog: IntentDialog(stringLiteral: summary))
    }
}

struct DeleteArchiveEntriesIntent: AppIntent {
    static let title: LocalizedStringResource = "删除归档内条目"
    static let description = IntentDescription("从 ZIP、TAR 或 7z 归档中删除条目；操作在临时副本上进行。")

    @Parameter(title: "归档路径")
    var archive: String

    @Parameter(title: "条目路径", description: "可提供多个，来自归档列表。")
    var paths: [String]

    @Parameter(title: "密码")
    var password: String?

    static var parameterSummary: Summary { Summary("从 \(\.$archive) 删除 \(\.$paths)") }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let url = try JuanshuAutomationSupport.existingFileURL(archive, label: "归档")
        let result = try await JuanshuAutomationSupport.mutate(
            .delete(paths: paths),
            archive: url,
            password: try JuanshuAutomationSupport.password(password)
        )
        return .result(dialog: IntentDialog(stringLiteral: JuanshuAutomationSupport.mutationSummary(result)))
    }
}

struct RenameArchiveEntryIntent: AppIntent {
    static let title: LocalizedStringResource = "重命名归档内条目"
    static let description = IntentDescription("重命名 ZIP、TAR 或 7z 归档内的单个条目。")

    @Parameter(title: "归档路径")
    var archive: String

    @Parameter(title: "原路径")
    var path: String

    @Parameter(title: "新路径")
    var destination: String

    @Parameter(title: "密码")
    var password: String?

    static var parameterSummary: Summary { Summary("将 \(\.$path) 重命名为 \(\.$destination)") }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let url = try JuanshuAutomationSupport.existingFileURL(archive, label: "归档")
        let result = try await JuanshuAutomationSupport.mutate(
            .rename(path: path, to: destination),
            archive: url,
            password: try JuanshuAutomationSupport.password(password)
        )
        return .result(dialog: IntentDialog(stringLiteral: JuanshuAutomationSupport.mutationSummary(result)))
    }
}

struct AddArchiveEntriesIntent: AppIntent {
    static let title: LocalizedStringResource = "添加归档内条目"
    static let description = IntentDescription("向 ZIP、TAR 或 7z 归档添加或更新文件，可按指定路径放入。")

    @Parameter(title: "归档路径")
    var archive: String

    @Parameter(title: "输入路径", description: "文件或文件夹，可提供多个。")
    var inputs: [String]

    @Parameter(title: "归档内路径", description: "可选；与输入路径一一对应；省略时使用原文件名。", default: [])
    var paths: [String]

    @Parameter(title: "密码")
    var password: String?

    static var parameterSummary: Summary { Summary("向 \(\.$archive) 添加 \(\.$inputs)") }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let url = try JuanshuAutomationSupport.existingFileURL(archive, label: "归档")
        let files = try JuanshuAutomationSupport.inputURLs(inputs)
        let result = try await JuanshuAutomationSupport.mutate(
            .add(files: files, paths: paths),
            archive: url,
            password: try JuanshuAutomationSupport.password(password)
        )
        return .result(dialog: IntentDialog(stringLiteral: JuanshuAutomationSupport.mutationSummary(result)))
    }
}

struct OpenArchiveIntent: AppIntent {
    static let title: LocalizedStringResource = "在卷舒中打开"
    static let description = IntentDescription("通过 juanshu://open URL 调起卷舒主应用并打开归档。")

    @Parameter(title: "归档路径")
    var archive: String

    static var parameterSummary: Summary { Summary("在卷舒中打开 \(\.$archive)") }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let archiveURL = try JuanshuAutomationSupport.existingFileURL(archive, label: "归档")
        let url = try JuanshuAutomationSupport.makeOpenURL(fileURL: archiveURL)
        try await OpenURLIntent(url).perform()
        return .result(dialog: IntentDialog(stringLiteral: "已请求卷舒打开：\(archiveURL.path)"))
    }
}
