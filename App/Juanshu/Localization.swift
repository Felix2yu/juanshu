import Foundation

public enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case zhHans
    case en

    public var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system: "跟随系统"
        case .zhHans: "简体中文"
        case .en: "English"
        }
    }
}

/// 界面文本双语映射：键为简体中文原文，英文模式下直接查表替换。
/// 这样无需拆散大量 SwiftUI 字面量，也能在运行时即时切换语言。
enum L10n {
    private final class LanguageBox: @unchecked Sendable {
        let lock = NSLock()
        var value: AppLanguage = .system
    }

    private static let box = LanguageBox()

    static var current: AppLanguage {
        get {
            box.lock.lock()
            defer { box.lock.unlock() }
            return box.value
        }
        set {
            box.lock.lock()
            box.value = newValue
            box.lock.unlock()
        }
    }

    static func resolve(_ language: AppLanguage) -> AppLanguage {
        guard language == .system else { return language }
        let preferred = NSLocale.preferredLanguages.first?.lowercased() ?? "zh"
        return preferred.hasPrefix("zh") ? .zhHans : .en
    }

    static func text(_ key: String) -> String {
        guard resolve(current) == .en else { return key }
        return translations[key] ?? key
    }

    static let translations: [String: String] = [
        // 通用
        "卷舒": "Juanshu",
        "打开": "Open",
        "打开归档…": "Open Archive…",
        "新建": "New",
        "新建归档": "New Archive",
        "新建归档…": "New Archive…",
        "新建窗口": "New Window",
        "已智能解压到": "Smart-extracted to",
        "已压缩为": "Compressed to",
        "已打开": "Opened",
        "临时副本，编辑后不会写回归档；如需保留请另存。": "Temporary copy; edits won't be written back to the archive. Use Save As to keep them.",
        "已创建": "Created",
        "已转换": "Converted",
        "密码不正确，请重试。": "Incorrect password. Please try again.",
        "嵌套归档最多支持 4 层": "Nested archives are limited to 4 levels",
        "文件超过 1 GiB 打开限制，请解压后打开": "File exceeds the 1 GiB open limit; extract it first",
        "已保留可用文件，": "Kept usable files; ",
        "个损坏条目未能解压": "damaged entries could not be extracted",
        "无效的卷舒快捷操作链接": "Invalid Juanshu automation URL",
        "链接中没有有效的本地文件": "The URL contains no valid local files",
        "关闭归档": "Close Archive",
        "取消": "Cancel",
        "完成": "Done",
        "好": "OK",
        "设置": "Settings",
        "名称": "Name",
        "大小": "Size",
        "修改时间": "Modified",
        "路径": "Path",
        "格式": "Format",
        "默认": "Default",
        "自动": "Auto",
        "自定义": "Custom",
        "启用": "Enable",
        "规则": "Rules",
        "视图": "View",
        "工具": "Tools",
        "校验": "Verify",
        "分析": "Analyze",
        "排序": "Sort",
        "搜索": "Search",
        "复制": "Copy",
        "复制路径": "Copy Path",
        "选择…": "Choose…",
        "正在计算…": "Calculating…",
        "正在设置…": "Applying…",
        "正在打开…": "Opening…",
        "正在估算…": "Estimating…",
        "正在读取归档目录…": "Reading archive contents…",
        "无法完成操作": "Operation Failed",

        // 欢迎页与密码
        "先看清内容，再决定如何解压": "Inspect before you extract",
        "选择归档…": "Choose Archive…",
        "或将 ZIP、TAR、7z、RAR 文件拖到这里": "Or drag a ZIP, TAR, 7z or RAR file here",
        "最近打开": "Recent",
        "此归档需要密码": "Password Required",
        "密码": "Password",
        "密码仅保留在本次会话内，不会写入磁盘或日志。": "The password stays in memory for this session only and is never written to disk or logs.",

        // 浏览工具栏与侧栏
        "返回上层": "Back",
        "返回外层归档": "Back to outer archive",
        "平铺文件": "Flattened",
        "平铺显示全部文件": "Show all files flat",
        "幻灯片": "Slideshow",
        "图片幻灯片": "Photo Slideshow",
        "切换列表 / 图标视图": "Switch between list and icon view",
        "已加密": "Encrypted",
        "文件名编码：非 UTF-8 归档乱码时手动切换": "Filename encoding: switch manually if non-UTF-8 names are garbled",
        "归档内搜索…": "Search Inside Archive…",
        "与另一归档比较…": "Compare with Another Archive…",
        "转换格式…": "Convert Format…",
        "解压…": "Extract…",
        "搜索文件或路径": "Search files or paths",
        "清除搜索": "Clear search",
        "展开或折叠目录": "Expand or collapse folders",
        "展开顶层目录": "Expand top-level folders",
        "折叠全部目录": "Collapse all folders",
        "展开": "Expand",
        "折叠": "Collapse",
        "已展开": "Expanded",
        "已折叠": "Collapsed",
        "没有匹配项": "No matches",
        "试试其他关键词": "Try a different keyword",
        "选择一个文件": "Select a file",
        "内容会在这里预览，不会自动解压": "Select a file to preview it without extracting",
        "没有预览": "No preview",
        "双击文件可用系统应用打开，或解压后打开": "Double-click to open with the default app, or extract first",
        "用系统默认应用打开（无需整包解压）": "Open with default app (without full extraction)",
        "直接子项": "Direct items",
        "文件大小": "File size",
        "打开嵌套归档": "Open nested archive",
        "解压此条目…": "Extract This Item…",
        "解压选中项…": "Extract Selected…",
        "在 Finder 中显示": "Show in Finder",
        "确认解压": "Confirm Extraction",
        "目标位置": "Destination",
        "目标文件已存在": "Target file already exists",
        "目标文件夹已存在": "Target folder already exists",
        "目标已存在，将自动使用“名称 2”等新名称，不覆盖现有内容。": "Target exists; a new name will be used without overwriting existing files.",
        "冲突处理": "Conflict handling",
        "保留两者": "Keep both",
        "替换（原文件移到废纸篓）": "Replace (move original to Trash)",
        "替换（原项目移到废纸篓）": "Replace (move original to Trash)",
        "选择“替换”会先把原有项目移到废纸篓，再写入解压内容。": "Replace moves the existing item to Trash before writing extracted files.",
        "恢复设置中的默认位置": "Restore default destination",
        "解压选项": "Extraction options",
        "跳过空文件夹": "Skip empty folders",
        "平铺目录（保留外层目标文件夹）": "Flatten folders (keep destination folder)",
        "使用 Windows 安全文件名": "Windows-safe filenames",
        "抢救损坏归档（保留可用文件）": "Salvage damaged archive (keep good files)",
        "解压": "Extract",
        "上一张": "Previous",
        "下一张": "Next",
        "无法显示图片": "Cannot Display Image",
        "正在加载图片…": "Loading image…",
        "无法预览": "Cannot Preview",

        // 校验与分析
        "测试完整性": "Test Integrity",
        "计算 SHA-256 / CRC32": "Compute SHA-256 / CRC32",
        "查看校验结果": "View Checksum",
        "校验结果": "Checksum",
        "条目哈希清单": "Entry Hash List",
        "归档内搜索": "Search Inside Archive",
        "关键词或正则表达式": "Keyword or regular expression",
        "正则表达式": "Regular expression",
        "区分大小写": "Case sensitive",
        "逐条流式扫描归档内的文本文件，不解压整包。": "Streams text entries in place without extracting the whole archive.",
        "没有匹配": "No matches",
        "换个关键词或调整搜索选项": "Try another keyword or adjust options",
        "匹配内容": "Matches",
        " · 已截断": " · truncated",
        "编码:": "Encoding:",
        "只能压缩一个文件，不支持文件夹与密码。": "can only compress a single file; folders and passwords are not supported.",
        "不支持加密；需要加密请改用 ZIP 或 7z。": "does not support encryption; use ZIP or 7z instead.",
        "归档差异": "Archive Diff",
        "正在比较两个归档…": "Comparing archives…",
        "正在计算条目哈希…": "Computing entry hashes…",
        "转换归档格式": "Convert Archive Format",
        "目标格式": "Target format",
        "输出位置": "Output location",
        "转换": "Convert",
        "选择要比较的归档": "Choose archive to compare",
        "选择解压位置": "Choose extraction destination",
        "选择位置并创建": "Choose location and create",

        // 新建归档
        "归档名称": "Archive name",
        "预设": "Preset",
        "高级选项": "Advanced options",
        "尚未选择文件": "No files selected",
        "文件或文件夹都可以": "Files and folders are both supported",
        "包含的文件": "Included files",
        "压缩级别": "Compression level",
        "固实压缩": "Solid compression",
        "线程": "Threads",
        "分卷大小": "Volume size",
        "不分卷": "No splitting",
        "块大小": "Block size",
        "字典大小": "Dictionary size",
        "字节，如 10485760 或 10 MiB": "Bytes, e.g. 10485760 or 10 MiB",
        "使用密码加密": "Encrypt with password",
        "同时加密文件名": "Encrypt filenames too",
        "TAR 不提供加密。": "TAR does not support encryption.",
        "密码仅保留在本次会话内": "Password is kept in this session only",
        "创建后测试完整性": "Test integrity after creation",
        "创建清单": "Creation summary",
        "自动排除 macOS / Windows 元数据与隐私文件": "Automatically exclude macOS / Windows metadata and private files",
        "包括 .DS_Store、._*、__MACOSX、Thumbs.db、desktop.ini、.Trashes 等。": "Includes .DS_Store, ._*, __MACOSX, Thumbs.db, desktop.ini, .Trashes, etc.",
        "添加排除规则": "Add exclusion rule",
        "删除过滤规则": "Remove filter rule",
        "无法读取所选文件，请检查权限或文件类型。": "Cannot read the selected files; check permissions or file type.",

        // 设置与 Finder 引导
        "默认归档格式": "Default archive format",
        "默认压缩级别": "Default compression level",
        "默认输出位置": "Default output location",
        "文件名编码": "Filename encoding",
        "单文件预览上限": "Single-file preview limit",
        "解压完成后在 Finder 中显示": "Reveal in Finder after extraction",
        "任务完成或失败时发送桌面通知": "Desktop notifications for completed or failed tasks",
        "操作失败": "Operation failed",
        "已完成": "Completed",
        "压缩包旁边": "Beside archive",
        "下载文件夹": "Downloads",
        "桌面": "Desktop",
        "自选文件夹": "Custom folder",
        "尚未选择文件夹": "No folder selected",
        "自动检测": "Auto-detect",
        "UTF-8": "UTF-8",
        "GB18030 / GBK": "GB18030 / GBK",
        "Big5": "Big5",
        "Shift-JIS": "Shift-JIS",
        "EUC-KR": "EUC-KR",
        "Windows-1252": "Windows-1252",
        "Windows-1251": "Windows-1251",
        "仅单个文件": "Single file only",
        "支持加密": "Encryption",
        "可调字典": "Adjustable dictionary",
        "可调块大小": "Adjustable block size",
        "支持分卷": "Split volumes",
        "纯打包，不压缩": "Store only, no compression",
        "不适用": "N/A",
        "外观": "Appearance",
        "跟随系统": "System",
        "浅色": "Light",
        "深色": "Dark",
        "界面语言": "Language",
        "简体中文": "Simplified Chinese",
        "English": "English",
        "会话密码": "Session passwords",
        "清空会话密码": "Clear Session Passwords",
        "本次会话记住的密码仅保存在内存中，退出应用即清零。": "Passwords remembered in this session stay in memory only and are wiped on quit.",
        "已记住": "Remembered",
        "Finder 打开方式": "Finder Integration",
        "一键将 21 种归档格式的默认打开方式设为卷舒：ZIP、TAR、Gzip/Bzip2/XZ/Zstandard 及其复合 tar，以及 7z、RAR、LZMA、CAB、LZH、ISO、DMG、XAR、WIM、CPIO、Z。": "Set Juanshu as the default opener for 21 archive formats: ZIP, TAR, Gzip/Bzip2/XZ/Zstandard and their tar variants, plus 7z, RAR, LZMA, CAB, LZH, ISO, DMG, XAR, WIM, CPIO and Z.",
        "一键设为卷舒打开": "Set Juanshu as Default",
        "已关联全部格式": "All formats associated",
        "覆盖扩展名：zip、tar、gz、tgz、bz2、tbz2、xz、txz、zst、tzst、lzma、7z、rar、cab、lzh、iso、dmg、xar、wim、cpio、Z": "Extensions: zip, tar, gz, tgz, bz2, tbz2, xz, txz, zst, tzst, lzma, 7z, rar, cab, lzh, iso, dmg, xar, wim, cpio, Z",
        "已将全部支持的归档格式设为默认用卷舒打开。": "All supported archive formats now open with Juanshu by default.",
        "查看 Finder 打开方式引导": "View Finder setup guide",
        "让 Finder 双击直接打开卷舒": "Open archives in Juanshu from Finder",
        "这只更改你自己的“打开方式”偏好，卷舒不会静默修改系统设置。": "This only changes your own Open With preference; Juanshu never modifies system settings silently.",
        "在 Finder 中右键任意 ZIP、TAR、7z 或 RAR 文件，选择“显示简介”。": "Right-click any ZIP, TAR, 7z or RAR file in Finder and choose Get Info.",
        "展开“打开方式”，从列表中选择“卷舒”。": "Expand Open With and select Juanshu.",
        "点击“全部更改”。以后同类文件双击时会先进入卷舒预览，不会自动解压。": "Click Change All. Future double-clicks open the archive in Juanshu for preview without extracting.",
        "随时可以在文件的“显示简介”中改回其他应用。": "You can switch back to another app in Get Info at any time.",
        "以后再说": "Not now",
        "知道了": "Got it",
        // 批量单独压缩、打开安全、密码弹窗与设置分组
        "通用": "General",
        "解压与输出": "Extraction & Output",
        "预览": "Preview",
        "完成与通知": "Completion & Notifications",
        "分别压缩": "Compress Separately",
        "项": "items",
        "个归档": "archives",
        "跳过": "Skipped",
        "失败": "Failed",
        "已解压": "Extracted",
        "部分项目未能压缩：": "Some items could not be compressed:",
        "归档已存在": "Archive Already Exists",
        "“%@”已存在。要替换、跳过，还是取消剩余项目？": "“%@” already exists. Replace it, skip it, or cancel the remaining items?",
        "替换": "Replace",
        "取消剩余": "Cancel Remaining",
        "自动编号": "Auto-number",
        "询问": "Ask",
        "每个选中项分别创建独立归档": "Create a separate archive for each selected item",
        "目标归档已存在时": "When the target archive exists",
        "每个文件或文件夹各自生成一个归档；单项失败不会中断其余项目。": "Each file or folder gets its own archive; one failure does not stop the rest.",
        "选择目标文件夹并创建": "Choose Folder and Create",
        "选择分别压缩的目标文件夹": "Choose Destination Folder for Separate Archives",
        "确认打开可能危险的文件？": "Open a potentially dangerous file?",
        "该文件可能是可执行程序或脚本，打开后可能修改系统设置或数据。仅在确认来源可信时才继续。": "This file may be an executable or script that could change system settings or data. Continue only if you trust its source.",
        "仍然打开": "Open Anyway",
        "临时目录可用空间不足，无法打开此文件；请先解压到其他位置。": "Not enough free space in the temporary folder to open this file. Extract it to another location first.",
        "找不到桌面文件夹": "Desktop folder not found",
        "右侧归档需要密码": "The right archive requires a password",
        "比较": "Compare",
        "从会话密码中选择": "Choose from Session Passwords",
        "本次会话没有记住的密码": "No passwords remembered in this session",
        "全部支持的归档格式此前已关联为卷舒打开。": "All supported archive formats were already set to open with Juanshu.",
        "已将 %d 种格式设为默认用卷舒打开，另有 %d 种此前已关联。": "Set %d formats to open with Juanshu by default; %d were already set.",
        "点选可回填，仍可编辑": "Click to fill; you can still edit it",
    ]
}

func L(_ key: String) -> String { L10n.text(key) }
