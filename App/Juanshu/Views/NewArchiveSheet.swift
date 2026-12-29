import SwiftUI
import ArchiveCore
import UniformTypeIdentifiers

struct NewArchiveSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var format: ArchiveFormat = .zip
    @State private var tarFilter: StreamFilterKind? = nil
    @State private var selectedPresetID = "zip-recommended"
    @State private var compressionLevel = 6
    @State private var inputURLs: [URL] = []
    @State private var outputName = L("新建归档")
    @State private var separateArchives = false
    @State private var separateCollisionPolicy: SeparateCreationCollisionPolicy = .autoRename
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

    private var capabilities: FormatCapabilities? { format.capabilities }
    private var supportsPassword: Bool { capabilities?.supportsPassword == true }
    private var presets: [CompressionPreset] { CompressionPreset.presets(for: format) }
    private var effectiveExtension: String {
        format == .tar
            ? (tarFilter.map { "tar.\($0.fileExtension)" } ?? "tar")
            : format.fileExtension
    }
    private var filterRuleSet: ArchiveFilterRuleSet {
        ArchiveFilterRuleSet(rules: filterRules, excludeMetadata: excludeMetadata)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(L("新建归档")).font(.title2.bold())
                Spacer()
                if isInspecting { ProgressView().controlSize(.small) }
            }
            .padding(.horizontal, 24)
            .padding(.top, 22)
            .padding(.bottom, 14)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Picker(L("格式"), selection: $format) {
                        Text("ZIP").tag(ArchiveFormat.zip)
                        Text("TAR").tag(ArchiveFormat.tar)
                        Text("7z").tag(ArchiveFormat.sevenZip)
                        Text("GZIP").tag(ArchiveFormat.gzip)
                        Text("BZIP2").tag(ArchiveFormat.bzip2)
                        Text("XZ").tag(ArchiveFormat.xz)
                        Text("Zstandard").tag(ArchiveFormat.zstd)
                        Text("LZ4").tag(ArchiveFormat.lz4)
                        Text("Brotli").tag(ArchiveFormat.brotli)
                        Text("LZFSE").tag(ArchiveFormat.lzfse)
                    }
                    .pickerStyle(.menu)
                    .onChange(of: format) { _, newValue in
                        handleFormatChange(newValue)
                    }
                    if format == .tar {
                        Picker(L("TAR 压缩"), selection: $tarFilter) {
                            Text(L("不压缩")).tag(Optional<StreamFilterKind>.none)
                            ForEach(StreamFilterKind.allCases) { filter in
                                Text(filter.displayName).tag(Optional(filter))
                            }
                        }
                        .pickerStyle(.menu)
                    }

                    presetPicker

                    inputSection

                    if inputURLs.count > 1 {
                        VStack(alignment: .leading, spacing: 8) {
                            Toggle(L("每个选中项分别创建独立归档"), isOn: $separateArchives)
                            if separateArchives {
                                Picker(L("目标归档已存在时"), selection: $separateCollisionPolicy) {
                                    ForEach(SeparateCreationCollisionPolicy.allCases) { policy in
                                        Text(L(policy.displayName)).tag(policy)
                                    }
                                }
                                .pickerStyle(.menu)
                                Text(L("每个文件或文件夹各自生成一个归档；单项失败不会中断其余项目。"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    if !separateArchives {
                        TextField(L("归档名称"), text: $outputName)
                            .textFieldStyle(.roundedBorder)
                    }

                    if let capabilities {
                        optionsSection(capabilities)
                    }

                    encryptionSection
                    filterSection

                    Toggle(L("创建后测试完整性"), isOn: $testAfterCreation)

                    if let manifest {
                        LabeledContent(L("创建清单")) {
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
                        Label("\(format.displayName) " + L("只能压缩一个文件，不支持文件夹与密码。"), systemImage: "info.circle")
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
                Text(L("密码仅保留在本次会话内"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(L("取消")) { dismiss() }
                Button(action: create) {
                    if isCreating { ProgressView().controlSize(.small) }
                    else { Text(separateArchives ? L("选择目标文件夹并创建") : L("选择位置并创建")) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canCreate)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
        }
        .frame(width: 720, height: 700)
        .onChange(of: inputURLs) { _, urls in
            if urls.count <= 1 { separateArchives = false }
            inspectInputs()
        }
        .onChange(of: filterRules) { _, _ in inspectInputs() }
        .onChange(of: excludeMetadata) { _, _ in inspectInputs() }
    }

    private var presetPicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker(L("预设"), selection: $selectedPresetID) {
                ForEach(presets) { preset in
                    Text(L(preset.displayName)).tag(preset.id)
                }
                Text(L("自定义")).tag(CompressionPreset.custom.id)
            }
            if let preset = presets.first(where: { $0.id == selectedPresetID }) {
                Text(preset.detail).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var inputSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L("包含的文件")).font(.headline)
                Spacer()
                Button(L("选择…")) { inputURLs = FileDialogs.chooseInputs() }
            }
            if inputURLs.isEmpty {
                ContentUnavailableView(L("尚未选择文件"), systemImage: "folder.badge.plus", description: Text(L("文件或文件夹都可以")))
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

    /// 按格式能力渲染选项；只显示该格式真正支持的项。
    @ViewBuilder
    private func optionsSection(_ caps: FormatCapabilities) -> some View {
        if let range = caps.levelRange {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(L("压缩级别"))
                    Slider(value: Binding(get: { Double(compressionLevel) }, set: {
                        compressionLevel = Int($0)
                        selectedPresetID = CompressionPreset.custom.id
                    }), in: Double(range.lowerBound)...Double(range.upperBound), step: 1)
                    Text("\(compressionLevel)").monospacedDigit().frame(width: 24)
                }
                if let preset = presets.first(where: { $0.id == selectedPresetID }) {
                    Text(preset.detail).font(.caption).foregroundStyle(.secondary)
                }
            }
        }

        if caps.supportsSolid || caps.dictionaryOptions != nil || caps.supportsThreads || caps.supportsVolumes {
            DisclosureGroup(L("高级选项")) {
                VStack(alignment: .leading, spacing: 12) {
                    if caps.supportsSolid {
                        Toggle(L("固实压缩"), isOn: Binding(get: { solid }, set: {
                            solid = $0; selectedPresetID = CompressionPreset.custom.id
                        }))
                    }

                    if let sizes = caps.dictionaryOptions {
                        Picker(dictionaryLabel, selection: $dictionarySizeBytes) {
                            ForEach(sizes, id: \.self) { size in
                                Text(Self.byteLabel(size)).tag(size)
                            }
                        }
                        .onChange(of: dictionarySizeBytes) { _, _ in selectedPresetID = CompressionPreset.custom.id }
                    }

                    if caps.supportsThreads {
                        Picker(L("线程"), selection: $threadCount) {
                            Text(L("自动")).tag(0)
                            Text("1").tag(1)
                            Text("2").tag(2)
                            Text("4").tag(4)
                            Text("8").tag(8)
                        }
                        .onChange(of: threadCount) { _, _ in selectedPresetID = CompressionPreset.custom.id }
                    }

                    if caps.supportsVolumes {
                        Picker(L("分卷大小"), selection: $volumeSizeBytes) {
                            Text(L("不分卷")).tag(UInt64(0))
                            Text("64 MiB").tag(UInt64(64 * 1024 * 1024))
                            Text("256 MiB").tag(UInt64(256 * 1024 * 1024))
                            Text("1 GiB").tag(UInt64(1024 * 1024 * 1024))
                            Text("4 GiB").tag(UInt64(4 * 1024 * 1024 * 1024))
                        }
                        .onChange(of: volumeSizeBytes) { _, _ in selectedPresetID = CompressionPreset.custom.id }
                    }
                }
                .padding(.top, 8)
            }
        }
    }

    /// bzip2 的 -md 是块大小，其余是字典大小。
    private var dictionaryLabel: String {
        format == .bzip2 ? L("块大小") : L("字典大小")
    }

    private static func byteLabel(_ bytes: UInt64) -> String {
        if bytes >= 1024 * 1024 { return "\(bytes / (1024 * 1024)) MiB" }
        return "\(bytes / 1024) KiB"
    }

    private var encryptionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(L("使用密码加密"), isOn: $usePassword)
                .disabled(!supportsPassword)
            if usePassword && supportsPassword {
                SecureField(L("密码"), text: $password)
                    .textFieldStyle(.roundedBorder)
                if format == .sevenZip {
                    Toggle(L("同时加密文件名"), isOn: $encryptHeaders)
                }
            } else if !supportsPassword {
                Text(format == .tar ? L("TAR 不提供加密。") : "\(format.displayName) " + L("不支持加密；需要加密请改用 ZIP 或 7z。"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var filterSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(L("自动排除 macOS / Windows 元数据与隐私文件"), isOn: $excludeMetadata)
            Text(L("包括 .DS_Store、._*、__MACOSX、Thumbs.db、desktop.ini、.Trashes 等。"))
                .font(.caption)
                .foregroundStyle(.secondary)

            ForEach(filterRules) { rule in
                HStack(spacing: 8) {
                    Picker(L("规则"), selection: Binding(get: {
                        filterRules.firstIndex(where: { $0.id == rule.id }).map { filterRules[$0].kind } ?? rule.kind
                    }, set: { newKind in
                        guard let index = filterRules.firstIndex(where: { $0.id == rule.id }) else { return }
                        filterRules[index].kind = newKind
                    })) {
                        ForEach(ArchiveFilterRule.Kind.allCases) { kind in
                            Text(L(kind.displayName)).tag(kind)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 130)

                    TextField(rule.kind.usesSize ? L("字节，如 10485760 或 10 MiB") : rule.kind.usesDate ? "YYYY-MM-DD" : L("匹配内容"), text: Binding(get: {
                        filterRules.first(where: { $0.id == rule.id })?.value ?? rule.value
                    }, set: { newValue in
                        guard let index = filterRules.firstIndex(where: { $0.id == rule.id }) else { return }
                        filterRules[index].value = newValue
                    }))
                    .textFieldStyle(.roundedBorder)

                    Toggle(L("启用"), isOn: Binding(get: {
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
                    .accessibilityLabel(L("删除过滤规则"))
                }
            }

            Menu(L("添加排除规则")) {
                ForEach(ArchiveFilterRule.Kind.allCases) { kind in
                    Button(L(kind.displayName)) {
                        filterRules.append(ArchiveFilterRule(kind: kind))
                    }
                }
            }
        }
    }

    private var canCreate: Bool {
        guard !isCreating, !inputURLs.isEmpty,
              !usePassword || !password.isEmpty else { return false }
        if separateArchives && inputURLs.count > 1 { return true }
        guard !outputName.trimmingCharacters(in: .whitespaces).isEmpty,
              let manifest else { return false }
        if format.isSingleStream {
            return manifest.includedFileCount == 1 && manifest.included.allSatisfy { !$0.isDirectory }
        }
        return manifest.includedFileCount > 0
    }

    /// 切换格式时重置不兼容的选项并套用推荐预设。
    /// 单独成方法，避免 SwiftUI 视图构建器里的闭包过复杂导致类型检查超时。
    private func handleFormatChange(_ newValue: ArchiveFormat) {
        if newValue.capabilities?.supportsPassword != true {
            usePassword = false
            password = ""
        }
        if newValue != .sevenZip { encryptHeaders = false }
        let newPresets = CompressionPreset.presets(for: newValue)
        let recommended = newPresets.first { $0.id.hasSuffix("recommended") } ?? newPresets.first
        if let recommended { apply(recommended) }
    }

    private func apply(_ preset: CompressionPreset) {
        selectedPresetID = preset.id
        guard let caps = capabilities else { return }
        if let range = caps.levelRange {
            compressionLevel = min(range.upperBound, max(range.lowerBound, preset.compressionLevel))
        }
        solid = caps.supportsSolid ? preset.solid : false
        if let sizes = caps.dictionaryOptions {
            let preferred = preset.dictionarySizeBytes == 0 ? 16 * 1024 * 1024 : preset.dictionarySizeBytes
            dictionarySizeBytes = sizes.contains(preferred) ? preferred : sizes[sizes.count / 2]
        }
        threadCount = caps.supportsThreads ? preset.threadCount : 0
        volumeSizeBytes = caps.supportsVolumes ? preset.volumeSizeBytes : 0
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
                if result == nil { errorMessage = L("无法读取所选文件，请检查权限或文件类型。") }
            }
        }
    }

    private func create() {
        guard let caps = capabilities else { return }
        isCreating = true
        errorMessage = nil
        // 按能力表裁剪：界面隐藏的项不写入选项，避免历史默认值（如 16 MiB 字典）落到 bzip2。
        let level = format == .tar && tarFilter != nil
            ? min(9, max(0, compressionLevel))
            : (caps.levelRange.map { min($0.upperBound, max($0.lowerBound, compressionLevel)) } ?? 0)
        let options = ArchiveCreationOptions(
            compressionLevel: level,
            password: caps.supportsPassword && usePassword ? password : nil,
            encryptHeaders: caps.supportsHeaderEncryption && encryptHeaders,
            solid: caps.supportsSolid && solid,
            dictionarySizeBytes: caps.dictionaryOptions?.contains(dictionarySizeBytes) == true ? dictionarySizeBytes : 0,
            threadCount: caps.supportsThreads ? threadCount : 0,
            volumeSizeBytes: caps.supportsVolumes ? volumeSizeBytes : 0,
            filters: filterRuleSet,
            testAfterCreation: testAfterCreation
        )
        if separateArchives {
            guard let directory = FileDialogs.chooseDestinationDirectory(title: L("选择分别压缩的目标文件夹")) else {
                isCreating = false
                return
            }
            model.enqueueSeparateCreation(
                format: format,
                inputURLs: inputURLs,
                destinationDirectory: directory,
                collisionPolicy: separateCollisionPolicy,
                options: options
            )
            dismiss()
            return
        }
        guard let outputURL = FileDialogs.chooseOutput(defaultName: outputName, fileExtension: effectiveExtension) else {
            isCreating = false
            return
        }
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
