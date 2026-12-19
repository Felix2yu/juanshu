# 卷舒

macOS 本地归档工具：浏览归档内容、整包解压、新建压缩包，并提供 Finder / Quick Look / Spotlight 集成与命令行工具。

## 构建（仅自用）

```bash
./scripts/build.sh
```

脚本产出 ad-hoc 签名的 `卷舒.app`，设置 `CONFIGURATION=Debug` 可构建调试版。需要完整 Xcode（仅 Command Line Tools 不足以构建 App）。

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

归档密码只通过 stdin 送入 7zz 的交互提示，不会出现在命令行参数中，避免同机其他进程通过进程列表看到密码。

## 格式与操作

- 打开时先看扩展名；扩展名无法识别则读取文件头识别 ZIP/7z/RAR/gzip/bzip2/xz/zstd/TAR/ISO/CAB/AR/RPM/XAR/CPIO/CHM/WIM/Z。`.ipa`、`.jar`、`.apk`、`.docx` 等按 ZIP 签名打开；已知扩展名仍以扩展名为准。
- ZIP/TAR/7z 支持局部修改：删除条目、重命名条目、添加或更新文件/文件夹。操作先在同目录临时副本上执行，成功后原子替换原归档；分卷归档与复合 tar 不支持局部修改。
- 哈希支持 7zz 全部 10 种算法：CRC32、CRC64、SHA-256、SHA-1、BLAKE2sp、MD5、XXH64、SHA-384、SHA-512、SHA3-256。校验结果面板显示全部算法，CLI `hash --all` 或 `--algorithm <算法>`，快捷指令可指定算法列表；SHA-256/CRC32 仍走应用内流式计算以保留进度。

## 已知限制

- 支持打开 ZIP/TAR/7z/RAR 及常见 gzip/bzip2/xz 组合，但只能创建 ZIP/TAR/7z；
- 归档内的相对符号链接会按链接保留（适合 .app / framework 结构），绝对路径或越出归档根的链接会被拒绝；链接条目不能单独打开或预览，需整包解压后使用；
- 解压为整包操作，暂不支持选中单个条目解压；
- Spotlight 索引与 Quick Look 预览依赖随包 7zz 和可索引的元数据 schema。
