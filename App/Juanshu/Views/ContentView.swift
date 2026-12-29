import SwiftUI
import UniformTypeIdentifiers
import ArchiveCore

struct ContentView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ZStack {
            if let snapshot = model.snapshot {
                BrowserView(snapshot: snapshot, previewStore: model.previewStore)
            } else {
                WelcomeView()
            }

            if model.isLoading {
                VStack(spacing: 12) {
                    ProgressView()
                    Text(L("正在读取归档目录…"))
                        .foregroundStyle(.secondary)
                }
                .padding(24)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                .shadow(radius: 20, y: 8)
            }
        }
        .sheet(isPresented: $model.showNewArchive, onDismiss: { model.newArchiveInputURLs = [] }) {
            NewArchiveSheet(model: model, inputURLs: model.newArchiveInputURLs)
        }
        .sheet(isPresented: $model.showSettings) {
            SettingsView(
                settings: model.settings,
                sessionPasswordCount: model.passwordStore.count,
                onShowFinderGuide: { model.showFinderGuide = true },
                onClearPasswords: { model.clearSessionPasswords() }
            )
        }
        .sheet(isPresented: $model.showFinderGuide) {
            FinderGuideView()
        }
        .sheet(isPresented: Binding(get: { model.needsPassword }, set: { if !$0 { model.cancelPasswordPrompt() } })) {
            PasswordPromptView()
        }
        .overlay(alignment: .bottom) {
            if let operation = model.activeOperation {
                OperationStatusView(operation: operation, waitingCount: model.waitingOperationCount) {
                    model.cancelOperation(operation.id)
                }
                .padding(16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .alert(L("无法完成操作"), isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button(L("好")) { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
        .overlay(alignment: .top) {
            if let message = model.lastSuccessMessage {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(message)
                        .font(.callout)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(.regularMaterial, in: Capsule())
                .shadow(radius: 8, y: 4)
                .padding(.top, 12)
                .transition(.move(edge: .top).combined(with: .opacity))
                .id(message)
                .task {
                    try? await Task.sleep(for: .seconds(4))
                    await MainActor.run {
                        if model.lastSuccessMessage == message { model.lastSuccessMessage = nil }
                    }
                }
            }
        }
    }
}

struct OperationStatusView: View {
    let operation: ArchiveOperationDescriptor
    let waitingCount: Int
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            ProgressView(value: operation.progress)
                .frame(width: 110)
            VStack(alignment: .leading, spacing: 3) {
                Text("\(L(operation.kind.displayName)) · \(operation.title)")
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                HStack(spacing: 8) {
                    Text("\(Int(operation.progress * 100))%")
                        .monospacedDigit()
                    if let eta = operation.estimatedSecondsRemaining, eta > 0 {
                        Text("剩余 \(Duration.seconds(eta).formatted(.units(allowed: [.minutes, .seconds], width: .narrow)))")
                            .foregroundStyle(.secondary)
                    } else if operation.progress <= 0 {
                        Text(L("正在估算…")).foregroundStyle(.secondary)
                    }
                    if waitingCount > 0 {
                        Text("队列中还有 \(waitingCount) 项").foregroundStyle(.secondary)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                if let detail = operation.detail, !detail.isEmpty {
                    HStack(spacing: 6) {
                        if let secondary = operation.secondaryProgress {
                            ProgressView(value: secondary)
                                .frame(width: 72)
                                .controlSize(.mini)
                        }
                        Text(detail)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            Spacer()
            Button(L("取消"), action: onCancel)
        }
        .padding(14)
        .frame(maxWidth: 620)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .shadow(radius: 12, y: 6)
    }
}

struct WelcomeView: View {
    @EnvironmentObject private var model: AppModel
    @State private var isDropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            VStack(spacing: 18) {
                Image(systemName: "archivebox")
                    .font(.system(size: 64, weight: .light))
                    .foregroundStyle(.tint)

                VStack(spacing: 8) {
                    Text(L("卷舒"))
                        .font(.system(size: 34, weight: .semibold, design: .rounded))
                    Text(L("先看清内容，再决定如何解压"))
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 12) {
                    Button(action: openArchive) {
                        Label(L("选择归档…"), systemImage: "folder")
                    }
                    .controlSize(.large)
                    Button(action: { model.showNewArchive = true }) {
                        Label(L("新建归档…"), systemImage: "plus")
                    }
                    .controlSize(.large)
                    Button(action: { model.showSettings = true }) {
                        Label(L("设置"), systemImage: "gearshape")
                    }
                    .controlSize(.large)
                }
                .padding(.top, 8)

                Text(L("或将 ZIP、TAR、7z、RAR 文件拖到这里"))
                    .font(.callout)
                    .foregroundStyle(.tertiary)
            }
            .padding(40)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 24)
                    .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [10]))
                    .foregroundStyle(isDropTargeted ? Color.accentColor : Color.secondary.opacity(0.25))
            )
            .padding(.horizontal, 60)

            if !model.recentURLs.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text(L("最近打开"))
                        .font(.headline)
                        .foregroundStyle(.secondary)
                    ForEach(Array(model.recentURLs.prefix(4).enumerated()), id: \.element) { _, url in
                        Button(action: { model.open(url) }) {
                            HStack {
                                Image(systemName: "doc.zipper")
                                Text(url.lastPathComponent)
                                Spacer()
                                Text(url.deletingLastPathComponent().path)
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .frame(maxWidth: 620)
                .padding(.top, 28)
            }

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(isDropTargeted ? Color.accentColor.opacity(0.06) : Color.clear)
        .onDrop(of: [UTType.fileURL.identifier], isTargeted: $isDropTargeted, perform: handleDrop)
    }

    private func openArchive() {
        if let url = FileDialogs.chooseArchive() {
            model.open(url)
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard !providers.isEmpty else { return false }
        let group = DispatchGroup()
        var dropped: [URL] = []
        let lock = NSLock()
        for provider in providers {
            group.enter()
            provider.loadObject(ofClass: URL.self) { url, _ in
                if let url {
                    lock.lock()
                    dropped.append(url)
                    lock.unlock()
                }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            guard !dropped.isEmpty else { return }
            if dropped.allSatisfy({ ArchiveFormat.detect(from: $0) != nil }) {
                (NSApp.delegate as? AppDelegate)?.application(NSApp, open: dropped)
            } else {
                model.newArchiveInputURLs = dropped
                model.showNewArchive = true
            }
        }
        return true
    }
}

struct PasswordPromptView: View {
    @EnvironmentObject private var model: AppModel
    @State private var password = ""
    @FocusState private var isFocused: Bool

    private var sessionCandidates: [SecurePassword] {
        guard let url = model.pendingArchiveURL else { return [] }
        return model.passwordStore.candidates(for: url)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Image(systemName: "lock.shield")
                .font(.system(size: 36))
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 6) {
                Text(L("此归档需要密码"))
                    .font(.title2.bold())
                Text(model.pendingArchiveURL?.lastPathComponent ?? "")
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
            if let passwordError = model.passwordError {
                Text(passwordError)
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
                    model.cancelPasswordPrompt()
                }
                Button(L("打开")) { submit() }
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
        model.retryWithPassword(entered)
    }

    private func clearField() {
        // Swift String 的 UTF-8 缓冲只读；覆写可变字节副本后置空绑定，避免明文继续驻留。
        withExtendedLifetime(SecurePassword(password)) { secret in
            secret.zeroize()
        }
        password = ""
    }
}
