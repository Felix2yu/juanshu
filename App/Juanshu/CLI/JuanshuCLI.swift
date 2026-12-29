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
                + "       [--split <大小>] [--output <路径>] [--no-privacy-filter]\n"
                + "       [--separate] [--on-conflict rename|skip|fail]"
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
            case .convert: "将归档转换为另一种可创建格式（ZIP/TAR/7z/Gzip/Bzip2/XZ/Zstandard/LZ4/Brotli/LZFSE 及复合 TAR）。"
            case .entryHash: "输出归档内每个文件的 CRC32 与 SHA-256 清单。"
            case .diff: "比较两个归档的文件清单与内容差异。"
            }
        }
    }

    private struct ParsedArguments {
        var positionals: [String] = []
        var values: [String: [String]] = [:]
        var flags: Set<String> = []
        var wantsJSON = false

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

    /// MCP stdio 服务通过替换输出汇聚点捕获 CLI 的结构化输出，避免重复实现命令逻辑。
    private static let outputSink = OutputSinkBox()

    private final class OutputSinkBox: @unchecked Sendable {
        private let lock = NSLock()
        private var handler: ((String, FileHandle) -> Void)?
        func set(_ handler: ((String, FileHandle) -> Void)?) {
            lock.lock()
            self.handler = handler
            lock.unlock()
        }
        @discardableResult
        func call(_ text: String, _ handle: FileHandle) -> Bool {
            lock.lock()
            let current = handler
            lock.unlock()
            guard let current else { return false }
            current(text, handle)
            return true
        }
    }

    public static func main() async {
        let status = await run()
        exit(status)
    }

    /// Returns 0 on success, 2 on usage errors, 1 on operation errors, and 130 on cancellation.
    @discardableResult
    public static func run(arguments: [String]? = nil) async -> Int32 {
        let rawArguments = arguments ?? Array(CommandLine.arguments.dropFirst())
        let wantsJSON = rawArguments.contains("--json")
        let arguments = rawArguments.filter { $0 != "--json" }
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
            var parsed = try parse(Array(arguments.dropFirst()), command: command)
            parsed.wantsJSON = wantsJSON
            if parsed.flag("help") {
                write(commandHelp(command), to: .standardOutput)
                return 0
            }
            try await execute(command, parsed)
            return 0
        } catch is CancellationError {
            if wantsJSON {
                writeJSON(["error": "操作已取消"], to: .standardError)
            } else {
                write("卷舒：操作已取消", to: .standardError)
            }
            return 130
        } catch let error as UsageError {
            if wantsJSON {
                writeJSON(["error": error.message], to: .standardError)
            } else {
                write("卷舒：\(error.message)\n使用 --help 查看帮助。", to: .standardError)
            }
            return 2
        } catch {
            if wantsJSON {
                writeJSON(["error": error.localizedDescription], to: .standardError)
            } else {
                write("卷舒：\(error.localizedDescription)", to: .standardError)
            }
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
          mcp        启动 MCP stdio 服务（--allow-write 启用写入工具）

        通用选项：
          -h, --help     显示帮助
          --version      显示版本
          --json         以 JSON 输出结果（错误以 JSON 写入 stderr）
          help <子命令>  显示子命令帮助

        示例：
          juanshu list backup.7z
          juanshu create ~/Documents --format 7z --preset 7z-recommended --output ~/Archive.7z
          juanshu create a.txt b.txt --format zip --exclude '.tmp' --exclude 'path:private'
          juanshu create a.txt b.txt --separate --output ~/Archives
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

             --format <格式>       zip（默认）、tar、7z、gzip、bzip2、xz、zstd、lz4、brotli、lzfse、
                                   tar.gz / tar.bz2 / tar.xz / tar.zst / tar.lz4 / tar.br / tar.lzfse
             --level <0...9>       压缩级别；显式指定时覆盖预设
             --preset <ID>         例如 zip-recommended、7z-fast、7z-split
             --exclude <规则>       可重复；子串、.扩展名，或 path:/name:/ext:/size>:/size<:/before:/after:
             --password <密码>     加密归档
             --solid / --no-solid 7z 固实压缩；不指定时 7z 默认开启
             --split <大小>        分卷大小，例如 4G、512M、1073741824
             --output <路径>       输出路径；默认根据第一个输入自动命名
             --no-privacy-filter  关闭默认隐私元数据过滤
             --separate            每个输入分别生成独立归档；--output 此时作为目标目录
             --on-conflict <策略>  --separate 时遇到同名归档：rename（默认，自动编号）、skip、fail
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

             --format <格式>       zip、tar、7z、gzip、bzip2、xz、zstd、lz4、brotli、lzfse 及 tar.<过滤器>（默认 zip）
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
            allowedValues = ["format", "level", "preset", "exclude", "password", "split", "output", "on-conflict"]
            allowedFlags = ["help", "solid", "no-solid", "no-privacy-filter", "separate"]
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

    private static func mutationJSON(command: Command, result: ArchiveMutationResult) -> [String: Any] {
        let files = result.entries.filter { !$0.isDirectory }.count
        return [
            "command": command.rawValue,
            "archive": result.url.path,
            "fileCount": files,
            "directoryCount": result.entries.count - files,
            "entries": result.entries.map(\.path)
        ]
    }

    private static func delete(_ parsed: ParsedArguments) async throws {
        let (url, paths) = try archiveAndPaths(parsed, command: .delete, minimumPaths: 1)
        let result = try await JuanshuAutomationSupport.mutate(
            .delete(paths: paths),
            archive: url,
            password: try JuanshuAutomationSupport.password(parsed.value("password"))
        )
        if parsed.wantsJSON {
            writeJSON(mutationJSON(command: .delete, result: result))
        } else {
            write(JuanshuAutomationSupport.mutationSummary(result), to: .standardOutput)
        }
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
        if parsed.wantsJSON {
            writeJSON(mutationJSON(command: .rename, result: result))
        } else {
            write(JuanshuAutomationSupport.mutationSummary(result), to: .standardOutput)
        }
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
        if parsed.wantsJSON {
            writeJSON(mutationJSON(command: .add, result: result))
        } else {
            write(JuanshuAutomationSupport.mutationSummary(result), to: .standardOutput)
        }
    }

    private static func list(_ parsed: ParsedArguments) async throws {
        let url = try singleArchive(parsed)
        let entries = try await JuanshuAutomationSupport.list(
            at: url,
            password: try JuanshuAutomationSupport.password(parsed.value("password")),
            encoding: try JuanshuAutomationSupport.filenameEncoding(named: parsed.value("encoding"))
        )
        if parsed.wantsJSON {
            let visible = entries.filter { !$0.isMetadata }
            var object: [String: Any] = [
                "command": "list",
                "archive": url.path,
                "fileCount": visible.filter { !$0.isDirectory }.count,
                "directoryCount": visible.filter(\.isDirectory).count,
                "uncompressedSize": visible.reduce(UInt64(0)) { $0 + $1.size },
                "entries": visible.map(jsonEntry)
            ]
            if let format = ArchiveFormat.detect(from: url)?.rawValue { object["format"] = format }
            writeJSON(object)
        } else {
            write(JuanshuAutomationSupport.listSummary(archive: url, entries: entries), to: .standardOutput)
        }
    }

    private static func create(_ parsed: ParsedArguments) async throws {
        guard !parsed.positionals.isEmpty else { throw UsageError("create 至少需要一个输入路径") }
        let inputs = try JuanshuAutomationSupport.inputURLs(parsed.positionals)
        let formatName = try parsed.value("format") ?? "zip"
        let format = try JuanshuAutomationSupport.format(named: formatName)
        let level = try parsed.value("level").map { value -> Int in
            guard let level = Int(value), (0...9).contains(level) else {
                throw UsageError("--level 必须是 0 到 9 之间的整数")
            }
            return level
        }
        guard !(parsed.flag("solid") && parsed.flag("no-solid")) else {
            throw UsageError("--solid 与 --no-solid 不能同时使用")
        }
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
        if parsed.flag("separate") {
            try await createSeparately(
                parsed,
                inputs: inputs,
                format: format,
                formatName: formatName,
                options: options
            )
            return
        }
        let outputURL = try parsed.value("output").map { try JuanshuAutomationSupport.fileURL($0, label: "输出路径") }
            ?? JuanshuAutomationSupport.defaultOutputURL(
                inputs: inputs,
                format: format,
                extensionOverride: JuanshuAutomationSupport.creationExtension(for: formatName, format: format)
            )
        let result = try await JuanshuAutomationSupport.create(format: format, inputs: inputs, output: outputURL, options: options)
        if parsed.wantsJSON {
            writeJSON([
                "command": "create",
                "format": format.rawValue,
                "outputs": result.outputURLs.map(\.path),
                "includedFileCount": result.manifest.includedFileCount,
                "excludedFileCount": result.manifest.excludedFileCount,
                "includedBytes": result.manifest.includedBytes,
                "tested": result.tested
            ])
        } else {
            write(JuanshuAutomationSupport.creationSummary(result), to: .standardOutput)
        }
    }

    private static func createSeparately(
        _ parsed: ParsedArguments,
        inputs: [URL],
        format: ArchiveFormat,
        formatName: String,
        options: ArchiveCreationOptions
    ) async throws {
        let conflictPolicy = try parsed.value("on-conflict") ?? "rename"
        guard ["rename", "skip", "fail"].contains(conflictPolicy) else {
            throw UsageError("--on-conflict 只能是 rename、skip 或 fail")
        }
        let destination: URL?
        if let raw = try parsed.value("output") {
            let url = try JuanshuAutomationSupport.fileURL(raw, label: "输出目录")
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) {
                guard isDirectory.boolValue else {
                    throw UsageError("--separate 时 --output 必须是目录")
                }
            } else {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            }
            destination = url
        } else {
            destination = nil
        }

        let extensionName = JuanshuAutomationSupport.creationExtension(for: formatName, format: format)
        var created: [URL] = []
        var skipped: [String] = []
        var failures: [[String: String]] = []
        for input in inputs {
            let directory = destination ?? input.deletingLastPathComponent()
            let isDir = (try? input.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            let base = isDir ? input.lastPathComponent : input.deletingPathExtension().lastPathComponent
            let candidate = directory.appendingPathComponent(base).appendingPathExtension(extensionName)
            var output = candidate
            if FileManager.default.fileExists(atPath: candidate.path) {
                switch conflictPolicy {
                case "skip":
                    skipped.append(input.path)
                    continue
                case "rename":
                    output = ExtractionPlanner.uniqueURL(for: candidate)
                default:
                    failures.append(["input": input.path, "error": "输出已存在：\(candidate.path)"])
                    continue
                }
            }
            do {
                let result = try await JuanshuAutomationSupport.create(
                    format: format,
                    inputs: [input],
                    output: output,
                    options: options
                )
                created.append(contentsOf: result.outputURLs)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failures.append(["input": input.path, "error": error.localizedDescription])
            }
        }

        if parsed.wantsJSON {
            writeJSON([
                "command": "create-separate",
                "format": format.rawValue,
                "outputs": created.map(\.path),
                "skipped": skipped,
                "failures": failures
            ])
        } else {
            var lines = ["已创建 \(created.count) 个归档文件"]
            for path in created { lines.append("已创建：\(path)") }
            for path in skipped { lines.append("跳过（已存在）：\(path)") }
            for failure in failures {
                lines.append("失败：\(failure["input"] ?? "")：\(failure["error"] ?? "")")
            }
            write(lines.joined(separator: "\n"), to: .standardOutput)
        }
        if !failures.isEmpty {
            throw ArchiveError.unsupportedOperation("部分项目未能压缩（共 \(failures.count) 项）")
        }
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
        if parsed.wantsJSON {
            writeJSON([
                "command": "extract",
                "archive": url.path,
                "destination": result.finalURL.path,
                "summary": result.plan.summary,
                "partial": result.isPartial,
                "failedPaths": result.failedPaths
            ])
        } else {
            var summary = "已解压：\(result.finalURL.path)\n\(result.plan.summary)"
            if result.isPartial {
                summary += "\n抢救模式：以下条目损坏未能解压：\(result.failedPaths.joined(separator: "、"))"
            }
            write(summary, to: .standardOutput)
        }
    }

    private static func test(_ parsed: ParsedArguments) async throws {
        let url = try singleArchive(parsed)
        try await JuanshuAutomationSupport.test(at: url, password: try JuanshuAutomationSupport.password(parsed.value("password")))
        if parsed.wantsJSON {
            writeJSON(["command": "test", "archive": url.path, "ok": true])
        } else {
            write("完整性测试通过：\(url.path)", to: .standardOutput)
        }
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
        if parsed.wantsJSON {
            var checksums: [String: String] = [:]
            for (algorithm, value) in result.orderedValues {
                checksums[algorithm.displayName] = value.uppercased()
            }
            writeJSON([
                "command": "hash",
                "archive": url.path,
                "size": result.byteCount,
                "checksums": checksums
            ])
        } else {
            write(JuanshuAutomationSupport.checksumSummary(
                archive: url, result: result, algorithms: algorithms
            ), to: .standardOutput)
        }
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
        if parsed.wantsJSON {
            writeJSON(["command": "open", "archive": url.path, "url": openURL.absoluteString])
        } else {
            write("已请求卷舒打开：\(url.path)", to: .standardOutput)
        }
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
        if parsed.wantsJSON {
            writeJSON([
                "command": "grep",
                "archive": url.path,
                "pattern": options.pattern,
                "matchedCount": result.matches.count,
                "scannedEntries": result.scannedEntries,
                "truncated": result.truncated,
                "matches": result.matches.map { [
                    "entryPath": $0.entryPath,
                    "lineNumber": $0.lineNumber,
                    "line": $0.line
                ] }
            ])
        } else {
            write(JuanshuAutomationSupport.grepSummary(result), to: .standardOutput)
        }
    }

    private static func convert(_ parsed: ParsedArguments) async throws {
        guard parsed.positionals.count == 1 else { throw UsageError("convert 需要提供一个源归档") }
        let url = try JuanshuAutomationSupport.existingFileURL(parsed.positionals[0], label: "源归档")
        let formatName = try parsed.value("format") ?? "zip"
        let format = try JuanshuAutomationSupport.format(named: formatName)
        guard format.isCreatable else { throw UsageError("目标格式不支持创建：\(format.displayName)") }
        let level = try parsed.value("level").map { value -> Int in
            guard let level = Int(value), (0...9).contains(level) else {
                throw UsageError("--level 必须是 0 到 9 之间的整数")
            }
            return level
        }
        let password = try JuanshuAutomationSupport.password(parsed.value("password"))
        let output = try parsed.value("output").map { try JuanshuAutomationSupport.fileURL($0, label: "输出路径") }
            ?? url.deletingPathExtension().appendingPathExtension(
                JuanshuAutomationSupport.creationExtension(for: formatName, format: format)
            )
        let creationOptions = try JuanshuAutomationSupport.creationOptions(
            format: format, level: level, password: password
        )
        let result = try await JuanshuAutomationSupport.convert(
            at: url, to: format, output: output, password: password, options: creationOptions
        )
        if parsed.wantsJSON {
            writeJSON([
                "command": "convert",
                "source": result.sourceURL.path,
                "outputs": result.outputURLs.map(\.path),
                "format": result.format.rawValue,
                "entryCount": result.entryCount
            ])
        } else {
            write(JuanshuAutomationSupport.conversionSummary(result), to: .standardOutput)
        }
    }

    private static func entryHash(_ parsed: ParsedArguments) async throws {
        let url = try singleArchive(parsed)
        let digests = try await JuanshuAutomationSupport.entryDigests(
            at: url,
            password: try JuanshuAutomationSupport.password(parsed.value("password")),
            includeSHA256: !parsed.flag("no-sha256")
        )
        if parsed.wantsJSON {
            writeJSON([
                "command": "entry-hash",
                "archive": url.path,
                "entries": digests.map { digest in
                    var object: [String: Any] = ["path": digest.path, "size": digest.size]
                    if let crc = digest.crc32 { object["crc32"] = crc.uppercased() }
                    if let sha = digest.sha256 { object["sha256"] = sha.uppercased() }
                    return object
                }
            ])
        } else {
            write(JuanshuAutomationSupport.entryDigestSummary(digests), to: .standardOutput)
        }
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
        if parsed.wantsJSON {
            let entries: [[String: Any]] = result.entries.compactMap { entry in
                guard entry.change != .unchanged else { return nil }
                var object: [String: Any] = ["path": entry.path, "change": entry.change.rawValue]
                if let size = entry.leftSize { object["leftSize"] = size }
                if let size = entry.rightSize { object["rightSize"] = size }
                return object
            }
            writeJSON([
                "command": "diff",
                "left": left.path,
                "right": right.path,
                "addedCount": result.addedCount,
                "removedCount": result.removedCount,
                "modifiedCount": result.modifiedCount,
                "unchangedCount": result.unchangedCount,
                "entries": entries
            ])
        } else {
            write(JuanshuAutomationSupport.diffSummary(result), to: .standardOutput)
        }
    }

    private static func write(_ text: String, to handle: FileHandle) {
        if outputSink.call(text, handle) { return }
        let bytes = Array((text + "\n").utf8)
        bytes.withUnsafeBytes { buffer in
            // 直接写文件描述符：下游 `head` 等提前关闭管道时不会抛出 NSException。
            _ = Darwin.write(handle.fileDescriptor, buffer.baseAddress, buffer.count)
        }
    }

    private static func writeJSON(_ object: [String: Any], to handle: FileHandle = .standardOutput) {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]),
              let text = String(data: data, encoding: .utf8) else {
            write("{\"error\":\"无法编码 JSON 结果\"}", to: handle)
            return
        }
        write(text, to: handle)
    }

    private static func jsonEntry(_ entry: ArchiveEntry) -> [String: Any] {
        var object: [String: Any] = [
            "path": entry.path,
            "isDirectory": entry.isDirectory,
            "size": entry.size
        ]
        if let compressedSize = entry.compressedSize { object["compressedSize"] = compressedSize }
        if let modifiedDate = entry.modifiedDate { object["modified"] = modifiedDate.formatted(.iso8601) }
        if let method = entry.method { object["method"] = method }
        if let crc32 = entry.crc32 { object["crc32"] = crc32.uppercased() }
        object["encrypted"] = entry.isEncrypted
        return object
    }
}

