# AGENTS.md（卷舒 / juanshu）

跨仓库契约以 `Felix2yu/.github` 为准，尤其是 `docs/code-style.md`、`docs/makefile.md`、
`docs/repo-baseline.md`、`docs/dependabot.md`。本仓是自研 Swift 应用，登记名 `juanshu`，`lang=swift`。

## 项目概览

卷舒是 macOS 本地归档工具（macOS 27+，XcodeGen 工程 + 三个本地 Swift 包）：浏览/解压/新建/转换压缩包，
归档内检索、条目哈希、差异比较，以及 Finder 右键、Quick Look、Spotlight、CLI 与 MCP stdio 服务。
工程事实来源是 `project.yml`；生成的 `Juanshu.xcodeproj` 入库，但由 `scripts/normalize-project.py`
规范化顺序。构建只产 ad-hoc 签名版本（自用，不做公证与分发）。无 Docker 镜像：`docker` 目标按
`NO_DOCKER` 豁免；CI 走 `xcode-27` runner（自建 `.github/workflows/ci.yml`），`ci_exempt` 已登记。

## 目录

- `project.yml` + `Juanshu.xcodeproj/`：工程定义与生成工程（改动只改 `project.yml`，再重新生成并规范化）
- `App/Juanshu/`：主应用 卷舒（含 `CLI/`、`Intents/`、`Views/`）
- `App/SpotlightImporter/`、`App/QuickLookExtension/`、`App/FinderExtension/`：系统扩展与导入器
- `App/Resources/`：资源与随包 `Tools/7zz`（二进制入库，由 `check-7zz.yml` 跟踪更新）
- `Packages/ArchiveCore/`：归档格式识别、读写与列表核心
- `Packages/ArchiveEngine/`：7zz 进程与内置流式过滤器（zstd/LZ4/Brotli/LZFSE）
- `Packages/PreviewKit/`：预览与缩略图
- `scripts/build.sh`：构建脚本（xcodegen → 规范化工程 → xcodebuild Release）；`scripts/install.sh`：重签并安装
- `.swift-format` / `.editorconfig` / `.gitattributes`：格式基线，由 `Felix2yu/.github` 分发，**禁止手改**
- `Makefile`：统一命令入口

## 命令

```bash
make build        # CONFIGURATION=Release ./scripts/build.sh（生成工程并 ad-hoc 构建 卷舒.app）
make dev          # 构建后打开 .build/derived/Build/Products/$(CONFIGURATION)/卷舒.app
make test         # 依次运行 ArchiveCore / ArchiveEngine / PreviewKit 三个包的测试（scratch-path 在 .build/swiftpm）
make lint         # 编译期类型检查（同 build）
make lint-strict  # 追加 xcrun swift-format lint -r --strict <源码目录>
make fmt          # xcrun swift-format format -i -r <源码目录>
make build CONFIGURATION=Debug   # 调试构建
make clean        # 删除 .build 与 DerivedData
```

- 构建需要完整 Xcode（仅 Command Line Tools 不足以编 App）与 XcodeGen（CI 固定 `XCODEGEN_VERSION`）。
- 不要把三个包的测试产物留在包目录：`make test` 用 `.build/swiftpm/<包>` 作 scratch-path。
- 改动 `project.yml` 后必须跑 `xcodegen generate` 与 `python3 scripts/normalize-project.py Juanshu.xcodeproj/project.pbxproj`，
  并提交生成的工程改动（CI 会校验 `Juanshu.xcodeproj` 与 `project.yml` 一致）。
- 统一用 `xcrun swift-format`，不要用 `command -v swift-format` 判空。

## Swift 代码约定

- 缩进 4 空格、行宽 120；`NeverForceUnwrap` / `NeverUseForceTry` / `NeverUseImplicitlyUnwrappedOptionals` 已启用。
- 归档密码只通过 stdin 送给 7zz，不得出现在命令行参数、日志或文件里；会话密码库只驻留内存，退出/清零时覆写字节。
- 归档修改（删除/重命名/增删条目）必须在同目录临时副本上完成后原子替换原归档；失败保持原文件不变。
- 相对符号链接按链接保留，绝对路径或越出归档根的链接必须拒绝；不要把这条安全检查放宽。
- 文件/路径处理优先用 `URL` 与 `FileManager` 的 API，避免 shell 拼接；面向用户的错误说明「哪个归档、什么问题、怎么办」。
- 临时文件与预览缓存有空间/字节预算约束，改缓存策略时同步核对相关测试。

## 改动后自查

1. `make build`
2. `make test`
3. 改到 `project.yml` 时确认 `git diff -- Juanshu.xcodeproj` 仅包含预期生成结果（先跑规范化脚本）
4. 新增/修改的 Swift 文件：`xcrun swift-format lint -r --strict <源码目录>` 不应新增告警
5. 在 `~/Git/.github` 下跑 `python3 scripts/check-repo-hygiene.py juanshu` 与
   `python3 scripts/check-repo-baseline.py juanshu` 保持全绿

## 不要做

- 不要手改 `.swift-format` / `.editorconfig` / `.gitattributes`，也不要绕过 `project.yml` 直接手改 `.xcodeproj`。
- 不要提交 `.build/`、`DerivedData/`、`*.app`、`*.xcuserstate`、`Packages/*/build`。
- 不要把真实密码、个人路径或用户归档写进仓库与测试；不要用命令行参数传递密码。
- 不要把 ad-hoc 构建称为「可分发」：本仓产物只自用，对外分发需要 Developer ID + 公证（见 `README.md`）。
