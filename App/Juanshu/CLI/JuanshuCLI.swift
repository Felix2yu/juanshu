import Foundation
import ArchiveCore
import ArchiveEngine

/// No ArgumentParser dependency: call `await JuanshuCLI.main()` from a CLI target.
public enum JuanshuCLI {
    private enum Command: String, CaseIterable {
        case list, create, extract, test, hash, open, delete, rename, add
        case grep, convert, diff
        case entryHash = "entry-hash"

        var usage: String {
            switch self {
            case .list:
                "list <归档> [--password <密码>] [--encoding <编码>]"
            case .create:
                "create <输入...> [--format zip|tar|7z] [--level 0...9] [--preset <ID>]\n"
                + "       [--exclude <规则>]... [--password <密码>] [--solid|--no-solid]\n"
                + "       [--split <大小>] [--output <路径>] [--no-privacy-filter]"
            case .extract:
                "extract <归档> [--output <目录>] [--password <密码>] [--include <条目路径>]...\n"
                + "       [--flatten] [--skip-empty] [--windows-safe|--no-windows-safe]\n"
                + "       [--keep-broken] [--encoding <编码>]"
            case .test:
                "test <归档> [--password <密码>]"
            case .hash:
                "hash <文件> [--sha256] [--crc32] [--all] [--algorithm <算法>...]"
            case .open:
                "open <归档>"
            case .delete:
                "delete <归档> <条目路径...> [--password <密码>]"
            case .rename:
                "rename <归档> <原路径> <新路径> [--password <密码>]"
            case .add:
                "add <归档> <文件...> [--as <归档路径>...] [--password <密码>]"
            case .grep:
                "grep <归档> <关键词> [--password <密码>] [--regex] [--case-sensitive]\n"
                + "       [--max-matches <数量>] [--include <扩展名>]..."
            case .convert:
                "convert <归档> --format <格式> [--output <路径>] [--password <密码>] [--level <0...9>]"
            case .entryHash:
                "entry-hash <归档> [--password <密码>] [--no-sha256]"
            case .diff:
                "diff <归档A> <归档B> [--password <密码>] [--left-password <密码>] [--right-password <密码>]"
            }
        }

        var detail: String {
            switch self {
            case .list: "列出归档条目、文件数和大小。"
            case .create: "创建归档；默认启用隐私过滤，创建后自动执行完整性测试。"
            case .extract: "安全解压；默认输出到归档旁边，Windows 安全文件名默认开启。"
            case .test: "执行归档完整性测试。"
            case .hash: "计算 SHA-256/CRC32，或用 --all 计算 7zz 支持的全部 10 种算法。"
            case .open: "通过 juanshu://open?url=<encoded> 调起卷舒主应用。"
            case .delete: "从 ZIP/TAR/7z 归档中删除条目，先在临时副本上操作再替换原包。"
            case .rename: "重命名归档内的单个条目；目标路径不能已存在。"
            case .add: "向归档添加或更新文件/文件夹，也可用 --as 指定归档内路径。"
            case .grep: "在归档内文本文件逐条搜索关键词或正则表达式。"
            case .convert: "将归档转换为另一种可创建格式（ZIP/TAR/7z/Gzip/Bzip2/XZ）。"
            case .entryHash: "输出归档内每个文件的 CRC32 与 SHA-256 清单。"
            case .diff: "比较两个归档的文件清单与内容差异。"
            }
        }
    }

    private struct ParsedArguments {
        var positionals: [String] = []
        var values: [String: [String]] = [:]
        var flags: Set<String> = []

        func flag(_ name: String) -> Bool { flags.contains(name) }

        func value(_ name: String) throws -> String? {
            guard let entries = values[name] else { return nil }
            guard entries.count == 1 else {
                throw UsageError("选项 --\(name) 只能提供一次")
            }
            return entries[0]
        }

        func values(_ name: String) -> [String] { values[name] ?? [] }
    }

    private struct UsageError: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    public static func main() async {
        let status = await run()
        exit(status)
    }