// MARK: - MCP stdio 服务

extension JuanshuCLI {
    private static let mcpProtocolVersion = "2024-11-05"

    private static let readOnlyToolNames: Set<String> = [
        "juanshu_info", "juanshu_list", "juanshu_test", "juanshu_read",
        "juanshu_grep", "juanshu_entry_hash", "juanshu_diff", "juanshu_hash"
    ]

    private static let writeToolNames: Set<String> = [
        "juanshu_extract", "juanshu_create", "juanshu_convert",
        "juanshu_delete", "juanshu_rename", "juanshu_add"
    ]

    public static func runMCP(arguments: [String]) async -> Int32 {
        if arguments.contains("--help") || arguments.contains("-h") {
            write("用法：juanshu mcp [--allow-write]\n\n通过 stdin/stdout 提供 MCP JSON-RPC stdio 服务。写入工具默认隐藏，需要 --allow-write 显式启用。", to: .standardError)
            return 0
        }
        let unknown = arguments.filter { $0 != "--allow-write" }
        if !unknown.isEmpty {
            write("卷舒 MCP：未知选项“\(unknown[0])”；仅支持 --allow-write", to: .standardError)
            return 2
        }
        let allowWrite = arguments.contains("--allow-write")
        for await line in mcpStdinLines() {
            guard let data = line.data(using: .utf8),
                  let request = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                mcpWriteJSON([
                    "jsonrpc": "2.0",
                    "id": NSNull(),
                    "error": ["code": -32700, "message": "JSON 解析失败"]
                ])
                continue
            }
            guard let id = request["id"], !(id is NSNull) else {
                // 通知类消息（如 notifications/initialized）不返回响应。
                continue
            }
            let method = request["method"] as? String ?? ""
            let params = request["params"] as? [String: Any] ?? [:]
            let response: [String: Any]
            switch method {
            case "initialize":
                response = [
                    "jsonrpc": "2.0", "id": id,
                    "result": [
                        "protocolVersion": mcpProtocolVersion,
                        "capabilities": ["tools": [:]],
                        "serverInfo": ["name": "juanshu", "version": "1.0"]
                    ]
                ]
            case "ping":
                response = ["jsonrpc": "2.0", "id": id, "result": [:]]
            case "tools/list":
                response = ["jsonrpc": "2.0", "id": id, "result": ["tools": mcpToolDefinitions(allowWrite: allowWrite)]]
            case "tools/call":
                let name = params["name"] as? String ?? ""
                let args = params["arguments"] as? [String: Any] ?? [:]
                let result = await mcpHandleToolCall(name: name, arguments: args, allowWrite: allowWrite)
                response = ["jsonrpc": "2.0", "id": id, "result": result]
            default:
                response = [
                    "jsonrpc": "2.0", "id": id,
                    "error": ["code": -32601, "message": "未知方法：\(method)"]
                ]
            }
            mcpWriteJSON(response)
        }
        return 0
    }

    private static func mcpStdinLines() -> AsyncStream<String> {
        AsyncStream { continuation in
            Task.detached(priority: .utility) {
                let handle = FileHandle.standardInput
                var buffer = Data()
                while true {
                    let data = handle.availableData
                    if data.isEmpty { break }
                    buffer.append(data)
                    while let newline = buffer.firstIndex(of: 0x0A) {
                        let line = Data(buffer.prefix(upTo: newline))
                        buffer.removeSubrange(buffer.startIndex...newline)
                        if !line.isEmpty, let text = String(data: line, encoding: .utf8) {
                            continuation.yield(text)
                        }
                    }
                }
                if !buffer.isEmpty, let text = String(data: buffer, encoding: .utf8) {
                    continuation.yield(text)
                }
                continuation.finish()
            }
        }
    }

    private static func mcpWriteJSON(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]),
              let text = String(data: data, encoding: .utf8) else { return }
        FileHandle.standardOutput.write(Data((text + "\n").utf8))
    }

    private static func mcpToolDefinitions(allowWrite: Bool) -> [[String: Any]] {
        let password: [String: Any] = ["type": "string", "description": "加密归档密码"]
        let path: [String: Any] = ["type": "string", "description": "本地归档路径"]
        var tools: [[String: Any]] = [
            [
                "name": "juanshu_info",
                "description": "读取归档摘要：格式、文件数、目录数、未压缩大小与是否加密，不返回条目列表。",
                "inputSchema": ["type": "object", "required": ["path"],
                                "properties": ["path": path, "password": password]]
            ],
            [
                "name": "juanshu_list",
                "description": "分页列出归档条目，支持 offset/limit（默认 200，上限 2000）与编码指定，避免大归档刷屏。",
                "inputSchema": ["type": "object", "required": ["path"],
                                "properties": ["path": path, "password": password,
                                               "encoding": ["type": "string", "description": "auto/utf8/gb18030/big5/shift_jis/euc_kr/windows1252/windows1251"],
                                               "offset": ["type": "integer", "minimum": 0],
                                               "limit": ["type": "integer", "minimum": 1]]]
            ],
            [
                "name": "juanshu_test",
                "description": "执行归档完整性测试，不写入任何文件。",
                "inputSchema": ["type": "object", "required": ["path"],
                                "properties": ["path": path, "password": password]]
            ],
            [
                "name": "juanshu_read",
                "description": "读取归档内单个文本条目（UTF-8 文本或二进制 Hex 预览），默认最多 262144 字节，上限 4194304。",
                "inputSchema": ["type": "object", "required": ["path", "entry"],
                                "properties": ["path": path,
                                               "entry": ["type": "string", "description": "归档内条目路径"],
                                               "password": password,
                                               "max_bytes": ["type": "integer", "minimum": 1]]]
            ],
            [
                "name": "juanshu_grep",
                "description": "在归档内文本文件中搜索关键词或正则表达式，返回文件路径、行号与行内容。",
                "inputSchema": ["type": "object", "required": ["path", "pattern"],
                                "properties": ["path": path,
                                               "pattern": ["type": "string"],
                                               "password": password,
                                               "regex": ["type": "boolean"],
                                               "case_sensitive": ["type": "boolean"],
                                               "max_matches": ["type": "integer", "minimum": 1],
                                               "include": ["type": "array", "items": ["type": "string"]]]]
            ],
            [
                "name": "juanshu_entry_hash",
                "description": "输出归档内每个文件的 CRC32 与 SHA-256 清单。",
                "inputSchema": ["type": "object", "required": ["path"],
                                "properties": ["path": path, "password": password,
                                               "no_sha256": ["type": "boolean"]]]
            ],
            [
                "name": "juanshu_diff",
                "description": "比较两个归档的新增、删除与修改条目。",
                "inputSchema": ["type": "object", "required": ["left", "right"],
                                "properties": ["left": path, "right": path,
                                               "password": password,
                                               "left_password": ["type": "string"],
                                               "right_password": ["type": "string"]]]
            ],
            [
                "name": "juanshu_hash",
                "description": "计算归档文件级哈希；支持 7zz 全部 10 种算法。",
                "inputSchema": ["type": "object", "required": ["path"],
                                "properties": ["path": path, "password": password,
                                               "algorithm": ["type": "array", "items": ["type": "string"]],
                                               "all": ["type": "boolean"]]]
            ]
        ]
        if allowWrite {
            tools.append(contentsOf: [
                [
                    "name": "juanshu_extract",
                    "description": "安全解压到指定目录；支持选中条目、抢救模式与历史文件名编码，防路径穿越。",
                    "inputSchema": ["type": "object", "required": ["path", "dest"],
                                    "properties": ["path": path,
                                                   "dest": ["type": "string", "description": "目标目录"],
                                                   "password": password,
                                                   "include": ["type": "array", "items": ["type": "string"]],
                                                   "flatten": ["type": "boolean"],
                                                   "skip_empty": ["type": "boolean"],
                                                   "windows_safe": ["type": "boolean"],
                                                   "keep_broken": ["type": "boolean"],
                                                   "encoding": ["type": "string"]]]
                ],
                [
                    "name": "juanshu_create",
                    "description": "从文件或文件夹创建 ZIP/TAR/7z/Gzip/Bzip2/XZ/Zstandard/LZ4/Brotli/LZFSE 及复合 TAR 归档。",
                    "inputSchema": ["type": "object", "required": ["inputs"],
                                    "properties": ["inputs": ["type": "array", "items": ["type": "string"]],
                                                   "format": ["type": "string"], "level": ["type": "integer"],
                                                   "preset": ["type": "string"],
                                                   "exclude": ["type": "array", "items": ["type": "string"]],
                                                   "password": password, "solid": ["type": "boolean"],
                                                   "split": ["type": "string"], "output": ["type": "string"],
                                                   "no_privacy_filter": ["type": "boolean"],
                                                   "separate": ["type": "boolean", "description": "每个输入分别生成独立归档"],
                                                   "on_conflict": ["type": "string", "description": "rename/skip/fail"]]]
                ],
                [
                    "name": "juanshu_convert",
                    "description": "将可读归档转换为另一种可创建格式。",
                    "inputSchema": ["type": "object", "required": ["path", "format"],
                                    "properties": ["path": path, "format": ["type": "string"],
                                                   "output": ["type": "string"],
                                                   "password": password, "level": ["type": "integer"]]]
                ],
                [
                    "name": "juanshu_delete",
                    "description": "从 ZIP/TAR/7z 归档删除指定条目，先在临时副本上操作再替换原包。",
                    "inputSchema": ["type": "object", "required": ["path", "entries"],
                                    "properties": ["path": path,
                                                   "entries": ["type": "array", "items": ["type": "string"]],
                                                   "password": password]]
                ],
                [
                    "name": "juanshu_rename",
                    "description": "重命名归档内单个条目。",
                    "inputSchema": ["type": "object", "required": ["path", "from", "to"],
                                    "properties": ["path": path,
                                                   "from": ["type": "string"], "to": ["type": "string"],
                                                   "password": password]]
                ],
                [
                    "name": "juanshu_add",
                    "description": "向归档添加或更新文件/文件夹，可用 as 指定归档内路径。",
                    "inputSchema": ["type": "object", "required": ["path", "files"],
                                    "properties": ["path": path,
                                                   "files": ["type": "array", "items": ["type": "string"]],
                                                   "as": ["type": "array", "items": ["type": "string"]],
                                                   "password": password]]
                ]
            ])
        }
        return tools
    }

    private static func mcpToolResult(_ text: String, isError: Bool = false) -> [String: Any] {
        ["content": [["type": "text", "text": text]], "isError": isError]
    }

    private static func mcpHandleToolCall(
        name: String,
        arguments: [String: Any],
        allowWrite: Bool
    ) async -> [String: Any] {
        if writeToolNames.contains(name) && !allowWrite {
            return mcpToolResult("写入工具未启用；请使用 juanshu mcp --allow-write 启动服务。", isError: true)
        }
        guard readOnlyToolNames.contains(name) || writeToolNames.contains(name) else {
            return mcpToolResult("未知工具：\(name)", isError: true)
        }
        do {
            if name == "juanshu_read" {
                let text = try await mcpReadEntry(arguments)
                return mcpToolResult(text)
            }
            let cliArguments = try mcpCLIArguments(for: name, arguments: arguments)
            var stdoutText = ""
            var stderrText = ""
            JuanshuCLI.outputSink.set { text, handle in
                if handle === FileHandle.standardOutput {
                    stdoutText += text + "\n"
                } else {
                    stderrText += text + "\n"
                }
            }
            defer { JuanshuCLI.outputSink.set(nil) }
            let status = await JuanshuCLI.run(arguments: cliArguments + ["--json"])
            guard status == 0 else {
                return mcpToolResult(stderrText.trimmingCharacters(in: .whitespacesAndNewlines), isError: true)
            }
            let trimmed = stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
            let text: String
            switch name {
            case "juanshu_list":
                text = mcpPageList(trimmed, arguments: arguments)
            case "juanshu_info":
                text = mcpArchiveInfo(trimmed)
            default:
                text = trimmed
            }
            return mcpToolResult(text)
        } catch {
            return mcpToolResult(error.localizedDescription, isError: true)
        }
    }

    private static func mcpString(_ value: Any?, key: String, required: Bool = false) throws -> String? {
        guard let value else {
            if required { throw ArchiveError.unsupportedOperation("缺少必填参数：\(key)") }
            return nil
        }
        guard let text = value as? String, !text.isEmpty else {
            throw ArchiveError.unsupportedOperation("参数 \(key) 必须是非空字符串")
        }
        return text
    }

    private static func mcpBool(_ value: Any?, key: String) throws -> Bool {
        guard let value else { return false }
        guard let bool = value as? Bool else {
            throw ArchiveError.unsupportedOperation("参数 \(key) 必须是布尔值")
        }
        return bool
    }

    private static func mcpInt(_ value: Any?, key: String) throws -> Int? {
        guard let value else { return nil }
        guard let number = value as? NSNumber else {
            throw ArchiveError.unsupportedOperation("参数 \(key) 必须是整数")
        }
        return number.intValue
    }

    private static func mcpStrings(_ value: Any?, key: String, required: Bool = false) throws -> [String] {
        guard let value else {
            if required { throw ArchiveError.unsupportedOperation("缺少必填参数：\(key)") }
            return []
        }
        guard let array = value as? [Any] else {
            throw ArchiveError.unsupportedOperation("参数 \(key) 必须是字符串数组")
        }
        return try array.map { item in
            guard let text = item as? String, !text.isEmpty else {
                throw ArchiveError.unsupportedOperation("参数 \(key) 包含无效字符串")
            }
            return text
        }
    }

    private static func mcpAppend(_ args: inout [String], option: String, value: String?) throws {
        guard let value, !value.isEmpty else { return }
        args.append("--\(option)")
        args.append(value)
    }

    private static func mcpAppendFlag(_ args: inout [String], flag: String, value: Any?, key: String) throws {
        if try mcpBool(value, key: key) { args.append("--\(flag)") }
    }

    private static func mcpCLIArguments(for name: String, arguments: [String: Any]) throws -> [String] {
        var args = [String]()
        switch name {
        case "juanshu_info", "juanshu_list", "juanshu_test", "juanshu_entry_hash", "juanshu_hash":
            let command: String
            switch name {
            case "juanshu_info", "juanshu_list": command = "list"
            case "juanshu_test": command = "test"
            case "juanshu_entry_hash": command = "entry-hash"
            default: command = "hash"
            }
            args.append(command)
            args.append(try mcpString(arguments["path"], key: "path", required: true)!)
            try mcpAppend(&args, option: "password", value: mcpString(arguments["password"], key: "password"))
            if let encoding = try mcpString(arguments["encoding"], key: "encoding") {
                try mcpAppend(&args, option: "encoding", value: encoding)
            }
            if name == "juanshu_entry_hash" {
                try mcpAppendFlag(&args, flag: "no-sha256", value: arguments["no_sha256"], key: "no_sha256")
            }
            if name == "juanshu_hash" {
                try mcpAppendFlag(&args, flag: "all", value: arguments["all"], key: "all")
                for algorithm in try mcpStrings(arguments["algorithm"], key: "algorithm") {
                    args.append("--algorithm")
                    args.append(algorithm)
                }
            }
        case "juanshu_grep":
            args.append("grep")
            args.append(try mcpString(arguments["path"], key: "path", required: true)!)
            args.append(try mcpString(arguments["pattern"], key: "pattern", required: true)!)
            try mcpAppend(&args, option: "password", value: mcpString(arguments["password"], key: "password"))
            try mcpAppendFlag(&args, flag: "regex", value: arguments["regex"], key: "regex")
            try mcpAppendFlag(&args, flag: "case-sensitive", value: arguments["case_sensitive"], key: "case_sensitive")
            if let maxMatches = try mcpInt(arguments["max_matches"], key: "max_matches") {
                try mcpAppend(&args, option: "max-matches", value: String(maxMatches))
            }
            for ext in try mcpStrings(arguments["include"], key: "include") {
                args.append("--include")
                args.append(ext)
            }
        case "juanshu_diff":
            args.append("diff")
            args.append(try mcpString(arguments["left"], key: "left", required: true)!)
            args.append(try mcpString(arguments["right"], key: "right", required: true)!)
            try mcpAppend(&args, option: "password", value: mcpString(arguments["password"], key: "password"))
            try mcpAppend(&args, option: "left-password", value: mcpString(arguments["left_password"], key: "left_password"))
            try mcpAppend(&args, option: "right-password", value: mcpString(arguments["right_password"], key: "right_password"))
        case "juanshu_extract":
            args.append("extract")
            args.append(try mcpString(arguments["path"], key: "path", required: true)!)
            try mcpAppend(&args, option: "output", value: mcpString(arguments["dest"], key: "dest", required: true))
            try mcpAppend(&args, option: "password", value: mcpString(arguments["password"], key: "password"))
            try mcpAppend(&args, option: "encoding", value: mcpString(arguments["encoding"], key: "encoding"))
            for path in try mcpStrings(arguments["include"], key: "include") {
                args.append("--include")
                args.append(path)
            }
            try mcpAppendFlag(&args, flag: "flatten", value: arguments["flatten"], key: "flatten")
            try mcpAppendFlag(&args, flag: "skip-empty", value: arguments["skip_empty"], key: "skip_empty")
            if arguments["windows_safe"] != nil {
                let windowsSafe = try mcpBool(arguments["windows_safe"], key: "windows_safe")
                if !windowsSafe { args.append("--no-windows-safe") }
            }
            try mcpAppendFlag(&args, flag: "keep-broken", value: arguments["keep_broken"], key: "keep_broken")
        case "juanshu_create":
            args.append("create")
            args.append(contentsOf: try mcpStrings(arguments["inputs"], key: "inputs", required: true))
            try mcpAppend(&args, option: "format", value: mcpString(arguments["format"], key: "format"))
            if let level = try mcpInt(arguments["level"], key: "level") {
                try mcpAppend(&args, option: "level", value: String(level))
            }
            try mcpAppend(&args, option: "preset", value: mcpString(arguments["preset"], key: "preset"))
            try mcpAppend(&args, option: "password", value: mcpString(arguments["password"], key: "password"))
            try mcpAppend(&args, option: "split", value: mcpString(arguments["split"], key: "split"))
            try mcpAppend(&args, option: "output", value: mcpString(arguments["output"], key: "output"))
            if arguments["solid"] != nil {
                let solid = try mcpBool(arguments["solid"], key: "solid")
                args.append(solid ? "--solid" : "--no-solid")
            }
            try mcpAppendFlag(&args, flag: "no-privacy-filter", value: arguments["no_privacy_filter"], key: "no_privacy_filter")
            try mcpAppendFlag(&args, flag: "separate", value: arguments["separate"], key: "separate")
            try mcpAppend(&args, option: "on-conflict", value: mcpString(arguments["on_conflict"], key: "on_conflict"))
            for rule in try mcpStrings(arguments["exclude"], key: "exclude") {
                args.append("--exclude")
                args.append(rule)
            }
        case "juanshu_convert":
            args.append("convert")
            args.append(try mcpString(arguments["path"], key: "path", required: true)!)
            try mcpAppend(&args, option: "format", value: mcpString(arguments["format"], key: "format", required: true))
            try mcpAppend(&args, option: "output", value: mcpString(arguments["output"], key: "output"))
            try mcpAppend(&args, option: "password", value: mcpString(arguments["password"], key: "password"))
            if let level = try mcpInt(arguments["level"], key: "level") {
                try mcpAppend(&args, option: "level", value: String(level))
            }
        case "juanshu_delete":
            args.append("delete")
            args.append(try mcpString(arguments["path"], key: "path", required: true)!)
            args.append(contentsOf: try mcpStrings(arguments["entries"], key: "entries", required: true))
            try mcpAppend(&args, option: "password", value: mcpString(arguments["password"], key: "password"))
        case "juanshu_rename":
            args.append("rename")
            args.append(try mcpString(arguments["path"], key: "path", required: true)!)
            args.append(try mcpString(arguments["from"], key: "from", required: true)!)
            args.append(try mcpString(arguments["to"], key: "to", required: true)!)
            try mcpAppend(&args, option: "password", value: mcpString(arguments["password"], key: "password"))
        case "juanshu_add":
            args.append("add")
            args.append(try mcpString(arguments["path"], key: "path", required: true)!)
            args.append(contentsOf: try mcpStrings(arguments["files"], key: "files", required: true))
            for path in try mcpStrings(arguments["as"], key: "as") {
                args.append("--as")
                args.append(path)
            }
            try mcpAppend(&args, option: "password", value: mcpString(arguments["password"], key: "password"))
        default:
            throw ArchiveError.unsupportedOperation("未知工具：\(name)")
        }
        return args
    }

    private static func mcpJSONDict(_ text: String) -> [String: Any] {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return object
    }

    private static func mcpPageList(_ text: String, arguments: [String: Any]) -> String {
        let object = mcpJSONDict(text)
        let entries = object["entries"] as? [[String: Any]] ?? []
        let offset = max(0, (try? mcpInt(arguments["offset"], key: "offset")) ?? 0)
        let requested = (try? mcpInt(arguments["limit"], key: "limit")) ?? 200
        let limit = min(2000, max(1, requested))
        let end = min(entries.count, offset + limit)
        let slice = offset < end ? Array(entries[offset..<end]) : []
        var result: [String: Any] = [
            "archive": object["archive"] as? String ?? "",
            "total": entries.count,
            "offset": offset,
            "entries": slice
        ]
        if end < entries.count { result["next_offset"] = end }
        if let data = try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys, .withoutEscapingSlashes]),
           let json = String(data: data, encoding: .utf8) { return json }
        return text
    }

    private static func mcpArchiveInfo(_ text: String) -> String {
        let object = mcpJSONDict(text)
        let entries = object["entries"] as? [[String: Any]] ?? []
        var result: [String: Any] = [
            "archive": object["archive"] as? String ?? "",
            "fileCount": object["fileCount"] as? Int ?? 0,
            "directoryCount": object["directoryCount"] as? Int ?? 0,
            "uncompressedSize": object["uncompressedSize"] as? UInt64 ?? 0,
            "encrypted": entries.contains { ($0["encrypted"] as? Bool) == true }
        ]
        if let format = object["format"] { result["format"] = format }
        if let data = try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys, .withoutEscapingSlashes]),
           let json = String(data: data, encoding: .utf8) { return json }
        return text
    }

    private static func mcpReadEntry(_ arguments: [String: Any]) async throws -> String {
        let path = try mcpString(arguments["path"], key: "path", required: true)!
        let entryPath = try mcpString(arguments["entry"], key: "entry", required: true)!
        let password = try mcpString(arguments["password"], key: "password")
        let maxBytes = min(4_194_304, max(1, (try? mcpInt(arguments["max_bytes"], key: "max_bytes")) ?? 262_144))
        let url = try JuanshuAutomationSupport.existingFileURL(path, label: "归档")
        let entries = try await JuanshuAutomationSupport.list(at: url, password: password, encoding: .auto)
        guard let entry = entries.first(where: { $0.path == entryPath || $0.enginePath == entryPath }) else {
            throw ArchiveError.unsupportedOperation("归档中没有匹配的条目：\(entryPath)")
        }
        guard !entry.isDirectory, !entry.isSymbolicLink else {
            throw ArchiveError.unsupportedOperation("该条目不是可直接读取的普通文件：\(entryPath)")
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("juanshu-mcp-read-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let target = directory.appendingPathComponent("payload")
        try await SevenZipEngine().extractEntry(
            entry, from: url, password: password, to: target, maximumSize: UInt64(maxBytes)
        )
        let data = try Data(contentsOf: target)
        let truncated = entry.size > UInt64(data.count)
        var result: [String: Any] = [
            "path": entry.path,
            "size": entry.size,
            "returnedBytes": data.count,
            "truncated": truncated
        ]
        if let text = String(data: data, encoding: .utf8) {
            result["encoding"] = "utf8"
            result["content"] = text
        } else {
            let previewCount = min(data.count, 2048)
            result["encoding"] = "hex"
            result["content"] = data.prefix(previewCount).map { String(format: "%02x", $0) }.joined()
        }
        guard let jsonData = try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys, .withoutEscapingSlashes]),
              let json = String(data: jsonData, encoding: .utf8) else {
            throw ArchiveError.unsupportedOperation("无法编码读取结果")
        }
        return json
    }
}
