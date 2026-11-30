import SwiftUI
import ArchiveCore

struct SettingsView: View {
    @ObservedObject private var settings: AppSettings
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
                Picker("默认归档格式", selection: $settings.defaultFormat) {
                    Text("ZIP").tag(ArchiveFormat.zip)
                    Text("TAR").tag(ArchiveFormat.tar)
                    Text("7z").tag(ArchiveFormat.sevenZip)
                }

                Stepper("默认压缩级别：\(settings.compressionLevel)", value: $settings.compressionLevel, in: 0...9)

                Picker("默认输出位置", selection: $settings.defaultDestination) {
                    ForEach(AppSettings.DefaultDestination.allCases) { destination in
                        Text(destination.displayName).tag(destination)
                    }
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

                Picker("单文件预览上限", selection: $settings.maximumPreviewSize) {
                    Text("64 MiB").tag(64)
                    Text("128 MiB").tag(128)
                    Text("256 MiB").tag(256)
                }

                Toggle("解压完成后在 Finder 中显示", isOn: $settings.revealAfterExtraction)
            }
            .formStyle(.grouped)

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
        .frame(width: 520)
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