    /// Returns 0 on success, 2 on usage errors, 1 on operation errors, and 130 on cancellation.
    @discardableResult
    public static func run(arguments: [String]? = nil) async -> Int32 {
        let arguments = arguments ?? Array(CommandLine.arguments.dropFirst())
        do {
            if arguments.isEmpty || arguments == ["--help"] || arguments == ["-h"] || arguments == ["help"] {
                write(helpText, to: .standardOutput)
                return 0
            }
            if arguments == ["--version"] {
                write("卷舒 CLI 1.0", to: .standardOutput)
                return 0
            }
            if arguments[0] == "help" {
                guard arguments.count == 2, let command = Command(rawValue: arguments[1]) else {
                    throw UsageError("用法：juanshu help [list|create|extract|test|hash|open|delete|rename|add|grep|convert|entry-hash|diff]")
                }
                write(commandHelp(command), to: .standardOutput)
                return 0
            }
            guard let command = Command(rawValue: arguments[0]) else {
                throw UsageError("未知子命令“\(arguments[0])”")
            }
            let parsed = try parse(Array(arguments.dropFirst()), command: command)
            if parsed.flag("help") {
                write(commandHelp(command), to: .standardOutput)
                return 0
            }
            try await execute(command, parsed)
            return 0
        } catch is CancellationError {
            write("卷舒：操作已取消", to: .standardError)
            return 130
        } catch let error as UsageError {
            write("卷舒：\(error.message)\n使用 --help 查看帮助。", to: .standardError)
            return 2
        } catch {
            write("卷舒：\(error.localizedDescription)", to: .standardError)
            return 1
        }
    }

    private static var helpText: String {
        """
        卷舒 (Juanshu) — 归档命令行工具

        用法：juanshu <子命令> [参数]
        子命令：
          list       列出归档
          create     创建归档
          extract    安全解压
          test       完整性测试
          hash       10 种哈希（默认 SHA-256，--all 全部）
          open       调起卷舒主应用
          delete     删除归档内条目
          rename     重命名归档内条目
          add        添加/更新归档内条目
          grep       归档内全文检索
          convert    转换归档格式
          entry-hash 条目级 CRC32 / SHA-256 清单
          diff       比较两个归档的差异

        通用选项：
          -h, --help     显示帮助
          --version      显示版本
          help <子命令>  显示子命令帮助

        示例：
          juanshu list backup.7z
          juanshu create ~/Documents --format 7z --preset 7z-recommended --output ~/Archive.7z
          juanshu create a.txt b.txt --format zip --exclude '.tmp' --exclude 'path:private'
          juanshu extract backup.7z --output ~/Unpacked --windows-safe
          juanshu test backup.7z
          juanshu hash backup.zip --sha256 --crc32
          juanshu hash backup.zip --all
          juanshu open backup.zip
          juanshu delete backup.zip old.txt
          juanshu rename backup.zip old.txt new.txt
          juanshu add backup.zip ./new.txt --as docs/new.txt
          juanshu extract backup.zip --include docs/readme.md
          juanshu grep backup.zip "TODO" --regex
          juanshu convert backup.zip --format 7z
          juanshu entry-hash backup.zip
          juanshu diff old.zip new.zip

        7zz 查找顺序：应用 Bundle → JUANSHU_7ZZ 环境变量 → /usr/local/lib/juanshu/7zz → /usr/local/bin/7zz。
        """
    }

