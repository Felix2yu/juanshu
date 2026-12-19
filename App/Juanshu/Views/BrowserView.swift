import AppKit
import SwiftUI
import ArchiveCore
import ArchiveEngine
import PreviewKit

struct BrowserView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var previewStore: ArchivePreviewStore
    let snapshot: ArchiveSnapshot
    @State private var searchText = ""
    @State private var selectedID: String?
    @State private var sortOrder: ArchiveSortOrder = .name
    @State private var viewMode: BrowserViewMode = .list
    @State private var isCollectMode = false
    @State private var showSlideshow = false
    @State private var extractionPlan: ExtractionPlan?
    /// 状态栏用的预览计划；与 sheet 触发源分开，避免一算计划就弹框。
    @State private var plannedExtraction: ExtractionPlan?
    @State private var showChecksum = false
    @State private var cachedNodes: [ArchiveNode] = []
    @State private var cachedCollectEntries: [ArchiveEntry] = []
    @State private var cachedImageEntries: [ArchiveEntry] = []
    @StateObject private var thumbnails = ArchiveThumbnailStore()

    init(snapshot: ArchiveSnapshot, previewStore: ArchivePreviewStore) {
        self.snapshot = snapshot
        self._previewStore = ObservedObject(wrappedValue: previewStore)
        let initialEntry = snapshot.visibleEntries.first(where: { !$0.isDirectory }) ?? snapshot.visibleEntries.first
        _selectedID = State(initialValue: initialEntry?.id)
        let initialNodes = Self.buildNodes(from: snapshot.visibleEntries, query: "", sortOrder: .name)
        _cachedNodes = State(initialValue: initialNodes)
        _cachedCollectEntries = State(initialValue: Self.buildCollectEntries(from: snapshot.visibleEntries, query: "", sortOrder: .name))
        _cachedImageEntries = State(initialValue: Self.buildImageEntries(from: snapshot.visibleEntries))
    }

    private var visibleEntries: [ArchiveEntry] { snapshot.visibleEntries }
    private var query: String { searchText.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var nodes: [ArchiveNode] { cachedNodes }
    private var selectedEntry: ArchiveEntry? {
        visibleEntries.first { $0.id == selectedID }
    }
    private var collectEntries: [ArchiveEntry] { cachedCollectEntries }
    private var imageEntries: [ArchiveEntry] { cachedImageEntries }

    private static func buildNodes(from entries: [ArchiveEntry], query: String, sortOrder: ArchiveSortOrder) -> [ArchiveNode] {
        let built = ArchiveNodeBuilder.build(from: entries)
        let sorted = sortOrder == .name ? built : built.map { $0.sorted(by: sortOrder) }
        return query.isEmpty ? sorted : sorted.compactMap { $0.filtered(by: query) }
    }

    private static func buildCollectEntries(from entries: [ArchiveEntry], query: String, sortOrder: ArchiveSortOrder) -> [ArchiveEntry] {
        entries.filter { !$0.isDirectory }.filter {
            query.isEmpty || $0.path.localizedCaseInsensitiveContains(query)
        }.sorted {
            switch sortOrder {
            case .name: $0.name.localizedStandardCompare($1.name) == .orderedAscending
            case .size: $0.size >= $1.size
            case .date: ($0.modifiedDate ?? .distantPast) >= ($1.modifiedDate ?? .distantPast)
            }
        }
    }

    private static func buildImageEntries(from entries: [ArchiveEntry]) -> [ArchiveEntry] {
        entries.filter { !$0.isDirectory && Self.imageExtensions.contains($0.pathExtension) }
    }

    /// 只在归档内容、搜索词或排序变化时重建派生数据，进度回调不再触发 O(n) 重算。
    private func refreshDerivedData() {
        let entries = snapshot.visibleEntries
        let currentQuery = query
        cachedNodes = Self.buildNodes(from: entries, query: currentQuery, sortOrder: sortOrder)
        cachedCollectEntries = Self.buildCollectEntries(from: entries, query: currentQuery, sortOrder: sortOrder)
        cachedImageEntries = Self.buildImageEntries(from: entries)
    }

    var body: some View {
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
        .onAppear { refreshExtractionPlan() }
        .onChange(of: snapshot.url) { _, _ in
            selectedID = nil
            searchText = ""
            thumbnails.clear()
            selectInitialEntry()
            refreshExtractionPlan()
            refreshDerivedData()
        }
        .onChange(of: model.settings.defaultDestination) { _, _ in refreshExtractionPlan() }
        .onChange(of: model.settings.customDestination) { _, _ in refreshExtractionPlan() }
        .onChange(of: searchText) { _, _ in refreshDerivedData() }
        .onChange(of: sortOrder) { _, _ in refreshDerivedData() }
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
        .sheet(item: $extractionPlan) { plan in
            ExtractionConfirmationView(plan: plan)
        }
        .sheet(isPresented: $showChecksum) {
            ChecksumView(result: model.checksumResult)
        }
        .sheet(isPresented: $showSlideshow) {
            ArchiveSlideshowView(entries: imageEntries, restoreEntry: selectedEntry, model: model, previewStore: previewStore)
        }
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            Button(action: openArchive) {
                Label("打开", systemImage: "folder")
            }
            Button(action: { model.showNewArchive = true }) {
                Label("新建", systemImage: "plus")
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
                    Text("平铺文件")
                }
                .foregroundStyle(isCollectMode ? Color.accentColor : Color.primary)
            }
            .buttonStyle(.bordered)
            .accessibilityAddTraits(isCollectMode ? .isSelected : [])
            .help("平铺显示全部文件")
            Picker("视图", selection: $viewMode) {
                Image(systemName: "list.bullet").tag(BrowserViewMode.list)
                Image(systemName: "square.grid.2x2").tag(BrowserViewMode.icons)
            }
            .pickerStyle(.segmented)
            // 工具栏里给分段控件留的宽度不够放下“视图”二字，会挤成竖排；直接隐藏文字标签。
            .labelsHidden()
            // 固定按内容宽度渲染，避免外层 frame 预留空白把两侧间距撑成两倍。
            .fixedSize()
            .help("切换列表 / 图标视图")
            .accessibilityLabel("视图")
            Button { showSlideshow = true } label: {
                Label("幻灯片", systemImage: "play.rectangle")
            }
            .buttonStyle(.bordered)
            .disabled(imageEntries.isEmpty)
            .accessibilityLabel("图片幻灯片")
            Text(snapshot.format.displayName)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 8)
                .frame(height: 24)
                .background(.quaternary, in: Capsule())
            if snapshot.isEncrypted {
                Label("已加密", systemImage: "lock.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            Menu("校验") {
                Button("测试完整性") { model.testCurrentArchive() }
                Button("计算 SHA-256 / CRC32") {
                    model.checksumCurrentArchive()
                    showChecksum = true
                }
                if model.checksumResult != nil {
                    Button("查看校验结果") { showChecksum = true }
                }
            }
            .disabled(model.activeOperation != nil)
            Button(action: presentExtractionPlan) {
                Label("解压…", systemImage: "arrow.down.to.line")
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.isExtracting)
            Button(action: { model.showSettings = true }) {
                Image(systemName: "gearshape")
            }
            .accessibilityLabel("设置")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("搜索文件或路径", text: $searchText)
                    .textFieldStyle(.plain)
                if !searchText.isEmpty {
                    Button(action: { searchText = "" }) {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("清除搜索")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            HStack {
                Text("\(snapshot.fileCount) 个文件 · \(snapshot.directoryCount) 个文件夹")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("排序", selection: $sortOrder) {
                    Text("名称").tag(ArchiveSortOrder.name)
                    Text("大小").tag(ArchiveSortOrder.size)
                    Text("修改时间").tag(ArchiveSortOrder.date)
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
                    ContentUnavailableView("没有匹配项", systemImage: "magnifyingglass", description: Text("试试其他关键词"))
                } else if viewMode == .icons {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), spacing: 12)], spacing: 14) {
                            ForEach(collectEntries) { entry in
                                Button { selectedID = entry.id } label: {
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
                    List(selection: $selectedID) {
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
            } else if nodes.isEmpty {
                ContentUnavailableView("没有匹配项", systemImage: "magnifyingglass", description: Text("试试其他关键词"))
            } else if viewMode == .icons {
                iconGrid(for: nodes)
            } else {
                List(selection: $selectedID) {
                    ForEach(nodes) { node in
                        OutlineGroup(node, id: \.id, children: \.childNodes) { item in
                            ArchiveRow(
                                entry: item.entry,
                                query: query,
                                thumbnail: selectedID == item.id ? thumbnails.image : nil
                            )
                                .tag(item.id)
                                .contentShape(Rectangle())
                                .onTapGesture(count: 2) { openEntry(item.entry) }
                                .contextMenu { entryContextMenu(for: item.entry) }
                        }
                    }
                }
                .listStyle(.sidebar)
            }
        }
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
                        ContentUnavailableView("无法预览", systemImage: "exclamationmark.triangle", description: Text(error))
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
                                ProgressView("正在打开…")
                                    .padding(12)
                                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    } else {
                        ContentUnavailableView("没有预览", systemImage: "eye.slash", description: Text("双击文件可用系统应用打开，或解压后打开"))
                    }
                }
            } else {
                ContentUnavailableView("选择一个文件", systemImage: "cursorarrow.click", description: Text("内容会在这里预览，不会自动解压"))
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
                    Text("路径").foregroundStyle(.secondary)
                    Text(entry.path).textSelection(.enabled)
                }
                GridRow {
                    Text("直接子项").foregroundStyle(.secondary)
                    Text("\(visibleEntries.filter { $0.parentPath == entry.path }.count)")
                }
            }
            Spacer()
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func iconGrid(for nodes: [ArchiveNode]) -> some View {
        let entries = nodes.flatMap(Self.flattenedEntries)
        return ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), spacing: 12)], spacing: 14) {
                ForEach(entries) { entry in
                    Button { selectedID = entry.id } label: {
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

    private func openEntry(_ entry: ArchiveEntry) {
        guard !entry.isDirectory else { return }
        selectedID = entry.id
        model.openEntry(entry)
    }

    @ViewBuilder
    private func entryContextMenu(for entry: ArchiveEntry) -> some View {
        if !entry.isDirectory {
            Button("打开") { openEntry(entry) }
                .disabled(model.isOpeningEntry)
        }
        Button("复制路径") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(entry.path, forType: .string)
        }
    }

    private static func flattenedEntries(_ node: ArchiveNode) -> [ArchiveEntry] {
        [node.entry] + node.children.flatMap(flattenedEntries)
    }

    private var statusBar: some View {
        HStack(spacing: 12) {
            if let operation = model.activeOperation {
                ProgressView(value: operation.progress).frame(width: 90)
                Text("\(operation.kind.displayName) \(Int(operation.progress * 100))%")
                if let eta = operation.estimatedSecondsRemaining, eta > 0 {
                    Text("剩余 \(Duration.seconds(eta).formatted(.units(allowed: [.minutes, .seconds], width: .narrow)))")
                        .foregroundStyle(.secondary)
                }
                if model.waitingOperationCount > 0 {
                    Text("队列 \(model.waitingOperationCount + 1)").foregroundStyle(.secondary)
                }
                Button("取消") { model.cancelOperation(operation.id) }
            } else if let result = model.extractionResult {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text("已解压到 \(result.finalURL.path)")
                    .lineLimit(1)
                Button("在 Finder 中显示") { model.reveal(result.finalURL) }
            } else if let plan = plannedExtraction {
                Image(systemName: "arrow.down.right.arrow.up.left")
                Text(plan.summary)
            } else {
                Text(ByteCountFormatter.string(fromByteCount: Int64(snapshot.uncompressedSize), countStyle: .file))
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
        guard selectedID == nil else { return }
        let entry = visibleEntries.first(where: { !$0.isDirectory }) ?? visibleEntries.first
        selectedID = entry?.id
    }

    private func openArchive() {
        if let url = FileDialogs.chooseArchive() { model.open(url) }
    }

    private func presentExtractionPlan() {
        do {
            let plan = try model.makeExtractionPlan()
            plannedExtraction = plan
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
                    Label("打开", systemImage: "arrow.up.forward.app")
                }
                .disabled(isOpening)
                .help("用系统默认应用打开（无需整包解压）")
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
            Text("校验结果").font(.title2.bold())
            if let result {
                LabeledContent("文件大小") {
                    Text(ByteCountFormatter.string(fromByteCount: Int64(result.byteCount), countStyle: .file))
                }
                ForEach(result.orderedValues.map {
                    ChecksumDisplay(id: $0.0.rawValue, title: $0.0.displayName, value: $0.1.uppercased())
                }) { item in
                    checksumRow(item.title, item.value)
                }
            } else {
                ProgressView("正在计算…")
            }
            HStack {
                Spacer()
                Button("完成") { dismiss() }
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
            Button("复制") {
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
                Text(currentEntry?.name ?? "图片幻灯片")
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
                Text("\(currentIndex + 1) / \(entries.count)")
                    .foregroundStyle(.secondary)
                Button("完成") { dismiss() }
            }
            .padding(16)
            Divider()
            ZStack {
                if previewStore.isLoading {
                    ProgressView("正在加载图片…")
                } else if let error = previewStore.errorMessage {
                    ContentUnavailableView("无法显示图片", systemImage: "photo.badge.exclamationmark", description: Text(error))
                } else if let url = previewStore.previewURL {
                    QuickLookPreviewView(url: url)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black)
            Divider()
            HStack {
                Button("上一张") { move(by: -1) }
                    .disabled(currentIndex == 0)
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("下一张") { move(by: 1) }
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

private enum ArchiveSortOrder {
    case name, size, date
}

private extension BrowserView {
    static let imageExtensions: Set<String> = [
        "jpg", "jpeg", "png", "gif", "heic", "heif", "webp", "tiff", "tif", "bmp", "pdf"
    ]

    /// 位图走 NSImageView 等比预览；PDF 保留 QuickLook 以支持翻页。
    static let rasterImageExtensions: Set<String> = imageExtensions.subtracting(["pdf"])
}

private struct ArchiveNode: Identifiable {
    let id: String
    let entry: ArchiveEntry
    let children: [ArchiveNode]

    var childNodes: [ArchiveNode]? { children.isEmpty ? nil : children }

    func sorted(by order: ArchiveSortOrder) -> ArchiveNode {
        let sortedChildren = children.map { $0.sorted(by: order) }.sorted { lhs, rhs in
            switch order {
            case .name: lhs.entry.name.localizedStandardCompare(rhs.entry.name) == .orderedAscending
            case .size: lhs.entry.size >= rhs.entry.size
            case .date: (lhs.entry.modifiedDate ?? .distantPast) >= (rhs.entry.modifiedDate ?? .distantPast)
            }
        }
        return ArchiveNode(id: id, entry: entry, children: sortedChildren)
    }

    func filtered(by query: String) -> ArchiveNode? {
        if entry.path.localizedCaseInsensitiveContains(query) { return self }
        let matches = children.compactMap { $0.filtered(by: query) }
        return matches.isEmpty ? nil : ArchiveNode(id: id, entry: entry, children: matches)
    }
}

private enum ArchiveNodeBuilder {
    static func build(from entries: [ArchiveEntry]) -> [ArchiveNode] {
        var records: [String: (entry: ArchiveEntry, children: Set<String>)] = [:]
        for entry in entries {
            records[entry.path] = (entry, [])
        }

        for entry in entries {
            let components = entry.pathComponents
            guard components.count > 1 else { continue }
            for index in 1..<components.count {
                let parentPath = components[0..<index].joined(separator: "/")
                if records[parentPath] == nil {
                    records[parentPath] = (ArchiveEntry(path: parentPath, isDirectory: true, size: 0), [])
                }
            }
        }

        var childrenByParent: [String: [String]] = [:]
        for path in records.keys {
            let parent = records[path]!.entry.parentPath
            childrenByParent[parent ?? "", default: []].append(path)
        }

        func buildNode(_ path: String) -> ArchiveNode {
            let record = records[path]!
            let children = (childrenByParent[path] ?? []).sorted {
                records[$0]!.entry.name.localizedStandardCompare(records[$1]!.entry.name) == .orderedAscending
            }.map(buildNode)
            return ArchiveNode(id: path, entry: record.entry, children: children)
        }

        return (childrenByParent[""] ?? []).sorted {
            records[$0]!.entry.name.localizedStandardCompare(records[$1]!.entry.name) == .orderedAscending
        }.map(buildNode)
    }
}

struct ExtractionConfirmationView: View {
    @EnvironmentObject private var model: AppModel
    let plan: ExtractionPlan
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

    private var hasFileCollision: Bool {
        effectivePlan.layout == .singleFile && FileManager.default.fileExists(atPath: effectivePlan.targetURL.path)
    }

    private func chooseDestination() {
        guard let url = FileDialogs.chooseDestinationDirectory(
            title: "选择解压位置",
            startingAt: effectiveDestination
        ) else { return }
        // 选回默认位置时清掉临时覆盖，避免误显示为“已修改”。
        destinationOverride = url.standardizedFileURL == plan.destinationDirectory.standardizedFileURL ? nil : url
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 8) {
                Text("确认解压")
                    .font(.title2.bold())
                Text(effectivePlan.summary)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("目标位置")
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

                    Button("选择…") { chooseDestination() }
                        .focused($focusedField, equals: .destination)
                    if destinationOverride != nil {
                        Button("默认") { destinationOverride = nil }
                            .help("恢复设置中的默认位置")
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
                            || focusedField == .windowsSafe {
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
                        Text("解压选项")
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 2)
                }
                .buttonStyle(.plain)
                .focused($focusedField, equals: .options)
                .accessibilityLabel("解压选项")
                .accessibilityValue(isExtractionOptionsExpanded ? "已展开" : "已折叠")
                .accessibilityAddTraits(.isButton)

                if isExtractionOptionsExpanded {
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle("跳过空文件夹", isOn: $extractionOptions.skipEmptyDirectories)
                            .focused($focusedField, equals: .skipEmpty)
                        Toggle("平铺目录（保留外层目标文件夹）", isOn: $extractionOptions.flattenDirectories)
                            .focused($focusedField, equals: .flatten)
                        Toggle("使用 Windows 安全文件名", isOn: $extractionOptions.windowsSafeNames)
                            .focused($focusedField, equals: .windowsSafe)
                    }
                    .padding(.top, 6)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }

            if hasFileCollision {
                VStack(alignment: .leading, spacing: 8) {
                    Label("目标文件已存在", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                    Picker("冲突处理", selection: $collisionPolicy) {
                        Text("保留两者").tag(ArchiveExtractor.CollisionPolicy.keepBoth)
                        Text("替换（原文件移到废纸篓）").tag(ArchiveExtractor.CollisionPolicy.replace)
                    }
                    .pickerStyle(.radioGroup)
                    .focused($focusedField, equals: .collisionKeepBoth)
                }
            } else if FileManager.default.fileExists(atPath: effectivePlan.targetURL.path) {
                Label("目标已存在，将自动使用“名称 2”等新名称，不覆盖现有内容。", systemImage: "info.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .focused($focusedField, equals: .cancel)
                Button("解压") {
                    let destination = destinationOverride
                    dismiss()
                    model.extract(
                        collisionPolicy: collisionPolicy,
                        options: extractionOptions,
                        destinationDirectory: destination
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
