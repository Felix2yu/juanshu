import AppKit
import SwiftUI
import ArchiveCore
import ArchiveEngine
import PreviewKit
import UniformTypeIdentifiers

struct BrowserView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var previewStore: ArchivePreviewStore
    let snapshot: ArchiveSnapshot
    @State private var searchText = ""
    @State private var selectedID: String?
    @State private var selectedIDs: Set<String> = []
    @State private var sortOrder: BrowserSortOrder = .name
    @State private var viewMode: BrowserViewMode = .list
    @State private var isCollectMode = false
    @State private var showSlideshow = false
    @State private var extractionPlan: ExtractionPlan?
    @State private var activeExtractionPaths: [String]?
    /// 状态栏用的预览计划；与 sheet 触发源分开，避免一算计划就弹框。
    @State private var plannedExtraction: ExtractionPlan?
    @State private var showChecksum = false
    @State private var showGrep = false
    @State private var showEntryDigests = false
    @State private var showConvert = false
    @State private var browserIndex = BrowserIndex.empty
    @State private var expandedPaths: Set<String> = []
    @State private var isBuildingIndex = false
    @State private var isDropTargeted = false
    @State private var indexGeneration = UUID()
    @StateObject private var thumbnails = ArchiveThumbnailStore()

    init(snapshot: ArchiveSnapshot, previewStore: ArchivePreviewStore) {
        self.snapshot = snapshot
        self._previewStore = ObservedObject(wrappedValue: previewStore)
    }

    private var query: String { searchText.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var selectedEntry: ArchiveEntry? {
        guard let selectedID else { return nil }
        return browserIndex.rows.first { $0.id == selectedID }?.entry
            ?? browserIndex.iconEntries.first { $0.id == selectedID }
    }
    /// 多选时传选中条目的 7zz 原始路径；未多选时为 nil（整包解压）。
    private var selectedExtractionPaths: [String]? {
        guard selectedIDs.count > 1 else { return nil }
        let selected = Set(selectedIDs)
        return snapshot.entries.filter { selected.contains($0.id) }.map(\.enginePath)
    }
    private var collectEntries: [ArchiveEntry] { browserIndex.collectEntries }
    private var imageEntries: [ArchiveEntry] { browserIndex.imageEntries }

    /// 索引构建全部放到后台线程，主线程只接收最终不可变快照。
    private func rebuildIndex() {
        let generation = UUID()
        indexGeneration = generation
        isBuildingIndex = true
        let entries = snapshot.entries
        let currentQuery = searchText
        let currentSort = sortOrder
        let currentExpanded = expandedPaths
        Task.detached(priority: .userInitiated) {
            let built = BrowserIndex.build(
                entries: entries,
                query: currentQuery,
                sortOrder: currentSort,
                expandedPaths: currentExpanded,
                generation: generation
            )
            await MainActor.run {
                guard generation == self.indexGeneration else { return }
                self.browserIndex = built
                self.isBuildingIndex = false
                self.selectInitialEntry()
            }
        }
    }

    var body: some View {
        contentWithSheets
            .overlay {
                if isDropTargeted {
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(Color.accentColor, lineWidth: 2)
                        .background(Color.accentColor.opacity(0.06))
                        .allowsHitTesting(false)
                }
            }
            .onDrop(of: [UTType.fileURL.identifier], isTargeted: $isDropTargeted, perform: handleDrop)
    }

    /// 将 sheet 链拆出 body，避免 SwiftUI 的类型推断在长修饰符链上超时。
    private var contentWithSheets: some View {
        content
            .sheet(item: $extractionPlan) { plan in
                ExtractionConfirmationView(plan: plan, selectedPaths: activeExtractionPaths)
            }
            .sheet(isPresented: $showChecksum) {
                ChecksumView(result: model.checksumResult)
            }
            .sheet(isPresented: $showSlideshow) {
                ArchiveSlideshowView(entries: imageEntries, restoreEntry: selectedEntry, model: model, previewStore: previewStore)
            }
            .sheet(isPresented: $showGrep) { GrepSheet() }
            .sheet(isPresented: $showEntryDigests) { EntryDigestSheet(digests: model.entryDigests) }
            .sheet(isPresented: $model.showDiffSheet) { DiffSheet(result: model.diffResult) }
            .sheet(isPresented: Binding(get: { model.needsDiffPassword }, set: { if !$0 { model.cancelDiffPasswordPrompt() } })) {
                DiffPasswordPromptView()
            }
            .sheet(isPresented: $showConvert) { ConvertSheet(sourceURL: snapshot.url) }
    }

    private var content: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            HSplitView {
                sidebar
                    .frame(minWidth: 280, idealWidth: 340, maxWidth: 420)
                preview
                    .frame(minWidth: 360, maxWidth: .infinity)
            }
            Divider()
            statusBar
        }
        .navigationTitle(snapshot.url.lastPathComponent)
        .onAppear { refreshExtractionPlan(); rebuildIndex() }
        .task(id: snapshot.url) { rebuildIndex() }
        .onChange(of: snapshot.url) { _, _ in
            selectedID = nil
            selectedIDs = []
            searchText = ""
            expandedPaths = []
            browserIndex = .empty
            thumbnails.clear()
            refreshExtractionPlan()
        }
        .onChange(of: model.settings.defaultDestination) { _, _ in refreshExtractionPlan() }
        .onChange(of: model.settings.customDestination) { _, _ in refreshExtractionPlan() }
        .onChange(of: selectedIDs) { _, ids in
            if let selectedID, !ids.contains(selectedID) {
                self.selectedID = ids.first
            } else if selectedID == nil {
                selectedID = ids.first
            }
        }
        .onChange(of: searchText) { _, _ in rebuildIndex() }
        .onChange(of: sortOrder) { _, _ in rebuildIndex() }
        .onChange(of: expandedPaths) { _, _ in rebuildIndex() }
        .onChange(of: previewStore.previewURL) { _, url in
            thumbnails.load(url: url)
        }
        .onChange(of: isCollectMode) { _, enabled in
            if enabled, selectedEntry?.isDirectory != false {
                selectedID = collectEntries.first?.id
            }
        }
        .task(id: selectedID) {
            guard !showSlideshow, selectedID != nil else { return }
            if let entry = selectedEntry, !entry.isDirectory {
                await model.preview(entry)
            } else {
                model.clearPreview()
            }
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
            let others = dropped.filter { ArchiveFormat.detect(from: $0) == nil }
            if !others.isEmpty {
                // 拖入普通文件或文件夹：直接打开新建归档面板。
                model.newArchiveInputURLs = dropped
                model.showNewArchive = true
            } else {
                (NSApp.delegate as? AppDelegate)?.application(NSApp, open: dropped)
            }
        }
        return true
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            if !model.nestedArchives.isEmpty {
                Button { model.backToParentArchive() } label: {
                    Label(L("返回上层"), systemImage: "chevron.left")
                }
                .help(L("返回外层归档"))
            }
            Button(action: openArchive) {
                Label(L("打开"), systemImage: "folder")
            }
            Button(action: { model.showNewArchive = true }) {
                Label(L("新建"), systemImage: "plus")
            }
            Spacer()
            Button {
                isCollectMode.toggle()
            } label: {
                // SF Symbol 的光学尺寸不统一，square.stack.3d.up 会把按钮顶高 2pt；
                // 固定 16pt 画布，保证与其他工具按钮同高、图标视觉重量一致。
                HStack(spacing: 5) {
                    Image(systemName: "square.stack.3d.up")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 16, height: 16)
                    Text(L("平铺文件"))
                }
                .foregroundStyle(isCollectMode ? Color.accentColor : Color.primary)
            }
            .buttonStyle(.bordered)
            .accessibilityAddTraits(isCollectMode ? .isSelected : [])
            .help(L("平铺显示全部文件"))
            Picker(L("视图"), selection: $viewMode) {
                Image(systemName: "list.bullet").tag(BrowserViewMode.list)
                Image(systemName: "square.grid.2x2").tag(BrowserViewMode.icons)
            }
            .pickerStyle(.segmented)
            // 工具栏里给分段控件留的宽度不够放下“视图”二字，会挤成竖排；直接隐藏文字标签。
            .labelsHidden()
            // 固定按内容宽度渲染，避免外层 frame 预留空白把两侧间距撑成两倍。
            .fixedSize()
            .help(L("切换列表 / 图标视图"))
            .accessibilityLabel(L("视图"))
            Button { showSlideshow = true } label: {
                Label(L("幻灯片"), systemImage: "play.rectangle")
            }
            .buttonStyle(.bordered)
            .disabled(imageEntries.isEmpty)
            .accessibilityLabel(L("图片幻灯片"))
            Text(L(snapshot.format.displayName))
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 8)
                .frame(height: 24)
                .background(.quaternary, in: Capsule())
            if snapshot.filenameEncoding != .utf8 || model.settings.filenameEncoding != .auto {
                Menu("\(L("编码:")) \(L(model.settings.filenameEncoding == .auto ? snapshot.filenameEncoding.displayName : model.settings.filenameEncoding.displayName))") {
                    ForEach(ArchiveFilenameEncoding.allCases) { encoding in
                        Button(L(encoding.displayName)) { model.changeFilenameEncoding(encoding) }
                    }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .font(.caption)
                .help(L("文件名编码：非 UTF-8 归档乱码时手动切换"))
            }
            if snapshot.isEncrypted {
                Label(L("已加密"), systemImage: "lock.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            Menu(L("工具")) {
                Section(L("校验")) {
                    Button(L("测试完整性")) { model.testCurrentArchive() }
                    Button(L("计算 SHA-256 / CRC32")) {
                        model.checksumCurrentArchive()
                        showChecksum = true
                    }
                    if model.checksumResult != nil {
                        Button(L("查看校验结果")) { showChecksum = true }
                    }
                    Button(L("条目哈希清单")) {
                        model.enqueueEntryDigests()
                        showEntryDigests = true
                    }
                }
                Section(L("分析")) {
                    Button(L("归档内搜索…")) { showGrep = true }
                    Button(L("与另一归档比较…")) { chooseDiffArchive() }
                    Button(L("转换格式…")) { showConvert = true }
                }
            }
            .disabled(model.activeOperation != nil)
            Button { presentExtractionPlan() } label: {
                Label(selectedExtractionPaths == nil ? L("解压…") : "解压选中 (\(selectedIDs.count))…", systemImage: "arrow.down.to.line")
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.isExtracting)
            Button(action: { model.showSettings = true }) {
                Image(systemName: "gearshape")
            }
            .accessibilityLabel(L("设置"))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField(L("搜索文件或路径"), text: $searchText)
                    .textFieldStyle(.plain)
                if !searchText.isEmpty {
                    Button(action: { searchText = "" }) {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(L("清除搜索"))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            HStack {
                Text("\(browserIndex.counters.fileCount) 个文件 · \(browserIndex.counters.directoryCount) 个文件夹")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if isBuildingIndex {
                    ProgressView().controlSize(.small)
                }
                Menu {
                    Button(L("展开顶层目录")) { expandTopLevelFolders() }
                    Button(L("折叠全部目录")) { expandedPaths.removeAll() }
                } label: {
                    Image(systemName: "list.bullet.indent")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help(L("展开或折叠目录"))
                Picker(L("排序"), selection: $sortOrder) {
                    Text(L("名称")).tag(BrowserSortOrder.name)
                    Text(L("大小")).tag(BrowserSortOrder.size)
                    Text(L("修改时间")).tag(BrowserSortOrder.date)
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)

            Divider()

            if isCollectMode {
                if collectEntries.isEmpty {
                    ContentUnavailableView(L("没有匹配项"), systemImage: "magnifyingglass", description: Text(L("试试其他关键词")))
                } else if viewMode == .icons {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), spacing: 12)], spacing: 14) {
                            ForEach(collectEntries) { entry in
                                Button { selectIconEntry(entry) } label: {
                                    ArchiveIconTile(entry: entry, isSelected: selectedID == entry.id)
                                }
                                .buttonStyle(.plain)
                                .contentShape(Rectangle())
                                .onTapGesture(count: 2) { openEntry(entry) }
                                .contextMenu { entryContextMenu(for: entry) }
                            }
                        }
                        .padding(12)
                    }
                } else {
                    List(selection: $selectedIDs) {
                        ForEach(collectEntries) { entry in
                            ArchiveRow(entry: entry, query: query, thumbnail: selectedID == entry.id ? thumbnails.image : nil)
                                .tag(entry.id)
                                .contentShape(Rectangle())
                                .onTapGesture(count: 2) { openEntry(entry) }
                                .contextMenu { entryContextMenu(for: entry) }
                        }
                    }
                    .listStyle(.sidebar)
                }
            } else if browserIndex.rows.isEmpty {
                ContentUnavailableView(L("没有匹配项"), systemImage: "magnifyingglass", description: Text(L("试试其他关键词")))
            } else if viewMode == .icons {
                iconGrid(for: browserIndex.iconEntries)
            } else {
                List(selection: $selectedIDs) {
                    ForEach(browserIndex.rows) { row in
                        HStack(spacing: 4) {
                            if row.hasChildren {
                                Button {
                                    toggleExpanded(row.entry.path)
                                } label: {
                                    Image(systemName: "chevron.right")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                        .rotationEffect(.degrees(expandedPaths.contains(row.entry.path) ? 90 : 0))
                                }
                                .buttonStyle(.plain)
                                .frame(width: 16, height: 20)
                                .accessibilityLabel(expandedPaths.contains(row.entry.path) ? L("折叠") : L("展开"))
                            } else {
                                Spacer().frame(width: 16)
                            }
                            ArchiveRow(
                                entry: row.entry,
                                query: query,
                                thumbnail: selectedID == row.id ? thumbnails.image : nil
                            )
                        }
                        .padding(.leading, CGFloat(row.depth) * 14)
                        .tag(row.id)
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) { openEntry(row.entry) }
                        .contextMenu { entryContextMenu(for: row.entry) }
                    }
                }
                .listStyle(.sidebar)
            }
        }
    }

    private func toggleExpanded(_ path: String) {
        if expandedPaths.contains(path) {
            expandedPaths.remove(path)
        } else {
            expandedPaths.insert(path)
        }
    }

    private func expandTopLevelFolders() {
        let roots = browserIndex.childrenByParent[""] ?? []
        expandedPaths = Set(roots.filter(\.isDirectory).map(\.path))
    }

    private var preview: some View {
        VStack(spacing: 0) {
            if let entry = selectedEntry {
                PreviewHeader(
                    entry: entry,
                    isOpening: model.isOpeningEntry,
                    onOpen: { model.openEntry(entry) }
                )
                Divider()
                Group {
                    if entry.isDirectory {
                        directoryPreview(entry)
                    } else if previewStore.isLoading {
                        VStack(spacing: 12) {
                            ProgressView()
                            Text("正在释放 \(entry.name)…")
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if let error = previewStore.errorMessage {
                        ContentUnavailableView(L("无法预览"), systemImage: "exclamationmark.triangle", description: Text(error))
                    } else if let content = previewStore.textContent {
                        TextPreviewView(content: content)
                    } else if let url = previewStore.previewURL {
                        ZStack {
                            let ext = url.pathExtension.lowercased()
                            if Self.rasterImageExtensions.contains(ext) {
                                ImagePreviewView(url: url)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                            } else if ext == "pdf" {
                                PDFPreviewView(url: url)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                            } else {
                                QuickLookPreviewView(url: url)
                            }
                            if model.isOpeningEntry {
                                ProgressView(L("正在打开…"))
                                    .padding(12)
                                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    } else {
                        ContentUnavailableView(L("没有预览"), systemImage: "eye.slash", description: Text(L("双击文件可用系统应用打开，或解压后打开")))
                    }
                }
            } else {
                ContentUnavailableView(L("选择一个文件"), systemImage: "cursorarrow.click", description: Text(L("内容会在这里预览，不会自动解压")))
            }
        }
    }

    private func directoryPreview(_ entry: ArchiveEntry) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: "folder.fill")
                .font(.system(size: 52))
                .foregroundStyle(.tint)
            Text(entry.name)
                .font(.title2.bold())
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 10) {
                GridRow {
                    Text(L("路径")).foregroundStyle(.secondary)
                    Text(entry.path).textSelection(.enabled)
                }
                GridRow {
                    Text(L("直接子项")).foregroundStyle(.secondary)
                    Text("\(browserIndex.childrenByParent[entry.path]?.count ?? 0)")
                }
            }
            Spacer()
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func iconGrid(for entries: [ArchiveEntry]) -> some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), spacing: 12)], spacing: 14) {
                ForEach(entries) { entry in
                    Button { selectIconEntry(entry) } label: {
                        ArchiveIconTile(entry: entry, isSelected: selectedID == entry.id)
                    }
                    .buttonStyle(.plain)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { openEntry(entry) }
                    .contextMenu { entryContextMenu(for: entry) }
                }
            }
            .padding(12)
        }
    }

    private func selectIconEntry(_ entry: ArchiveEntry) {
        let modifiers = NSEvent.modifierFlags
        if modifiers.contains(.command) || modifiers.contains(.shift) {
            if selectedIDs.contains(entry.id) {
                selectedIDs.remove(entry.id)
            } else {
                selectedIDs.insert(entry.id)
                selectedID = entry.id
            }
        } else {
            selectedIDs = [entry.id]
            selectedID = entry.id
        }
    }

    private func isNestedArchiveEntry(_ entry: ArchiveEntry) -> Bool {
        !entry.isDirectory && !entry.isSymbolicLink
            && ArchiveFormat.allCases.contains { $0.pathExtensions.contains(entry.pathExtension) }
    }

    private func openEntry(_ entry: ArchiveEntry) {
        guard !entry.isDirectory else { return }
        selectedID = entry.id
        if isNestedArchiveEntry(entry) {
            Task { await model.openNestedArchive(entry) }
        } else {
            model.openEntry(entry)
        }
    }

    @ViewBuilder
    private func entryContextMenu(for entry: ArchiveEntry) -> some View {
        if !entry.isDirectory {
            Button(L("打开")) { openEntry(entry) }
                .disabled(model.isOpeningEntry)
        }
        if isNestedArchiveEntry(entry) {
            Button(L("打开嵌套归档")) { Task { await model.openNestedArchive(entry) } }
        }
        Button(L("解压此条目…")) { presentExtractionPlan(paths: [entry.enginePath]) }
        if selectedIDs.count > 1 {
            Button(L("解压选中项…")) { presentExtractionPlan() }
        }
        Button(L("复制路径")) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(entry.path, forType: .string)
        }
    }

    private var statusBar: some View {
        HStack(spacing: 12) {
            if let operation = model.activeOperation {
                ProgressView(value: operation.progress).frame(width: 90)
                Text("\(L(operation.kind.displayName)) \(Int(operation.progress * 100))%")
                if let eta = operation.estimatedSecondsRemaining, eta > 0 {
                    Text("剩余 \(Duration.seconds(eta).formatted(.units(allowed: [.minutes, .seconds], width: .narrow)))")
                        .foregroundStyle(.secondary)
                }
                if model.waitingOperationCount > 0 {
                    Text("队列 \(model.waitingOperationCount + 1)").foregroundStyle(.secondary)
                }
                Button(L("取消")) { model.cancelOperation(operation.id) }
            } else if let result = model.extractionResult {
                Image(systemName: result.isPartial ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(result.isPartial ? Color.orange : Color.green)
                Text(result.isPartial
                     ? "已保留可用文件到 \(result.finalURL.path)（\(result.failedPaths.count) 项损坏）"
                     : "已解压到 \(result.finalURL.path)")
                    .lineLimit(1)
                Button(L("在 Finder 中显示")) { model.reveal(result.finalURL) }
            } else if let plan = plannedExtraction {
                Image(systemName: "arrow.down.right.arrow.up.left")
                Text(plan.summary)
            } else {
                Text(ByteCountFormatter.string(fromByteCount: Int64(browserIndex.counters.uncompressedSize), countStyle: .file))
            }
            Spacer()
            Text(snapshot.url.deletingLastPathComponent().path)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
        .font(.caption)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func selectInitialEntry() {
        let candidate = browserIndex.rows.first { !$0.entry.isDirectory }?.entry
            ?? browserIndex.rows.first?.entry
            ?? browserIndex.iconEntries.first(where: { !$0.isDirectory })
            ?? browserIndex.iconEntries.first
        guard let candidate else { return }
        let stillVisible = selectedID.map { id in
            browserIndex.rows.contains { $0.id == id } || browserIndex.iconEntries.contains { $0.id == id }
        } ?? false
        if !stillVisible {
            selectedID = candidate.id
            selectedIDs = [candidate.id]
        }
    }

    private func openArchive() {
        if let url = FileDialogs.chooseArchive() { model.open(url) }
    }

    private func chooseDiffArchive() {
        let panel = NSOpenPanel()
        panel.title = L("选择要比较的归档")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = ArchiveFormat.allCases.flatMap(\.pathExtensions).compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.prepareDiff(with: url)
    }

    private func presentExtractionPlan(paths: [String]? = nil) {
        let selection = paths ?? selectedExtractionPaths
        do {
            let plan = try model.makeExtractionPlan(selectedPaths: selection)
            plannedExtraction = plan
            activeExtractionPaths = selection
            extractionPlan = plan
        } catch {
            model.errorMessage = error.localizedDescription
        }
    }

    /// 计划只随归档内容/输出设置变化重算，不随进度回调每帧重算。
    /// 只更新状态栏摘要，不触发解压确认框。
    private func refreshExtractionPlan() {
        do {
            plannedExtraction = try model.makeExtractionPlan()
        } catch {
            plannedExtraction = nil
            model.errorMessage = error.localizedDescription
        }
    }
}

private struct PreviewHeader: View {
    let entry: ArchiveEntry
    let isOpening: Bool
    let onOpen: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: entry.isDirectory ? "folder.fill" : "doc")
                .font(.title2)
                .foregroundStyle(entry.isDirectory ? Color.accentColor : Color.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name).font(.headline)
                Text(entry.path).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if !entry.isDirectory {
                Button(action: onOpen) {
                    Label(L("打开"), systemImage: "arrow.up.forward.app")
                }
                .disabled(isOpening)
                .help(L("用系统默认应用打开（无需整包解压）"))
            }
            if entry.isEncrypted {
                Image(systemName: "lock.fill").foregroundStyle(.orange)
            }
            Text(ByteCountFormatter.string(fromByteCount: Int64(entry.size), countStyle: .file))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }
}