    private static func commandHelp(_ command: Command) -> String {
        var text = "用法：juanshu \(command.usage)\n\n\(command.detail)\n"
        switch command {
        case .create:
            text += """

             --format <格式>       zip（默认）、tar、7z；rar 不支持创建
             --level <0...9>       压缩级别；显式指定时覆盖预设
             --preset <ID>         例如 zip-recommended、7z-fast、7z-split
             --exclude <规则>       可重复；子串、.扩展名，或 path:/name:/ext:/size>:/size<:/before:/after:
             --password <密码>     加密归档
             --solid / --no-solid 7z 固实压缩；不指定时 7z 默认开启
             --split <大小>        分卷大小，例如 4G、512M、1073741824
             --output <路径>       输出路径；默认根据第一个输入自动命名
             --no-privacy-filter  关闭默认隐私元数据过滤
            """
        case .extract:
            text += """

             --output <目录>       默认归档所在目录
             --include <路径>       仅解压指定条目（可重复；路径来自 `juanshu list`）
             --flatten             扁平化目录
             --skip-empty          删除空目录
             --windows-safe        Windows 安全文件名（默认开启）
             --no-windows-safe     保留原文件名
             --keep-broken         抢救损坏归档，保留可用文件
             --encoding <编码>      auto（默认）、utf8、gb18030、big5、shift_jis、euc_kr、windows1252、windows1251
            """
        case .hash:
            text += "\n\n不指定时输出 SHA-256；--crc32 仅输出 CRC32；两者同时指定则都输出。"
            text += "\n--all 输出 CRC32、CRC64、SHA-256、SHA-1、BLAKE2sp、MD5、XXH64、SHA-384、SHA-512、SHA3-256。"
            text += "\n--algorithm <算法> 可重复，名称可用 SHA-256、sha256 或 BLAKE2sp 等写法。"
        case .open:
            text += "\n\n打开 juanshu://open?url=<encoded file URL>；需要主应用注册该 URL scheme。"
        case .delete:
            text += "\n\n条目路径必须来自 `juanshu list`；支持 `./` 与重复斜杠，拒绝 `..` 逃逸。操作在临时副本上进行，失败不会改动原归档。"
        case .rename:
            text += "\n\n原路径必须存在，新路径不能与已有条目（含大小写差异）冲突。"
        case .add:
            text += "\n\n--as <归档路径> 可重复，数量必须与输入文件一致；省略时使用文件名。文件夹会保留目录结构。"
        case .list:
            text += "\n\n加密归档使用 --password <密码>；文件名乱码时可用 --encoding 指定编码。"
        case .test:
            text += "\n\n加密归档使用 --password <密码>。"
        case .grep:
            text += """

             --regex               把关键词作为正则表达式
             --case-sensitive      区分大小写（默认忽略）
             --max-matches <数量>   最多返回匹配数（默认 500）
             --include <扩展名>     仅扫描指定扩展名（可重复；* 表示全部）
            """
        case .convert:
            text += """

             --format <格式>       zip、tar、7z、gzip、bzip2、xz（默认 zip）
             --output <路径>       输出路径；默认按源归档名与目标扩展名生成
             --level <0...9>       压缩级别
            """
        case .entryHash:
            text += "\n\n输出每个文件的 CRC32（列表中有则显示）与流式计算的 SHA-256；--no-sha256 可跳过 SHA-256。"
        case .diff:
            text += "\n\n--password 同时用于两侧；需要不同密码时用 --left-password / --right-password。"
        }
        return text
    }

    private static func parse(_ arguments: [String], command: Command) throws -> ParsedArguments {
        let allowedValues: Set<String>
        let allowedFlags: Set<String>
        switch command {
        case .list:
            allowedValues = ["password", "encoding"]
            allowedFlags = ["help"]
        case .test, .delete, .rename:
            allowedValues = ["password"]
            allowedFlags = ["help"]
        case .add:
            allowedValues = ["password", "as"]
            allowedFlags = ["help"]
        case .create:
            allowedValues = ["format", "level", "preset", "exclude", "password", "split", "output"]
            allowedFlags = ["help", "solid", "no-solid", "no-privacy-filter"]
        case .extract:
            allowedValues = ["output", "password", "include", "encoding"]
            allowedFlags = ["help", "flatten", "skip-empty", "windows-safe", "no-windows-safe", "keep-broken"]
        case .hash:
            allowedValues = ["algorithm"]
            allowedFlags = ["help", "sha256", "crc32", "all"]
        case .open:
            allowedValues = []
            allowedFlags = ["help"]
        case .grep:
            allowedValues = ["password", "max-matches", "include"]
            allowedFlags = ["help", "regex", "case-sensitive"]
        case .convert:
            allowedValues = ["format", "output", "password", "level"]
            allowedFlags = ["help"]
        case .entryHash:
            allowedValues = ["password"]
            allowedFlags = ["help", "no-sha256"]
        case .diff:
            allowedValues = ["password", "left-password", "right-password"]
            allowedFlags = ["help"]
        }

        var parsed = ParsedArguments()
        var index = 0
        var positionalOnly = false
        while index < arguments.count {
            let argument = arguments[index]
            if positionalOnly {
                parsed.positionals.append(argument)
                index += 1
                continue
            }
            if argument == "--" {
                positionalOnly = true
                index += 1
                continue
            }
            if argument == "-h" {
                parsed.flags.insert("help")
                index += 1
                continue
            }
            guard argument.hasPrefix("--"), argument.count > 2 else {
                parsed.positionals.append(argument)
                index += 1
                continue
            }
            let option = String(argument.dropFirst(2))
            let pieces = option.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let name = String(pieces[0])
            guard allowedValues.contains(name) || allowedFlags.contains(name) else {
                throw UsageError("子命令 \(command.rawValue) 不支持选项 --\(name)")
            }
            if allowedFlags.contains(name) {
                guard pieces.count == 1 else { throw UsageError("选项 --\(name) 不接受值") }
                parsed.flags.insert(name)
                index += 1
                continue
            }
            let value: String
            if pieces.count == 2 {
                value = String(pieces[1])
            } else {
                guard index + 1 < arguments.count else { throw UsageError("选项 --\(name) 缺少值") }
                value = arguments[index + 1]
                index += 1
            }
            guard !value.isEmpty else { throw UsageError("选项 --\(name) 的值不能为空") }
            parsed.values[name, default: []].append(value)
            index += 1
        }
        return parsed
    }

