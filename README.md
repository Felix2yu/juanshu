# 卷舒

macOS 本地归档工具：浏览归档内容、整包或选中条目解压、新建与转换压缩包，并提供归档内检索、条目哈希与差异比较、Finder / Quick Look / Spotlight 集成、命令行工具与 MCP stdio 服务。

## 构建（仅自用）

```bash
./scripts/build.sh
```

脚本产出 ad-hoc 签名的 `卷舒.app`，设置 `CONFIGURATION=Debug` 可构建调试版。需要完整 Xcode（仅 Command Line Tools 不足以构建 App）。

图标校验（读取 `Contents.json` 核对 10 个 PNG 的尺寸）：`python3 scripts/appicon.py`；从 1024×1024 源图重新生成：`python3 scripts/appicon.py --generate 源图.png`，可用 `--optical-16 光学优化源图.png` 为 16pt 小尺寸图标提供独立的光学变体源图。

## 安装（仅自用）

```bash
./scripts/install.sh
```

脚本会构建、用本机 Apple Development 证书重签、安装到 `/Applications`，并注册、启用 Finder / Quick Look 扩展。Finder 扩展只接受有效开发者签名，纯 ad-hoc 签名不会被系统注册，所以安装时需要走这个脚本。

- `DESTINATION=~/Applications ./scripts/install.sh`：安装到用户目录；
- `CONFIGURATION=Debug ./scripts/install.sh`：安装调试版；
- `CODESIGN_IDENTITY="Apple Development: ..." ./scripts/install.sh`：指定签名证书。

## CI

GitHub Actions 在 macOS runner 上完成本机做不到的验证：

- `CI`：检查 `project.yml` 与生成的工程一致、编译并测试三个 Swift 包、以 ad-hoc 方式编译 Release App 并校验产物结构。
- `重新生成 Xcode 工程`：手动触发，用 `xcodegen generate` 重新生成并提交 `Juanshu.xcodeproj`。`project.yml` 是工程的事实来源；本地没有 XcodeGen 时依靠这个工作流同步工程文件。

## 分发边界

`scripts/build.sh` 的构建产物为 **ad-hoc 签名**；`scripts/install.sh` 只是用本机开发证书重签后自用。两者都**没有 Developer ID，也没有公证**：

- 只能自己使用；拷给别人会被 Gatekeeper 拦截，需要对方手动放行；
- 不支持通过浏览器下载分发；
- 若要对外发布，需要付费开发者账户，并完成全目标 hardened runtime、Developer ID 重签（含 7zz 两个架构切片）和公证流程。

## 密码处理

归档密码只通过 stdin 送入 7zz 的交互提示，不会出现在命令行参数中，避免同机其他进程通过进程列表看到密码。会话密码库仅驻留内存，支持自动重试已验证密码，多个窗口共享；清零或退出应用时覆写底层字节，不写入磁盘或日志。密码弹窗可从本次会话已记住的密码中选择回填，也仍可手动编辑；打开归档、比较加密归档的右侧、Finder 智能解压均会先尝试会话密码库，失败后再请求输入。

## 格式与操作