private struct ArchiveRow: View {
    @EnvironmentObject private var model: AppModel
    let entry: ArchiveEntry
    let query: String
    let thumbnail: NSImage?

    var body: some View {
        HStack(spacing: 8) {
            if let thumbnail, !entry.isDirectory {
                Image(nsImage: thumbnail)
                    .resizable()
                    .frame(width: 26, height: 26)
            } else {
                Image(systemName: entry.isDirectory ? "folder.fill" : "doc")
                    .foregroundStyle(entry.isDirectory ? Color.accentColor : Color.secondary)
            }
            Text(highlightedName)
                .lineLimit(1)
            Spacer()
            if entry.isEncrypted {
                Image(systemName: "lock.fill")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }
            if !entry.isDirectory {
                Text(ByteCountFormatter.string(fromByteCount: Int64(entry.size), countStyle: .file))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .contentShape(Rectangle())
        .onDrag { model.dragProvider(for: entry) }
    }

    private var highlightedName: AttributedString {
        var result = AttributedString(entry.name)
        guard !query.isEmpty,
              let range = result.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) else { return result }
        result[range].backgroundColor = Color.yellow.opacity(0.35)
        return result
    }
}

private struct ChecksumDisplay: Identifiable {
    let id: String
    let title: String
    let value: String
}

struct ChecksumView: View {
    let result: ArchiveChecksumResult?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("校验结果")).font(.title2.bold())
            if let result {
                LabeledContent(L("文件大小")) {
                    Text(ByteCountFormatter.string(fromByteCount: Int64(result.byteCount), countStyle: .file))
                }
                ForEach(result.orderedValues.map {
                    ChecksumDisplay(id: $0.0.rawValue, title: L($0.0.displayName), value: $0.1.uppercased())
                }) { item in
                    checksumRow(item.title, item.value)
                }
            } else {
                ProgressView(L("正在计算…"))
            }
            HStack {
                Spacer()
                Button(L("完成")) { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 620)
    }