    private static func execute(_ command: Command, _ parsed: ParsedArguments) async throws {
        switch command {
        case .list: try await list(parsed)
        case .create: try await create(parsed)
        case .extract: try await extract(parsed)
        case .test: try await test(parsed)
        case .hash: try await hash(parsed)
        case .open: try open(parsed)
        case .delete: try await delete(parsed)
        case .rename: try await rename(parsed)
        case .add: try await add(parsed)
        case .grep: try await grep(parsed)
        case .convert: try await convert(parsed)
        case .entryHash: try await entryHash(parsed)
        case .diff: try await diff(parsed)
        }
    }

    private static func archiveAndPaths(_ parsed: ParsedArguments, command: Command, minimumPaths: Int) throws -> (URL, [String]) {
        guard parsed.positionals.count >= 1 + minimumPaths else {
            throw UsageError("\(command.rawValue) 至少需要提供 \(minimumPaths) 个条目路径")
        }
        let url = try JuanshuAutomationSupport.existingFileURL(parsed.positionals[0], label: "归档")
        return (url, Array(parsed.positionals.dropFirst()))
    }

    private static func delete(_ parsed: ParsedArguments) async throws {
        let (url, paths) = try archiveAndPaths(parsed, command: .delete, minimumPaths: 1)
        let result = try await JuanshuAutomationSupport.mutate(
            .delete(paths: paths),
            archive: url,
            password: try JuanshuAutomationSupport.password(parsed.value("password"))
        )
        write(JuanshuAutomationSupport.mutationSummary(result), to: .standardOutput)
    }

    private static func rename(_ parsed: ParsedArguments) async throws {
        guard parsed.positionals.count == 3 else {
            throw UsageError("rename 需要提供归档、原路径和新路径")
        }
        let url = try JuanshuAutomationSupport.existingFileURL(parsed.positionals[0], label: "归档")
        let result = try await JuanshuAutomationSupport.mutate(
            .rename(path: parsed.positionals[1], to: parsed.positionals[2]),
            archive: url,
            password: try JuanshuAutomationSupport.password(parsed.value("password"))
        )
        write(JuanshuAutomationSupport.mutationSummary(result), to: .standardOutput)
    }

    private static func add(_ parsed: ParsedArguments) async throws {
        guard parsed.positionals.count >= 2 else {
            throw UsageError("add 至少需要提供归档和一个输入文件")
        }
        let url = try JuanshuAutomationSupport.existingFileURL(parsed.positionals[0], label: "归档")
        let files = try JuanshuAutomationSupport.inputURLs(Array(parsed.positionals.dropFirst()))
        let paths = parsed.values("as")
        guard paths.isEmpty || paths.count == files.count else {
            throw UsageError("--as 的数量必须与输入文件一致")
        }
        let result = try await JuanshuAutomationSupport.mutate(
            .add(files: files, paths: paths),
            archive: url,
            password: try JuanshuAutomationSupport.password(parsed.value("password"))
        )
        write(JuanshuAutomationSupport.mutationSummary(result), to: .standardOutput)
    }

    private static func list(_ parsed: ParsedArguments) async throws {
        let url = try singleArchive(parsed)
        let entries = try await JuanshuAutomationSupport.list(
            at: url,
            password: try JuanshuAutomationSupport.password(parsed.value("password")),
            encoding: try JuanshuAutomationSupport.filenameEncoding(named: parsed.value("encoding"))
        )
        write(JuanshuAutomationSupport.listSummary(archive: url, entries: entries), to: .standardOutput)
    }

