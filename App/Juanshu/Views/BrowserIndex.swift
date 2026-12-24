import Foundation
import ArchiveCore

/// 扁平化的目录树行：List 只渲染视口内的行，避免 OutlineGroup 对整棵树递归建视图。
struct BrowserRow: Identifiable, Sendable {
    let id: String
    let entry: ArchiveEntry
    let depth: Int
    let hasChildren: Bool
}

/// 后台一次性构建的浏览索引；主线程只负责绑定与渲染。
struct BrowserIndex: Sendable {
    struct Counters: Sendable {
        let fileCount: Int
        let directoryCount: Int
        let uncompressedSize: UInt64
    }

    let rows: [BrowserRow]
    let childrenByParent: [String: [ArchiveEntry]]
    let iconEntries: [ArchiveEntry]
    let collectEntries: [ArchiveEntry]
    let imageEntries: [ArchiveEntry]
    let counters: Counters
    let generation: UUID

    static let empty = BrowserIndex(
        rows: [],
        childrenByParent: [:],
        iconEntries: [],
        collectEntries: [],
        imageEntries: [],
        counters: Counters(fileCount: 0, directoryCount: 0, uncompressedSize: 0),
        generation: UUID()
    )

    /// 在后台线程构建扁平索引。查询时只展开匹配路径的祖先，搜索结果仍保持目录上下文。
    static func build(
        entries: [ArchiveEntry],
        query: String,
        sortOrder: BrowserSortOrder,
        expandedPaths: Set<String>,
        generation: UUID
    ) -> BrowserIndex {
        let visible = entries.filter { !$0.isMetadata }
        var entriesByPath: [String: ArchiveEntry] = [:]
        entriesByPath.reserveCapacity(visible.count * 2)
        for entry in visible { entriesByPath[entry.path] = entry }

        // 补齐 7zz 列表未显式输出的中间目录，保持目录层级完整。
        var childrenByParent: [String: [ArchiveEntry]] = [:]
        for entry in visible {
            let components = entry.pathComponents
            guard components.count > 1 else { continue }
            for index in 1..<components.count {
                let parent = components[0..<index].joined(separator: "/")
                if entriesByPath[parent] == nil {
                    entriesByPath[parent] = ArchiveEntry(path: parent, isDirectory: true, size: 0)
                }
            }
        }
        for entry in entriesByPath.values {
            childrenByParent[entry.parentPath ?? "", default: []].append(entry)
        }
        // 预计算名称排序键：排序比较次数为 O(n log n)，逐次调用 entry.name 会造成明显开销。
        var nameByPath: [String: String] = [:]
        nameByPath.reserveCapacity(entriesByPath.count)
        for path in entriesByPath.keys { nameByPath[path] = ArchiveEntry.name(for: path) }
        let compareEntries: (ArchiveEntry, ArchiveEntry) -> Bool = { lhs, rhs in
            switch sortOrder {
            case .name: nameByPath[lhs.path]! < nameByPath[rhs.path]!
            case .size: lhs.size >= rhs.size
            case .date: (lhs.modifiedDate ?? .distantPast) >= (rhs.modifiedDate ?? .distantPast)
            }
        }
        childrenByParent = Dictionary(uniqueKeysWithValues: childrenByParent.map {
            ($0.key, $0.value.sorted(by: compareEntries))
        })

        let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let rows: [BrowserRow]
        if normalizedQuery.isEmpty {
            rows = flatten(
                entriesByPath: entriesByPath,
                childrenByParent: childrenByParent,
                expandedPaths: expandedPaths,
                allowedPaths: nil,
                forceExpanded: []
            )
        } else {
            var matchingPaths = Set<String>()
            var forceExpanded = Set<String>()
            for entry in visible where entry.path.localizedCaseInsensitiveContains(normalizedQuery) {
                matchingPaths.insert(entry.path)
                var components = entry.pathComponents
                while components.count > 1 {
                    components.removeLast()
                    let ancestor = components.joined(separator: "/")
                    matchingPaths.insert(ancestor)
                    forceExpanded.insert(ancestor)
                }
            }
            rows = flatten(
                entriesByPath: entriesByPath,
                childrenByParent: childrenByParent,
                expandedPaths: expandedPaths,
                allowedPaths: matchingPaths,
                forceExpanded: forceExpanded
            )
        }

        let icons = visible.filter {
            normalizedQuery.isEmpty || $0.path.localizedCaseInsensitiveContains(normalizedQuery)
        }.sorted(by: compareEntries)
        let collect = icons.filter { !$0.isDirectory }

        let images = visible.filter {
            !$0.isDirectory && BrowserIndex.imageExtensions.contains($0.pathExtension)
        }

        var fileCount = 0
        var directoryCount = 0
        var size: UInt64 = 0
        for entry in visible {
            if entry.isDirectory { directoryCount += 1 } else { fileCount += 1; size += entry.size }
        }

        return BrowserIndex(
            rows: rows,
            childrenByParent: childrenByParent,
            iconEntries: icons,
            collectEntries: collect,
            imageEntries: images,
            counters: Counters(fileCount: fileCount, directoryCount: directoryCount, uncompressedSize: size),
            generation: generation
        )
    }

    private static func flatten(
        entriesByPath: [String: ArchiveEntry],
        childrenByParent: [String: [ArchiveEntry]],
        expandedPaths: Set<String>,
        allowedPaths: Set<String>?,
        forceExpanded: Set<String>
    ) -> [BrowserRow] {
        var result: [BrowserRow] = []
        // 显式栈代替递归，避免深层目录造成调用栈溢出。
        var stack: [(path: String, depth: Int)] = []
        for root in (childrenByParent[""] ?? []).reversed() {
            stack.append((root.path, 0))
        }
        while let current = stack.popLast() {
            if let allowedPaths, !allowedPaths.contains(current.path) { continue }
            guard let entry = entriesByPath[current.path] else { continue }
            let children = childrenByParent[current.path] ?? []
            result.append(BrowserRow(id: entry.id, entry: entry, depth: current.depth, hasChildren: !children.isEmpty))
            let shouldExpand = !children.isEmpty && (
                expandedPaths.contains(current.path) || forceExpanded.contains(current.path)
            )
            if shouldExpand {
                for child in children.reversed() {
                    stack.append((child.path, current.depth + 1))
                }
            }
        }
        return result
    }

    static let imageExtensions: Set<String> = [
        "jpg", "jpeg", "png", "gif", "heic", "heif", "webp", "tiff", "tif", "bmp", "pdf"
    ]
}

enum BrowserSortOrder: Hashable, Sendable {
    case name, size, date
}