    private func checksumRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 68, alignment: .leading)
            Text(value)
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(L("复制")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(value, forType: .string)
            }
            .buttonStyle(.borderless)
            .font(.caption)
        }
    }
}

private enum BrowserViewMode: Hashable {
    case list, icons
}

private struct ArchiveIconTile: View {
    @EnvironmentObject private var model: AppModel
    let entry: ArchiveEntry
    let isSelected: Bool

    var body: some View {
        VStack(spacing: 6) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: entry.name))
                .resizable()
                .frame(width: 48, height: 48)
            Text(entry.name)
                .font(.caption)
                .lineLimit(2)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(8)
        .background(isSelected ? Color.accentColor.opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(isSelected ? Color.accentColor : Color.clear, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onDrag { model.dragProvider(for: entry) }
    }
}

private struct ArchiveSlideshowView: View {
    let entries: [ArchiveEntry]
    let restoreEntry: ArchiveEntry?
    let model: AppModel
    let previewStore: ArchivePreviewStore
    @Environment(\.dismiss) private var dismiss
    @State private var currentIndex = 0

    private var currentEntry: ArchiveEntry? {
        entries.indices.contains(currentIndex) ? entries[currentIndex] : entries.first
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(currentEntry?.name ?? L("图片幻灯片"))
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
                Text("\(currentIndex + 1) / \(entries.count)")
                    .foregroundStyle(.secondary)
                Button(L("完成")) { dismiss() }
            }
            .padding(16)
            Divider()
            ZStack {
                if previewStore.isLoading {
                    ProgressView(L("正在加载图片…"))
                } else if let error = previewStore.errorMessage {
                    ContentUnavailableView(L("无法显示图片"), systemImage: "photo.badge.exclamationmark", description: Text(error))
                } else if let url = previewStore.previewURL {
                    QuickLookPreviewView(url: url)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black)
            Divider()
            HStack {
                Button(L("上一张")) { move(by: -1) }
                    .disabled(currentIndex == 0)
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(L("下一张")) { move(by: 1) }
                    .disabled(currentIndex >= entries.count - 1)
            }
            .padding(16)
        }
        .frame(minWidth: 800, minHeight: 600)
        .task(id: currentIndex) {
            if let currentEntry { await model.preview(currentEntry) }
        }
        .task {
            while !Task.isCancelled && entries.count > 1 {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled else { return }
                if currentIndex < entries.count - 1 { currentIndex += 1 }
            }
        }
        .onDisappear {
            if let restoreEntry {
                Task { await model.preview(restoreEntry) }
            }
        }
    }

    private func move(by amount: Int) {
        currentIndex = min(entries.count - 1, max(0, currentIndex + amount))
    }
}