    private static func create(_ parsed: ParsedArguments) async throws {
        guard !parsed.positionals.isEmpty else { throw UsageError("create 至少需要一个输入路径") }
        let inputs = try JuanshuAutomationSupport.inputURLs(parsed.positionals)
        let format = try JuanshuAutomationSupport.format(named: parsed.value("format") ?? "zip")
        let level = try parsed.value("level").map { value -> Int in
            guard let level = Int(value), (0...9).contains(level) else {
                throw UsageError("--level 必须是 0 到 9 之间的整数")
            }
            return level
        }
        guard !(parsed.flag("solid") && parsed.flag("no-solid")) else {
            throw UsageError("--solid 与 --no-solid 不能同时使用")
        }
        let outputURL = try parsed.value("output").map { try JuanshuAutomationSupport.fileURL($0, label: "输出路径") }
            ?? JuanshuAutomationSupport.defaultOutputURL(inputs: inputs, format: format)
        let options = try JuanshuAutomationSupport.creationOptions(
            format: format,
            level: level,
            presetID: parsed.value("preset"),
            exclusions: parsed.values("exclude"),
            password: try JuanshuAutomationSupport.password(parsed.value("password")),
            solid: parsed.flag("solid") ? true : parsed.flag("no-solid") ? false : nil,
            split: parsed.value("split"),
            privacyFiltering: !parsed.flag("no-privacy-filter")
        )
        let result = try await JuanshuAutomationSupport.create(format: format, inputs: inputs, output: outputURL, options: options)
        write(JuanshuAutomationSupport.creationSummary(result), to: .standardOutput)
    }

    private static func extract(_ parsed: ParsedArguments) async throws {
        let url = try singleArchive(parsed)
        let destination = try parsed.value("output").map { try JuanshuAutomationSupport.fileURL($0, label: "输出目录") }
        guard !(parsed.flag("windows-safe") && parsed.flag("no-windows-safe")) else {
            throw UsageError("--windows-safe 与 --no-windows-safe 不能同时使用")
        }
        let options = ArchiveExtractionOptions(
            skipEmptyDirectories: parsed.flag("skip-empty"),
            flattenDirectories: parsed.flag("flatten"),
            windowsSafeNames: parsed.flag("no-windows-safe") ? false : true,
            keepBroken: parsed.flag("keep-broken")
        )
        let result = try await JuanshuAutomationSupport.extract(
            archiveURL: url,
            password: try JuanshuAutomationSupport.password(parsed.value("password")),
            destinationDirectory: destination,
            options: options,
            selectedPaths: parsed.values("include"),
            encoding: try JuanshuAutomationSupport.filenameEncoding(named: parsed.value("encoding"))
        )
        var summary = "已解压：\(result.finalURL.path)\n\(result.plan.summary)"
        if result.isPartial {
            summary += "\n抢救模式：以下条目损坏未能解压：\(result.failedPaths.joined(separator: "、"))"
        }
        write(summary, to: .standardOutput)
    }

    private static func test(_ parsed: ParsedArguments) async throws {
        let url = try singleArchive(parsed)
        try await JuanshuAutomationSupport.test(at: url, password: try JuanshuAutomationSupport.password(parsed.value("password")))
        write("完整性测试通过：\(url.path)", to: .standardOutput)
    }

    private static func hash(_ parsed: ParsedArguments) async throws {
        let url = try singleArchive(parsed)
        let requested = parsed.values("algorithm")
        let algorithms: [ArchiveHashAlgorithm]
        if parsed.flag("all") {
            algorithms = ArchiveHashAlgorithm.allCases
        } else if !requested.isEmpty {
            algorithms = try requested.map { name in
                guard let algorithm = ArchiveHashAlgorithm.parse(name) else {
                    throw UsageError("未知哈希算法“\(name)”；用 --help 查看支持的名称")
                }
                return algorithm
            }
        } else {
            var selected: [ArchiveHashAlgorithm] = []
            if parsed.flag("sha256") || !parsed.flag("crc32") { selected.append(.sha256) }
            if parsed.flag("crc32") { selected.append(.crc32) }
            algorithms = selected
        }
        let result = try await JuanshuAutomationSupport.checksum(at: url, algorithms: algorithms)
        write(JuanshuAutomationSupport.checksumSummary(
            archive: url, result: result, algorithms: algorithms
        ), to: .standardOutput)
    }

