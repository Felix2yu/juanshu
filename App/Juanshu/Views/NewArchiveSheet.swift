import SwiftUI
import ArchiveCore
import UniformTypeIdentifiers

struct NewArchiveSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var format: ArchiveFormat = .zip
    @State private var selectedPresetID = "zip-recommended"
    @State private var compressionLevel = 6
    @State private var inputURLs: [URL] = []
    @State private var outputName = "新建归档"
    @State private var usePassword = false
    @State private var password = ""
    @State private var encryptHeaders = true
    @State private var solid = true
    @State private var dictionarySizeBytes: UInt64 = 16 * 1024 * 1024
    @State private var threadCount = 0
    @State private var volumeSizeBytes: UInt64 = 0
    @State private var excludeMetadata = true
    @State private var filterRules: [ArchiveFilterRule] = []
    @State private var testAfterCreation = true
    @State private var manifest: ArchiveCreationManifest?
    @State private var isInspecting = false
    @State private var isCreating = false
    @State private var errorMessage: String?
    @State private var inspectionGeneration = UUID()
    @State private var inspectionTask: Task<Void, Never>?

    init(model: AppModel, inputURLs: [URL] = []) {
        _inputURLs = State(initialValue: inputURLs)
        _format = State(initialValue: model.settings.defaultFormat)
        _compressionLevel = State(initialValue: model.settings.compressionLevel)
        _selectedPresetID = State(initialValue: CompressionPreset.presets(for: model.settings.defaultFormat).first { $0.compressionLevel == model.settings.compressionLevel }?.id ?? "custom")
    }

    private var supportsPassword: Bool { format == .zip || format == .sevenZip }
    private var supportsAdvanced: Bool { format == .sevenZip }
    private var presets: [CompressionPreset] { CompressionPreset.presets(for: format) }
    private var filterRuleSet: ArchiveFilterRuleSet {
        ArchiveFilterRuleSet(rules: filterRules, excludeMetadata: excludeMetadata)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("新建归档").font(.title2.bold())
                Spacer()
                if isInspecting { ProgressView().controlSize(.small) }
            }
            .padding(.horizontal, 24)
            .padding(.top, 22)
            .padding(.bottom, 14)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Picker("格式", selection: $format) {
                        Text("ZIP").tag(ArchiveFormat.zip)
                        Text("TAR").tag(ArchiveFormat.tar)
                        Text("7z").tag(ArchiveFormat.sevenZip)
                        Text("GZIP").tag(ArchiveFormat.gzip)
                        Text("BZIP2").tag(ArchiveFormat.bzip2)
                        Text("XZ").tag(ArchiveFormat.xz)
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: format) { _, newValue in
                        let newSupportsPassword = newValue == .zip || newValue == .sevenZip
                        if !newSupportsPassword {
                            usePassword = false
                            password = ""
                        }
                        let recommended = CompressionPreset.presets(for: newValue).first { $0.id.hasSuffix("recommended") }
                            ?? CompressionPreset.presets(for: newValue).first
                        if let recommended { apply(recommended) }
                    }

                    presetPicker

                    inputSection

                    TextField("归档名称", text: $outputName)
                        .textFieldStyle(.roundedBorder)

                    if format != .tar {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("压缩级别")
                                Slider(value: Binding(get: { Double(compressionLevel) }, set: {
                                    compressionLevel = Int($0)
                                    selectedPresetID = CompressionPreset.custom.id
                                }), in: 0...9, step: 1)
                                Text("\(compressionLevel)").monospacedDigit().frame(width: 24)
                            }
                            if let preset = presets.first(where: { $0.id == selectedPresetID }) {
                                Text(preset.detail).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }

                    if supportsAdvanced { advancedSection }

                    encryptionSection
                    filterSection

                    Toggle("创建后测试完整性", isOn: $testAfterCreation)

                    if let manifest {
                        LabeledContent("创建清单") {
                            VStack(alignment: .trailing, spacing: 2) {
                                Text("包含 \(manifest.includedFileCount) 个文件 · \(ByteCountFormatter.string(fromByteCount: Int64(manifest.includedBytes), countStyle: .file))")
                                if manifest.excludedFileCount > 0 {
                                    Text("已排除 \(manifest.excludedFileCount) 个文件 · \(ByteCountFormatter.string(fromByteCount: Int64(manifest.excludedBytes), countStyle: .file))")
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }

                    if format.isSingleStream {
                        Label("\(format.displayName) 只能压缩一个文件，不支持文件夹与密码。", systemImage: "info.circle")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if let errorMessage {
                        Label(errorMessage, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                            .font(.callout)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 20)
            }

            Divider()
            HStack {
                Text("密码仅保留在本次会话内")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("取消") { dismiss() }
                Button(action: create) {
                    if isCreating { ProgressView().controlSize(.small) }
                    else { Text("选择位置并创建") }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canCreate)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
        }
        .frame(width: 720, height: 700)
        .onChange(of: inputURLs) { _, _ in inspectInputs() }
        .onChange(of: filterRules) { _, _ in inspectInputs() }
        .onChange(of: excludeMetadata) { _, _ in inspectInputs() }
    }

    private var presetPicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("预设", selection: $selectedPresetID) {
                ForEach(presets) { preset in
                    Text(preset.displayName).tag(preset.id)
                }
                Text("自定义").tag(CompressionPreset.custom.id)
            }
            if let preset = presets.first(where: { $0.id == selectedPresetID }) {
                Text(preset.detail).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var inputSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("包含的文件").font(.headline)
                Spacer()
                Button("选择…") { inputURLs = FileDialogs.chooseInputs() }
            }
            if inputURLs.isEmpty {
                ContentUnavailableView("尚未选择文件", systemImage: "folder.badge.plus", description: Text("文件或文件夹都可以"))
                    .frame(height: 96)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(inputURLs, id: \.self) { url in
                            HStack {
                                Image(systemName: "doc")
                                Text(url.lastPathComponent).lineLimit(1)
                                Spacer()
                                Text(url.deletingLastPathComponent().path)
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .padding(8)
                }
                .frame(maxHeight: 120)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    private var advancedSection: some View {
        DisclosureGroup("高级 7z 选项") {
            VStack(alignment: .leading, spacing: 12) {
                Toggle("固实压缩", isOn: Binding(get: { solid }, set: { solid = $0; selectedPresetID = CompressionPreset.custom.id }))

                Picker("字典大小", selection: $dictionarySizeBytes) {
                    Text("64 KiB").tag(UInt64(64 * 1024))
                    Text("1 MiB").tag(UInt64(1024 * 1024))
                    Text("4 MiB").tag(UInt64(4 * 1024 * 1024))
                    Text("16 MiB").tag(UInt64(16 * 1024 * 1024))
                    Text("32 MiB").tag(UInt64(32 * 1024 * 1024))
                    Text("64 MiB").tag(UInt64(64 * 1024 * 1024))
                }
                .onChange(of: dictionarySizeBytes) { _, _ in selectedPresetID = CompressionPreset.custom.id }

                Picker("线程", selection: $threadCount) {
                    Text("自动").tag(0)
                    Text("1").tag(1)
                    Text("2").tag(2)
                    Text("4").tag(4)
                    Text("8").tag(8)
                }
                .onChange(of: threadCount) { _, _ in selectedPresetID = CompressionPreset.custom.id }

                Picker("分卷大小", selection: $volumeSizeBytes) {
                    Text("不分卷").tag(UInt64(0))
                    Text("64 MiB").tag(UInt64(64 * 1024 * 1024))
                    Text("256 MiB").tag(UInt64(256 * 1024 * 1024))
                    Text("1 GiB").tag(UInt64(1024 * 1024 * 1024))
                    Text("4 GiB").tag(UInt64(4 * 1024 * 1024 * 1024))
                }
                .onChange(of: volumeSizeBytes) { _, _ in selectedPresetID = CompressionPreset.custom.id }
            }
            .padding(.top, 8)
        }
    }

    private var encryptionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("使用密码加密", isOn: $usePassword)
                .disabled(!supportsPassword)
            if usePassword && supportsPassword {
                SecureField("密码", text: $password)
                    .textFieldStyle(.roundedBorder)
                if format == .sevenZip {
                    Toggle("同时加密文件名", isOn: $encryptHeaders)
                }
            } else if !supportsPassword {
                Text(format == .tar ? "TAR 不提供加密。" : "\(format.displayName) 不支持加密；需要加密请改用 ZIP 或 7z。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var filterSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("自动排除 macOS / Windows 元数据与隐私文件", isOn: $excludeMetadata)
            Text("包括 .DS_Store、._*、__MACOSX、Thumbs.db、desktop.ini、.Trashes 等。")
                .font(.caption)
                .foregroundStyle(.secondary)

            ForEach(filterRules) { rule in
                HStack(spacing: 8) {
                    Picker("规则", selection: Binding(get: {
                        filterRules.firstIndex(where: { $0.id == rule.id }).map { filterRules[$0].kind } ?? rule.kind
                    }, set: { newKind in
                        guard let index = filterRules.firstIndex(where: { $0.id == rule.id }) else { return }
                        filterRules[index].kind = newKind
                    })) {
                        ForEach(ArchiveFilterRule.Kind.allCases) { kind in
                            Text(kind.displayName).tag(kind)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 130)

                    TextField(rule.kind.usesSize ? "字节，如 10485760 或 10 MiB" : rule.kind.usesDate ? "YYYY-MM-DD" : "匹配内容", text: Binding(get: {
                        filterRules.first(where: { $0.id == rule.id })?.value ?? rule.value
                    }, set: { newValue in
                        guard let index = filterRules.firstIndex(where: { $0.id == rule.id }) else { return }
                        filterRules[index].value = newValue
                    }))
                    .textFieldStyle(.roundedBorder)

                    Toggle("启用", isOn: Binding(get: {
                        filterRules.first(where: { $0.id == rule.id })?.isEnabled ?? rule.isEnabled
                    }, set: { newValue in
                        guard let index = filterRules.firstIndex(where: { $0.id == rule.id }) else { return }
                        filterRules[index].isEnabled = newValue
                    }))
                    .toggleStyle(.checkbox)
                    .labelsHidden()

                    Button { filterRules.removeAll { $0.id == rule.id } } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("删除过滤规则")
                }
            }

            Menu("添加排除规则") {
                ForEach(ArchiveFilterRule.Kind.allCases) { kind in
                    Button(kind.displayName) {
                        filterRules.append(ArchiveFilterRule(kind: kind))
                    }
                }
            }
        }
    }

    private var canCreate: Bool {
        guard !isCreating, !inputURLs.isEmpty,
              !outputName.trimmingCharacters(in: .whitespaces).isEmpty,
              !usePassword || !password.isEmpty,
              let manifest else { return false }
        if format.isSingleStream {
            return manifest.includedFileCount == 1 && manifest.included.allSatisfy { !$0.isDirectory }
        }
        return manifest.includedFileCount > 0
    }

    private func apply(_ preset: CompressionPreset) {
        selectedPresetID = preset.id
        compressionLevel = preset.compressionLevel
        solid = preset.solid
        dictionarySizeBytes = preset.dictionarySizeBytes == 0 ? 16 * 1024 * 1024 : preset.dictionarySizeBytes
        threadCount = preset.threadCount
        volumeSizeBytes = preset.volumeSizeBytes
    }

    private func inspectInputs() {
        inspectionTask?.cancel()
        inspectionGeneration = UUID()
        let generation = inspectionGeneration
        guard !inputURLs.isEmpty else {
            manifest = nil
            isInspecting = false
            return
        }
        isInspecting = true
        let urls = inputURLs
        let rules = filterRuleSet
        // 目录枚举包含大量 stat/opendir，Task {} 会继承 @MainActor 导致输入卡顿；
        // 用 detached 真正放到后台，并加防抖避免逐字输入时反复全量枚举。
        inspectionTask = Task.detached {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            let result = try? ArchiveCreationEnumerator.enumerate(inputURLs: urls, rules: rules)
            await MainActor.run {
                guard generation == inspectionGeneration else { return }
                manifest = result
                isInspecting = false
                if result == nil { errorMessage = "无法读取所选文件，请检查权限或文件类型。" }
            }
        }
    }

    private func create() {
        guard let outputURL = FileDialogs.chooseOutput(defaultName: outputName, fileExtension: format.fileExtension) else { return }
        isCreating = true
        errorMessage = nil
        let options = ArchiveCreationOptions(
            compressionLevel: compressionLevel,
            password: usePassword ? password : nil,
            encryptHeaders: encryptHeaders,
            solid: solid,
            dictionarySizeBytes: dictionarySizeBytes,
            threadCount: threadCount,
            volumeSizeBytes: volumeSizeBytes,
            filters: filterRuleSet,
            testAfterCreation: testAfterCreation
        )
        model.enqueueCreation(
            format: format,
            inputURLs: inputURLs,
            outputURL: outputURL,
            options: options,
            openAfterCreation: true
        )
        dismiss()
    }
}