- 打开时以文件头魔数优先识别 ZIP/7z/RAR/gzip/bzip2/xz/zstd/LZ4/Brotli/LZFSE/TAR/ISO/CAB/AR/RPM/XAR/CPIO/CHM/WIM/Z；gzip/bzip2/xz/zstd 等共享魔数结合文件名区分单流与复合 tar，因此 `.ipa`、`.jar`、`.apk`、`.docx` 按 ZIP 打开，扩展名标错的归档也能按真实格式处理。分卷集覆盖 `.001`、`.z01`、`.r00` 等命名，任意一卷均自动归一到首卷并提示缺失卷。
- 中文等非 UTF-8 文件名自动探测编码，列表与解压共用同一编码；也可在设置中手动指定编码。
- 解压支持整包与选中条目；可开启抢救模式（保留可用文件并列出损坏条目），并提供冲突处理、扁平化、去空目录、Windows 安全名。目标文件或文件夹已存在时弹窗确认：保留两者（自动命名）或替换（原项目移到废纸篓，失败自动回滚）。默认解压位置可选压缩包旁边、下载文件夹、桌面或自选文件夹。
- 新建归档时多选输入可开启“每个选中项分别创建独立归档”：重名时自动编号、跳过或询问，单项出错继续处理其余项目，取消时保留已完成结果；总进度条同时显示当前项目和单项进度。CLI 对应 `juanshu create <输入...> --separate [--on-conflict rename|skip|fail]`（`--output` 此时为目标目录）。
- 归档内分析：全文检索（关键词/正则）、条目级 CRC32/SHA-256 清单（有界并发提取，结果按原条目顺序返回）、跨归档差异比较、格式转换（可读格式 → 18 种可创建格式）、嵌套归档逐层下钻。差异比较支持两侧加密归档的密码，自动尝试会话密码库并弹窗请求右侧密码；AE-2 加密 ZIP 的 CRC 不可用时回退为解密后逐字节比较，避免同大小不同内容被误判为未变。
- 单条目双击/打开会先释放到会话临时目录并检查可用空间；`.app`、`.command`、`.sh`、`.scpt`、`.pkg`、`.dmg` 等可执行/脚本/安装包类型默认以“取消”弹出警告确认；临时副本编辑后不会写回归档（界面会提示另存），启动时清理超过 7 天的遗留打开目录。
- 预览会限制单张图片总像素（约 5000 万）与 PDF 页数/页面尺寸，防止像素洪泛；同一归档条目的预览结果在 256 MiB 会话预算内按最近最少使用缓存，切换条目时无需重复调用 7zz。`diff` 的 7zz 解压/测试进度解析只识别字段开头的 `NN%`，避免文件名中的数字导致进度提前跳到 100% 或停滞。
- ZIP/TAR/7z 支持局部修改：删除条目、重命名条目、添加或更新文件/文件夹。操作先在同目录临时副本上执行，成功后原子替换原归档；分卷归档与复合 tar 不支持局部修改。
- 哈希支持 7zz 全部 10 种算法：CRC32、CRC64、SHA-256、SHA-1、BLAKE2sp、MD5、XXH64、SHA-384、SHA-512、SHA3-256。校验结果面板显示全部算法，CLI `hash --all` 或 `--algorithm <算法>`，快捷指令可指定算法列表；SHA-256/CRC32 仍走应用内流式计算以保留进度。
- 命令行新增 `grep`、`convert`、`entry-hash`、`diff` 子命令，全部子命令支持 `--json` 结构化输出（错误以 JSON 写入 stderr）；`juanshu mcp` 提供 MCP stdio 服务，8 个只读工具默认可用，6 个写入工具需显式 `--allow-write`。Finder 右键提供「智能解压到此处」「解压到…」「解压到桌面」「压缩为 ZIP」「分别压缩为 ZIP…」；加密归档的智能解压会先尝试会话密码库，需要时唤起主窗口并弹出密码框，无窗口时错误也不会丢失。
- 目录解析流式消费 7zz `-slt` 输出，索引构建在后台线程完成；列表按展开状态扁平化并惰性渲染，十万级条目不会阻塞主线程。
- 复合 tar（`.tar.gz`/`.tgz`/`.tar.bz2`/`.tbz2`/`.tar.xz`/`.txz`/`.tar.zst`/`.tzst`/`.tar.lz4`/`.tlz4`/`.tar.br`/`.tbr`/`.tar.lzfse`/`.tlzfse`）以流式管道浏览、解压与检索，不再生成中间 `.tar` 临时文件；创建方面，gzip/bzip2/xz 由 7zz 两阶段生成，zstd/LZ4/Brotli/LZFSE 由内置 C 流式过滤器与 `StreamTar` 通过 POSIX 管道直连，同样不落中间 `.tar`。内置依赖为 vendored `zstd 1.6.0`、`lz4 1.12.0`（仅 `lib/`，BSD-2-Clause）、`brotli 1.2.1` 及系统 `Compression.framework` 的 LZFSE，保留 7zz 作为主内核。
- 支持多窗口对照、单实例激活与同归档窗口复用；拖入归档直接打开、拖入普通文件/文件夹直达新建归档；列表行可拖出到 Finder 按需解压。
- 设置按“通用 / 新建归档 / 解压与输出 / 预览 / 完成与通知 / 会话密码 / Finder 打开方式”分组；可切换跟随系统 / 浅色 / 深色外观，以及简体中文 / English 界面语言（即时生效）；可选任务完成或失败时发送桌面通知。一键关联全部 21 种格式前会记录原有默认应用，部分格式失败时自动回滚本次已改动的格式并明确列出失败项、已回滚项及可重试提示。

## 已知限制

- 可创建 18 种格式：ZIP、TAR、7z、gzip、bzip2、xz、zstd、lz4、brotli、lzfse 单流，以及对应的 7 种复合 tar（`.tar.gz`/`.tar.bz2`/`.tar.xz`/`.tar.zst`/`.tar.lz4`/`.tar.br`/`.tar.lzfse`）。zstd/LZ4/Brotli/LZFSE 单流与复合 tar 不支持密码、分卷、固实与多线程，单流格式仅接受单个文件；RAR 仅支持读取；
- 归档内的相对符号链接会按链接保留（适合 .app / framework 结构），绝对路径或越出归档根的链接会被拒绝；链接条目不能单独打开或预览，需整包解压后使用；
- 拖出解压仅提供当前选中条目对应的单个文件；嵌套归档下钻依赖临时文件物化；
- 界面双语覆盖主要工作流，部分底层错误文案仍沿用引擎原文；Spotlight 索引与 Quick Look 预览依赖随包 7zz 和可索引的元数据 schema。