    private static func open(_ parsed: ParsedArguments) throws {
        let url = try singleArchive(parsed)
        let openURL = try JuanshuAutomationSupport.makeOpenURL(fileURL: url)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = [openURL.absoluteString]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.standardError
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw ArchiveError.unsupportedOperation("无法调起卷舒（open 退出码 \(process.terminationStatus)）；请确认已注册 juanshu URL scheme")
        }
        write("已请求卷舒打开：\(url.path)", to: .standardOutput)
    }

    private static func singleArchive(_ parsed: ParsedArguments) throws -> URL {
        guard parsed.positionals.count == 1 else {
            throw UsageError("需要且只能提供一个归档或文件路径")
        }
        return try JuanshuAutomationSupport.existingFileURL(parsed.positionals[0], label: "归档")
    }

    private static func grep(_ parsed: ParsedArguments) async throws {
        guard parsed.positionals.count == 2 else { throw UsageError("grep 需要提供归档和搜索关键词") }
        let url = try JuanshuAutomationSupport.existingFileURL(parsed.positionals[0], label: "归档")
        let maxMatches = try parsed.value("max-matches").map { value -> Int in
            guard let number = Int(value), (1...10_000).contains(number) else {
                throw UsageError("--max-matches 必须是 1 到 10000 之间的整数")
            }
            return number
        } ?? 500
        let options = ArchiveGrepOptions(
            pattern: parsed.positionals[1],
            isRegularExpression: parsed.flag("regex"),
            isCaseSensitive: parsed.flag("case-sensitive"),
            maxMatches: maxMatches,
            includedExtensions: parsed.values("include")
        )
        let result = try await JuanshuAutomationSupport.grep(
            at: url,
            password: try JuanshuAutomationSupport.password(parsed.value("password")),
            options: options
        )
        write(JuanshuAutomationSupport.grepSummary(result), to: .standardOutput)
    }

    private static func convert(_ parsed: ParsedArguments) async throws {
        guard parsed.positionals.count == 1 else { throw UsageError("convert 需要提供一个源归档") }
        let url = try JuanshuAutomationSupport.existingFileURL(parsed.positionals[0], label: "源归档")
        let format = try JuanshuAutomationSupport.format(named: parsed.value("format") ?? "zip")
        guard format.isCreatable else { throw UsageError("目标格式不支持创建：\(format.displayName)") }
        let level = try parsed.value("level").map { value -> Int in
            guard let level = Int(value), (0...9).contains(level) else {
                throw UsageError("--level 必须是 0 到 9 之间的整数")
            }
            return level
        }
        let password = try JuanshuAutomationSupport.password(parsed.value("password"))
        let output = try parsed.value("output").map { try JuanshuAutomationSupport.fileURL($0, label: "输出路径") }
            ?? url.deletingPathExtension().appendingPathExtension(format.fileExtension)
        let creationOptions = try JuanshuAutomationSupport.creationOptions(
            format: format, level: level, password: password
        )
        let result = try await JuanshuAutomationSupport.convert(
            at: url, to: format, output: output, password: password, options: creationOptions
        )
        write(JuanshuAutomationSupport.conversionSummary(result), to: .standardOutput)
    }

    private static func entryHash(_ parsed: ParsedArguments) async throws {
        let url = try singleArchive(parsed)
        let digests = try await JuanshuAutomationSupport.entryDigests(
            at: url,
            password: try JuanshuAutomationSupport.password(parsed.value("password")),
            includeSHA256: !parsed.flag("no-sha256")
        )
        write(JuanshuAutomationSupport.entryDigestSummary(digests), to: .standardOutput)
    }

    private static func diff(_ parsed: ParsedArguments) async throws {
        guard parsed.positionals.count == 2 else { throw UsageError("diff 需要两个归档路径") }
        let left = try JuanshuAutomationSupport.existingFileURL(parsed.positionals[0], label: "左侧归档")
        let right = try JuanshuAutomationSupport.existingFileURL(parsed.positionals[1], label: "右侧归档")
        let shared = try JuanshuAutomationSupport.password(parsed.value("password"))
        let leftPassword = try JuanshuAutomationSupport.password(parsed.value("left-password")) ?? shared
        let rightPassword = try JuanshuAutomationSupport.password(parsed.value("right-password")) ?? shared
        let result = try await JuanshuAutomationSupport.diff(
            left: left, right: right, leftPassword: leftPassword, rightPassword: rightPassword
        )
        write(JuanshuAutomationSupport.diffSummary(result), to: .standardOutput)
    }

    private static func write(_ text: String, to handle: FileHandle) {
        let bytes = Array((text + "\n").utf8)
        bytes.withUnsafeBytes { buffer in
            // 直接写文件描述符：下游 `head` 等提前关闭管道时不会抛出 NSException。
            _ = Darwin.write(handle.fileDescriptor, buffer.baseAddress, buffer.count)
        }
    }
}
