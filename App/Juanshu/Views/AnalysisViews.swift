import AppKit
import SwiftUI
import ArchiveCore
import ArchiveEngine

struct GrepSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var pattern = ""
    @State private var isRegularExpression = false
    @State private var isCaseSensitive = false
    @FocusState private var isPatternFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("归档内搜索")).font(.title2.bold())
            HStack(spacing: 8) {
                TextField(L("关键词或正则表达式"), text: $pattern)
                    .textFieldStyle(.roundedBorder)
                    .focused($isPatternFocused)
                    .onSubmit { run() }
                Button(L("搜索")) { run() }
                    .buttonStyle(.borderedProminent)
                    .disabled(pattern.trimmingCharacters(in: .whitespaces).isEmpty || model.activeOperation != nil)
            }
            HStack(spacing: 16) {
                Toggle(L("正则表达式"), isOn: $isRegularExpression)
                Toggle(L("区分大小写"), isOn: $isCaseSensitive)
                Spacer()
                if let result = model.grepResult {
                    Text("\(result.matches.count) 处匹配 · 扫描 \(result.scannedEntries) 个文件\(result.truncated ? L(" · 已截断") : "")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Divider()
            if let result = model.grepResult {
                if result.matches.isEmpty {
                    ContentUnavailableView(L("没有匹配"), systemImage: "magnifyingglass", description: Text(L("换个关键词或调整搜索选项")))
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(result.matches, id: \.self) { match in
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(match.entryPath)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                        Text("第 \(match.lineNumber) 行")
                                            .font(.caption2)
                                            .foregroundStyle(.tertiary)
                                    }
                                    Text(match.line)
                                        .font(.caption.monospaced())
                                        .textSelection(.enabled)
                                        .lineLimit(3)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                Divider()
                            }
                        }
                    }
                    .frame(minHeight: 240, maxHeight: 400)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                }
            } else {
                Spacer()
                Text(L("逐条流式扫描归档内的文本文件，不解压整包。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            HStack {
                Spacer()
                Button(L("完成")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 680)
        .onAppear { isPatternFocused = true }
    }

    private func run() {
        guard !pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        model.enqueueGrep(
            pattern: pattern,
            isRegularExpression: isRegularExpression,
            isCaseSensitive: isCaseSensitive
        )
    }
}

struct EntryDigestSheet: View {
    let digests: [ArchiveEntryDigest]?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("条目哈希清单")).font(.title2.bold())
            if let digests {
                Text("\(digests.count) 个文件")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(digests, id: \.path) { item in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(item.path).font(.caption.weight(.semibold)).lineLimit(1)
                                    Spacer()
                                    Text(ByteCountFormatter.string(fromByteCount: Int64(clamping: item.size), countStyle: .file))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                HStack(spacing: 12) {
                                    if let crc = item.crc32 {
                                        Text("CRC32 \(crc.uppercased())")
                                            .font(.caption2.monospaced())
                                            .foregroundStyle(.secondary)
                                    }
                                    if let sha = item.sha256 {
                                        Text("SHA-256 \(sha.uppercased())")
                                            .font(.caption2.monospaced())
                                            .foregroundStyle(.tertiary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            Divider()
                        }
                    }
                }
                .frame(minHeight: 240, maxHeight: 440)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            } else {
                ProgressView(L("正在计算条目哈希…"))
                    .frame(maxWidth: .infinity, minHeight: 220)
            }
            HStack {
                Spacer()
                Button(L("完成")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 680)
    }
}

struct DiffPasswordPromptView: View {
    @EnvironmentObject private var model: AppModel
    @State private var password = ""
    @FocusState private var isFocused: Bool

    private var sessionCandidates: [SecurePassword] {
        guard let url = model.pendingDiffURL else { return [] }
        return model.passwordStore.candidates(for: url)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Image(systemName: "lock.shield")
                .font(.system(size: 36))
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 6) {
                Text(L("右侧归档需要密码"))
                    .font(.title2.bold())
                Text(model.pendingDiffURL?.lastPathComponent ?? "")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                Menu {
                    ForEach(Array(sessionCandidates.enumerated()), id: \.offset) { index, candidate in
                        Button("\(L("会话密码")) \(index + 1)") {
                            password = candidate.reveal()
                            isFocused = true
                        }
                    }
                } label: {
                    Label(L("从会话密码中选择"), systemImage: "key")
                }
                .disabled(sessionCandidates.isEmpty)
                Text(sessionCandidates.isEmpty
                     ? L("本次会话没有记住的密码")
                     : L("点选可回填，仍可编辑"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            SecureField(L("密码"), text: $password)
                .textFieldStyle(.roundedBorder)
                .focused($isFocused)
                .onSubmit { submit() }
            if let error = model.diffPasswordError {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.red)
            }
            Text(L("密码仅保留在本次会话内，不会写入磁盘或日志。"))
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(L("取消")) {
                    clearField()
                    model.cancelDiffPasswordPrompt()
                }
                Button(L("比较")) { submit() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(password.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 420)
        .onAppear { isFocused = true }
        .onDisappear { clearField() }
    }

    private func submit() {
        guard !password.isEmpty else { return }
        let entered = password
        clearField()
        model.retryDiffPassword(entered)
    }

    private func clearField() {
        withExtendedLifetime(SecurePassword(password)) { secret in
            secret.zeroize()
        }
        password = ""
    }
}

struct DiffSheet: View {
    let result: ArchiveDiffResult?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("归档差异")).font(.title2.bold())
            if let result {
                HStack(spacing: 14) {
                    Label("新增 \(result.addedCount)", systemImage: "plus.circle").foregroundStyle(.green)
                    Label("删除 \(result.removedCount)", systemImage: "minus.circle").foregroundStyle(.red)
                    Label("修改 \(result.modifiedCount)", systemImage: "pencil.circle").foregroundStyle(.orange)
                    Label("未变 \(result.unchangedCount)", systemImage: "equal.circle").foregroundStyle(.secondary)
                }
                .font(.caption)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(result.entries, id: \.path) { item in
                            HStack(spacing: 8) {
                                Text(Self.symbol(for: item.change))
                                    .font(.caption.monospaced())
                                    .foregroundStyle(Self.color(for: item.change))
                                    .frame(width: 16)
                                Text(item.path).font(.caption).lineLimit(1)
                                Spacer()
                                Text("\(Self.bytes(item.leftSize)) → \(Self.bytes(item.rightSize))")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            Divider()
                        }
                    }
                }
                .frame(minHeight: 220, maxHeight: 420)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            } else {
                ProgressView(L("正在比较两个归档…"))
                    .frame(maxWidth: .infinity, minHeight: 220)
            }
            HStack {
                Spacer()
                Button(L("完成")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 640)
    }

    private static func symbol(for change: ArchiveDiffEntry.Change) -> String {
        switch change {
        case .added: "+"
        case .removed: "-"
        case .modified: "~"
        case .unchanged: " "
        }
    }

    private static func color(for change: ArchiveDiffEntry.Change) -> Color {
        switch change {
        case .added: .green
        case .removed: .red
        case .modified: .orange
        case .unchanged: .secondary
        }
    }

    private static func bytes(_ value: UInt64?) -> String {
        guard let value else { return "—" }
        return ByteCountFormatter.string(fromByteCount: Int64(clamping: value), countStyle: .file)
    }
}

struct ConvertSheet: View {
    let sourceURL: URL
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var format: ArchiveFormat = .sevenZip
    @State private var outputURL: URL?

    private let formats: [ArchiveFormat] = [.zip, .sevenZip, .tar, .gzip, .bzip2, .xz]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L("转换归档格式")).font(.title2.bold())
            Text("将“\(sourceURL.lastPathComponent)”的内容解压到临时目录后按目标格式重新创建。")
                .font(.caption)
                .foregroundStyle(.secondary)
            LabeledContent(L("目标格式")) {
                Picker(L("目标格式"), selection: $format) {
                    ForEach(formats) { Text(L($0.displayName)).tag($0) }
                }
                .labelsHidden()
                .frame(width: 140)
            }
            LabeledContent(L("输出位置")) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(defaultOutput.path)
                        .font(.caption.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    Button(L("选择…")) {
                        if let url = FileDialogs.chooseOutput(
                            defaultName: defaultOutput.lastPathComponent,
                            fileExtension: format.fileExtension
                        ) {
                            outputURL = url
                        }
                    }
                    .font(.caption)
                }
            }
            HStack {
                Spacer()
                Button(L("取消")) { dismiss() }
                Button(L("转换")) {
                    let target = outputURL ?? defaultOutput
                    dismiss()
                    model.enqueueConversion(to: format, outputURL: target)
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.activeOperation != nil)
            }
        }
        .padding(20)
        .frame(width: 500)
        .onChange(of: format) { _, _ in outputURL = nil }
    }

    private var defaultOutput: URL {
        sourceURL.deletingPathExtension().appendingPathExtension(format.fileExtension)
    }
}