private extension BrowserView {
    /// 位图走 NSImageView 等比预览；PDF 保留 QuickLook 以支持翻页。
    static let rasterImageExtensions: Set<String> = BrowserIndex.imageExtensions.subtracting(["pdf"])
}

struct ExtractionConfirmationView: View {
    @EnvironmentObject private var model: AppModel
    let plan: ExtractionPlan
    let selectedPaths: [String]?
    @Environment(\.dismiss) private var dismiss
    @State private var collisionPolicy: ArchiveExtractor.CollisionPolicy = .keepBoth
    @State private var extractionOptions = ArchiveExtractionOptions.default
    @State private var isExtractionOptionsExpanded = false
    /// 用户在本对话框内临时指定的解压位置；为空时沿用设置里的默认位置。
    @State private var destinationOverride: URL?
    /// 仅键盘导航时显示焦点环；鼠标点击不留下强制蓝框。
    @State private var isKeyboardNavigating = false

    private enum Field: Hashable {
        case options
        case destination
        case skipEmpty
        case flatten
        case windowsSafe
        case keepBroken
        case collisionKeepBoth
        case collisionReplace
        case cancel
        case confirm
    }

    @FocusState private var focusedField: Field?

    /// 目标位置随临时选择重算，保证“将写入”路径与实际解压结果一致。
    private var effectivePlan: ExtractionPlan {
        guard let destinationOverride else { return plan }
        return (try? ExtractionPlanner.plan(
            archiveURL: plan.archiveURL,
            entries: plan.entries,
            destinationDirectory: destinationOverride
        )) ?? plan
    }

