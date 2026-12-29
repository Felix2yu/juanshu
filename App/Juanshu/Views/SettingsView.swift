import SwiftUI
import AppKit
import ArchiveCore

struct SettingsView: View {
    @ObservedObject private var settings: AppSettings
    @StateObject private var handlerService = ArchiveDefaultHandlerService()
    @State private var associationMessage: String?
    @State private var associationFailed = false
    @State private var isAssociating = false
    private let onShowFinderGuide: () -> Void
    private let onClearPasswords: () -> Void
    private let sessionPasswordCount: Int
    @Environment(\.dismiss) private var dismiss

    init(
        settings: AppSettings,
        sessionPasswordCount: Int = 0,
        onShowFinderGuide: @escaping () -> Void,
        onClearPasswords: @escaping () -> Void = {}
    ) {
        self._settings = ObservedObject(wrappedValue: settings)
        self.sessionPasswordCount = sessionPasswordCount
        self.onShowFinderGuide = onShowFinderGuide
        self.onClearPasswords = onClearPasswords
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L("设置"))
                .font(.title2.bold())

            Form {
                Section(L("通用")) {
                    LabeledContent(L("外观")) {
                    Menu {
                        Picker(L("外观"), selection: $settings.appearance) {
                            ForEach(AppSettings.Appearance.allCases) { appearance in
                                Text(L(appearance.displayName)).tag(appearance)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.inline)
                    } label: {
                        settingsMenuLabel {
                            Text(L(settings.appearance.displayName))
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }

                LabeledContent(L("界面语言")) {
                    Menu {
                        Picker(L("界面语言"), selection: $settings.language) {
                            ForEach(AppLanguage.allCases) { language in
                                Text(L(language.displayName)).tag(language)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.inline)
                    } label: {
                        settingsMenuLabel {
                            Text(L(settings.language.displayName))
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
                }

                Section(L("新建归档")) {
                LabeledContent(L("默认归档格式")) {
                    Menu {
                        Picker(L("默认归档格式"), selection: $settings.defaultFormat) {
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
                        .labelsHidden()
                        .pickerStyle(.inline)
                    } label: {
                        settingsMenuLabel {
                            Text(L(settings.defaultFormat.displayName))
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }

                LabeledContent(L("默认压缩级别")) {
                    Menu {
                        Picker(L("默认压缩级别"), selection: $settings.compressionLevel) {
                            ForEach(0...9, id: \.self) { level in
                                Text("\(level)").tag(level)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.inline)
                    } label: {
                        settingsMenuLabel {
                            Text(settings.defaultFormat == .tar ? L("不适用") : "\(settings.compressionLevel)")
                                .monospacedDigit()
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .disabled(settings.defaultFormat == .tar)
                }

                if let caps = settings.defaultFormat.capabilities {
                    Text(Self.capabilitySummary(caps))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                }

                Section(L("解压与输出")) {
                LabeledContent(L("默认输出位置")) {
                    Menu {
                        Picker(L("默认输出位置"), selection: $settings.defaultDestination) {
                            ForEach(AppSettings.DefaultDestination.allCases) { destination in
                                Text(L(destination.displayName)).tag(destination)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.inline)
                    } label: {
                        settingsMenuLabel {
                            Text(L(settings.defaultDestination.displayName))
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
                if settings.defaultDestination == .custom {
                    HStack {
                        Text(settings.customDestination?.path ?? L("尚未选择文件夹"))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(.secondary)
                        Button(L("选择…")) {
                            if let url = FileDialogs.chooseDestinationDirectory() {
                                settings.customDestination = url
                            }
                        }
                    }
                }

                LabeledContent(L("文件名编码")) {
                    Menu {
                        Picker(L("文件名编码"), selection: $settings.filenameEncoding) {
                            ForEach(ArchiveFilenameEncoding.allCases) { encoding in
                                Text(L(encoding.displayName)).tag(encoding)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.inline)
                    } label: {
                        settingsMenuLabel {
                            Text(L(settings.filenameEncoding.displayName))
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
                }

                Section(L("预览")) {
                LabeledContent(L("单文件预览上限")) {
                    Menu {
                        Picker(L("单文件预览上限"), selection: $settings.maximumPreviewSize) {
                            Text("64 MiB").tag(64)
                            Text("128 MiB").tag(128)
                            Text("256 MiB").tag(256)
                        }
                        .labelsHidden()
                        .pickerStyle(.inline)
                    } label: {
                        settingsMenuLabel {
                            Text("\(settings.maximumPreviewSize) MiB")
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }

                }

                Section(L("完成与通知")) {
                    Toggle(L("解压完成后在 Finder 中显示"), isOn: $settings.revealAfterExtraction)
                    Toggle(L("任务完成或失败时发送桌面通知"), isOn: $settings.desktopNotifications)
                }

                Section(L("会话密码")) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 10) {
                            Text(sessionPasswordCount == 0
                                 ? L("已记住") + " 0"
                                 : L("已记住") + " \(sessionPasswordCount)")
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button(L("清空会话密码")) { onClearPasswords() }
                                .disabled(sessionPasswordCount == 0)
                        }
                        Text(L("本次会话记住的密码仅保存在内存中，退出应用即清零。"))
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 4)
                }

                Section(L("Finder 打开方式")) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(L("一键将 21 种归档格式的默认打开方式设为卷舒：ZIP、TAR、Gzip/Bzip2/XZ/Zstandard 及其复合 tar，以及 7z、RAR、LZMA、CAB、LZH、ISO、DMG、XAR、WIM、CPIO、Z。"))
                            .foregroundStyle(.secondary)

                        HStack(spacing: 12) {
                            Button(isAssociating ? L("正在设置…") : L("一键设为卷舒打开"), action: setAsDefaultHandler)
                                .buttonStyle(.borderedProminent)
                                .disabled(isAssociating)
                            if handlerService.allAssociated {
                                Label(L("已关联全部格式"), systemImage: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                            }
                        }

                        Text(L("覆盖扩展名：zip、tar、gz、tgz、bz2、tbz2、xz、txz、zst、tzst、lzma、7z、rar、cab、lzh、iso、dmg、xar、wim、cpio、Z"))
                            .font(.caption)
                            .foregroundStyle(.tertiary)

                        if let associationMessage {
                            Label(associationMessage, systemImage: associationFailed ? "exclamationmark.triangle" : "checkmark.circle")
                                .font(.callout)
                                .foregroundStyle(associationFailed ? Color.red : Color.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .formStyle(.grouped)
            .onAppear { handlerService.refreshStatus() }

            HStack {
                Button(L("查看 Finder 打开方式引导")) {
                    dismiss()
                    onShowFinderGuide()
                }
                Spacer()
                Button(L("完成")) { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 560)
    }

    private func settingsMenuLabel<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 8) {
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.up.chevron.down")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 8)
        .frame(width: 144, height: 26)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
        .overlay {
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
        }
        .contentShape(Rectangle())
    }

    private func setAsDefaultHandler() {
        isAssociating = true
        associationMessage = nil
        Task {
            do {
                try await handlerService.setAsDefault()
                associationFailed = false
                let report = handlerService.lastReport
                let changed = report?.changed.count ?? 0
                let already = report?.alreadyApplied.count ?? 0
                if changed == 0 && already > 0 {
                    associationMessage = L("全部支持的归档格式此前已关联为卷舒打开。")
                } else if already > 0 {
                    associationMessage = String(format: L("已将 %d 种格式设为默认用卷舒打开，另有 %d 种此前已关联。"), changed, already)
                } else {
                    associationMessage = L("已将全部支持的归档格式设为默认用卷舒打开。")
                }
            } catch {
                associationFailed = true
                associationMessage = error.localizedDescription
            }
            isAssociating = false
        }
    }

    private static func capabilitySummary(_ caps: FormatCapabilities) -> String {
        var parts: [String] = []
        if caps.requiresSingleFile { parts.append(L("仅单个文件")) }
        if caps.supportsPassword { parts.append(L("支持加密")) }
        if caps.supportsSolid { parts.append(L("固实压缩")) }
        if caps.dictionaryOptions != nil { parts.append(caps.format == .bzip2 ? L("可调块大小") : L("可调字典")) }
        if caps.supportsVolumes { parts.append(L("支持分卷")) }
        return parts.isEmpty ? L("纯打包，不压缩") : parts.joined(separator: " · ")
    }
}

struct FinderGuideView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Text(L("让 Finder 双击直接打开卷舒"))
                    .font(.title2.bold())
                Text(L("这只更改你自己的“打开方式”偏好，卷舒不会静默修改系统设置。"))
                    .foregroundStyle(.secondary)
            }

            guideStep(1, L("在 Finder 中右键任意 ZIP、TAR、7z 或 RAR 文件，选择“显示简介”。"))
            guideStep(2, L("展开“打开方式”，从列表中选择“卷舒”。"))
            guideStep(3, L("点击“全部更改”。以后同类文件双击时会先进入卷舒预览，不会自动解压。"))

            Text(L("随时可以在文件的“显示简介”中改回其他应用。"))
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack {
                Spacer()
                Button(L("以后再说")) { model.completeFinderGuide() }
                Button(L("知道了")) { model.completeFinderGuide() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 520)
    }

    private func guideStep(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(number)")
                .font(.callout.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(Color.accentColor, in: Circle())
            Text(text)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

}
