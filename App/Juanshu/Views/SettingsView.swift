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
    @Environment(\.dismiss) private var dismiss

    init(settings: AppSettings, onShowFinderGuide: @escaping () -> Void) {
        self._settings = ObservedObject(wrappedValue: settings)
        self.onShowFinderGuide = onShowFinderGuide
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("设置")
                .font(.title2.bold())

            Form {
                LabeledContent("默认归档格式") {
                    Menu {
                        Picker("默认归档格式", selection: $settings.defaultFormat) {
                            Text("ZIP").tag(ArchiveFormat.zip)
                            Text("TAR").tag(ArchiveFormat.tar)
                            Text("7z").tag(ArchiveFormat.sevenZip)
                            Text("GZIP").tag(ArchiveFormat.gzip)
                            Text("BZIP2").tag(ArchiveFormat.bzip2)
                            Text("XZ").tag(ArchiveFormat.xz)
                        }
                        .labelsHidden()
                        .pickerStyle(.inline)
                    } label: {
                        settingsMenuLabel {
                            Text(settings.defaultFormat.displayName)
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }

                LabeledContent("默认压缩级别") {
                    Menu {
                        Picker("默认压缩级别", selection: $settings.compressionLevel) {
                            ForEach(0...9, id: \.self) { level in
                                Text("\(level)").tag(level)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.inline)
                    } label: {
                        settingsMenuLabel {
                            Text(settings.defaultFormat == .tar ? "不适用" : "\(settings.compressionLevel)")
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

                LabeledContent("默认输出位置") {
                    Menu {
                        Picker("默认输出位置", selection: $settings.defaultDestination) {
                            ForEach(AppSettings.DefaultDestination.allCases) { destination in
                                Text(destination.displayName).tag(destination)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.inline)
                    } label: {
                        settingsMenuLabel {
                            Text(settings.defaultDestination.displayName)
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
                if settings.defaultDestination == .custom {
                    HStack {
                        Text(settings.customDestination?.path ?? "尚未选择文件夹")
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(.secondary)
                        Button("选择…") {
                            if let url = FileDialogs.chooseDestinationDirectory() {
                                settings.customDestination = url
                            }
                        }
                    }
                }

                LabeledContent("单文件预览上限") {
                    Menu {
                        Picker("单文件预览上限", selection: $settings.maximumPreviewSize) {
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

                Toggle("解压完成后在 Finder 中显示", isOn: $settings.revealAfterExtraction)

                Section("Finder 打开方式") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("一键将 ZIP、TAR、Gzip、Bzip2、XZ、7z 和 RAR 的默认打开方式设为卷舒。")
                            .foregroundStyle(.secondary)

                        HStack(spacing: 12) {
                            Button(isAssociating ? "正在设置…" : "一键设为卷舒打开", action: setAsDefaultHandler)
                                .buttonStyle(.borderedProminent)
                                .disabled(isAssociating)
                            if handlerService.allAssociated {
                                Label("已关联全部格式", systemImage: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                            }
                        }

                        Text("支持扩展名：zip、tar、gz、tgz、bz2、tbz2、xz、txz、7z、rar")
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
                Button("查看 Finder 打开方式引导") {
                    dismiss()
                    onShowFinderGuide()
                }
                Spacer()
                Button("完成") { dismiss() }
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
                associationMessage = "已将全部支持的归档格式设为默认用卷舒打开。"
            } catch {
                associationFailed = true
                associationMessage = error.localizedDescription
            }
            isAssociating = false
        }
    }

    private static func capabilitySummary(_ caps: FormatCapabilities) -> String {
        var parts: [String] = []
        if caps.requiresSingleFile { parts.append("仅单个文件") }
        if caps.supportsPassword { parts.append("支持加密") }
        if caps.supportsSolid { parts.append("固实压缩") }
        if caps.dictionaryOptions != nil { parts.append(caps.format == .bzip2 ? "可调块大小" : "可调字典") }
        if caps.supportsVolumes { parts.append("支持分卷") }
        return parts.isEmpty ? "纯打包，不压缩" : parts.joined(separator: " · ")
    }
}

struct FinderGuideView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Text("让 Finder 双击直接打开卷舒")
                    .font(.title2.bold())
                Text("这只更改你自己的“打开方式”偏好，卷舒不会静默修改系统设置。")
                    .foregroundStyle(.secondary)
            }

            guideStep(1, "在 Finder 中右键任意 ZIP、TAR、7z 或 RAR 文件，选择“显示简介”。")
            guideStep(2, "展开“打开方式”，从列表中选择“卷舒”。")
            guideStep(3, "点击“全部更改”。以后同类文件双击时会先进入卷舒预览，不会自动解压。")

            Text("随时可以在文件的“显示简介”中改回其他应用。")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack {
                Spacer()
                Button("以后再说") { model.completeFinderGuide() }
                Button("知道了") { model.completeFinderGuide() }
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