    private var effectiveDestination: URL {
        effectivePlan.destinationDirectory
    }

    private var targetAlreadyExists: Bool {
        FileManager.default.fileExists(atPath: effectivePlan.targetURL.path)
    }

    private var targetIsDirectory: Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: effectivePlan.targetURL.path, isDirectory: &isDirectory) else {
            return false
        }
        return isDirectory.boolValue
    }

    private func chooseDestination() {
        guard let url = FileDialogs.chooseDestinationDirectory(
            title: L("选择解压位置"),
            startingAt: effectiveDestination
        ) else { return }
        // 选回默认位置时清掉临时覆盖，避免误显示为“已修改”。
        destinationOverride = url.standardizedFileURL == plan.destinationDirectory.standardizedFileURL ? nil : url
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 8) {
                Text(L("确认解压"))
                    .font(.title2.bold())
                Text(effectivePlan.summary)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(L("目标位置"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(effectiveDestination.path)
                            .font(.body.monospaced())
                            .textSelection(.enabled)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(destinationOverride == nil ? .primary : .secondary)
                        Text("将写入 \(effectivePlan.targetURL.path)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Button(L("选择…")) { chooseDestination() }
                        .focused($focusedField, equals: .destination)
                    if destinationOverride != nil {
                        Button(L("默认")) { destinationOverride = nil }
                            .help(L("恢复设置中的默认位置"))
                    }
                }
                .padding(10)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            }

            // DisclosureGroup 焦点环与标签错位；自定义整行按钮，并用 FocusState
            // 避免 sheet 打开时被默认聚焦、点击后焦点环卡住。
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        isExtractionOptionsExpanded.toggle()
                    }
                    if !isExtractionOptionsExpanded {
                        if focusedField == .skipEmpty
                            || focusedField == .flatten
                            || focusedField == .windowsSafe
                            || focusedField == .keepBroken {
                            focusedField = .options
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .imageScale(.small)
                            .rotationEffect(.degrees(isExtractionOptionsExpanded ? 90 : 0))
                        Text(L("解压选项"))
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 2)
                }
                .buttonStyle(.plain)
                .focused($focusedField, equals: .options)
                .accessibilityLabel(L("解压选项"))
                .accessibilityValue(isExtractionOptionsExpanded ? L("已展开") : L("已折叠"))
                .accessibilityAddTraits(.isButton)

                if isExtractionOptionsExpanded {
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle(L("跳过空文件夹"), isOn: $extractionOptions.skipEmptyDirectories)
                            .focused($focusedField, equals: .skipEmpty)
                        Toggle(L("平铺目录（保留外层目标文件夹）"), isOn: $extractionOptions.flattenDirectories)
                            .focused($focusedField, equals: .flatten)
                        Toggle(L("使用 Windows 安全文件名"), isOn: $extractionOptions.windowsSafeNames)
                            .focused($focusedField, equals: .windowsSafe)
                        Toggle(L("抢救损坏归档（保留可用文件）"), isOn: $extractionOptions.keepBroken)
                            .focused($focusedField, equals: .keepBroken)
                    }
                    .padding(.top, 6)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }

            if targetAlreadyExists {
                VStack(alignment: .leading, spacing: 8) {
                    Label(targetIsDirectory ? L("目标文件夹已存在") : L("目标文件已存在"), systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                    Text(L("选择“替换”会先把原有项目移到废纸篓，再写入解压内容。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker(L("冲突处理"), selection: $collisionPolicy) {
                        Text(L("保留两者")).tag(ArchiveExtractor.CollisionPolicy.keepBoth)
                        Text(L("替换（原项目移到废纸篓）")).tag(ArchiveExtractor.CollisionPolicy.replace)
                    }
                    .pickerStyle(.radioGroup)
                    .focused($focusedField, equals: .collisionKeepBoth)
                }
            }

            HStack {
                Spacer()
                Button(L("取消")) { dismiss() }
                    .focused($focusedField, equals: .cancel)
                Button(L("解压")) {
                    let destination = destinationOverride
                    dismiss()
                    model.extract(
                        collisionPolicy: collisionPolicy,
                        options: extractionOptions,
                        destinationDirectory: destination,
                        selectedPaths: selectedPaths
                    )
                }
                .keyboardShortcut(.defaultAction)
                .focused($focusedField, equals: .confirm)
            }
        }
        .padding(24)
        .frame(width: 520)
        // 焦点环仅在键盘导航（Tab 等）时绘制；鼠标点击不强制显示、不残留。
        .focusEffectDisabled(!isKeyboardNavigating)
        .onAppear {
            focusedField = nil
            isKeyboardNavigating = false
        }
        .background(DialogInputModeReader(isKeyboardNavigating: $isKeyboardNavigating))
    }
}

/// 监听本地按键/鼠标：键盘导航时显示焦点环，鼠标点击后关闭。
private struct DialogInputModeReader: NSViewRepresentable {
    @Binding var isKeyboardNavigating: Bool

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { event in
            switch event.type {
            case .keyDown:
                // Tab / 方向键 / Shift+Tab 视为键盘导航
                if event.keyCode == 48 // Tab
                    || event.keyCode == 123 || event.keyCode == 124
                    || event.keyCode == 125 || event.keyCode == 126 {
                    if !context.coordinator.parentIsKeyboardNavigating {
                        DispatchQueue.main.async {
                            context.coordinator.setKeyboard(true)
                        }
                    }
                }
            case .leftMouseDown, .rightMouseDown:
                if context.coordinator.parentIsKeyboardNavigating {
                    DispatchQueue.main.async {
                        context.coordinator.setKeyboard(false)
                    }
                }
            default:
                break
            }
            return event
        }
        context.coordinator.monitor = monitor
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.parentIsKeyboardNavigating = isKeyboardNavigating
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        if let monitor = coordinator.monitor {
            NSEvent.removeMonitor(monitor)
            coordinator.monitor = nil
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(isKeyboardNavigating: $isKeyboardNavigating)
    }

    final class Coordinator {
        let binding: Binding<Bool>
        var monitor: Any?
        var parentIsKeyboardNavigating: Bool

        init(isKeyboardNavigating: Binding<Bool>) {
            self.binding = isKeyboardNavigating
            self.parentIsKeyboardNavigating = isKeyboardNavigating.wrappedValue
        }

        func setKeyboard(_ value: Bool) {
            guard parentIsKeyboardNavigating != value else { return }
            parentIsKeyboardNavigating = value
            binding.wrappedValue = value
        }
    }
}
