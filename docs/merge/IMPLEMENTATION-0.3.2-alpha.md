# pokimuse 0.3.2-alpha 实现、根因与验证记录

- 基线：0.3.1-alpha（`0c9afd3`）；分支 `pokimuse`；版本 `0.3.2-alpha`（build 8）。
- 交付：`dist/PokiMuse-0.3.2-alpha.ipa`（81982977 B，SHA-256 `43de3841bcd7e7d59aeb837d831813ee40770003f8f1b11c313475b2b3fcc5d2`）、`dist/BUILD-INFO-0.3.2-alpha.json`。
- 多智能体：lead；`ws-forensics`（/var/poki/workspace 线索 + PokiFsRouter 修复）、`nanomuse-compare`（对照 nanoMuse 独立根因分析，报告 `docs/merge/SANDBOX-FORENSICS-NANOMUSE.md`）、`appname-fix`（应用名回归）、`auditor-031` 独立复核。

## 1. Muse 沙盒仍不可用：真正根因（历史引入点 0.2.4 `55f9516`）

**用户现象**：0.3.1-alpha 修复后沙盒仍不可用、无法自修复。0.3.0 的 `shell_execute` 报 `exit_code -1` / `Error: Failed to execute command`；host 映射的 `/var/poki/workspace` 文件读写正常，经 guest shell 的路径（如 `/etc/motd`）失败。

**根因链**：
1. 0.2.4 提交 `55f9516` 在 `PokiFsRouter` 新增真实 bucket `/var/poki/app → App 容器根`（`realBuckets` / `realHostPath` / `reverse`）。iSH rootfs 位于 `Application Support/Poki/LinuxRootfs`（在 App 容器内），其 `data/` 是 fakefs 的 mount source。
2. iSH fakefs 的 `realfs_getpath()`（`fs/real.c:410-425`）把 fd 的宿主 `F_GETPATH` 结果交给 `fakefs_bind_mount_resolve_path()`（`fs/fake.c:190-242`）。其中 self-containing 守卫只保护静态 `g_bind_mounts[]`（`fake.c:199`），**不覆盖 host reverse hook**（`fake.c:237-240` 直接调用）。
3. 我们的 reverse hook 把 `<app container>/Library/Application Support/Poki/LinuxRootfs/data` 映射成伪 guest 路径 `/var/poki/app/Library/Application Support/Poki/LinuxRootfs/data`。
4. 于是 `generic_getpath(root fd)`（`kernel/fs.c:817`）返回伪路径；`path_normalize`（`fs/path.c:241-286`）把它当作所有绝对路径的基底拼接：`/bin/sh` 被规范化成 `<伪前缀>/bin/sh`。
5. `do_execve("/bin/sh")` 失败：`fsContext=0`（provision/probe）时 fakefs 查无该路径 → ENOENT；会话 token 时 forward hook 把伪路径还原到宿主 `data/bin/sh`（12 字节文本，无执行位）→ EACCES；两者都被折叠为 `ISHShellExecutorErrorExecFailed (-2)` → `exitCode -1` / `Error: Failed to execute command`。
6. **0.3.1 自愈为何无效**：`LinuxRootfsValidator` 只查 meta.db/host busybox（均健康）→ 永不触发重装；探针/provision 自己也要 exec `/bin/sh` 必然失败；重装/重开 App 不改变映射层，恢复结束于 `needsRelaunch` 并循环。
7. **nanoMuse 为何无此问题**：其 `MinisFsRouter.reverse` 只匹配 `Library/MinisChat/minis`（不含其 rootfs `Documents/alpine-rootfs`）；0.2.4 加入的 app 容器桶是第一例“宿主 base 为 rootfs data 祖先”的桶。

**已排除项**：bundled `alpine-rootfs.zip` 完好（523 条目，方法 0/8，无 ZIP64/data descriptor；meta.db 520 paths/520 stats 一致；`/bin/sh` symlink → `/bin/busybox`；busybox ELF aarch64 与 `PT_INTERP=/lib/ld-musl-aarch64.so.1` 均在 meta.db 与 data 中存在）；`repairWorkspace` 在真实 meta.db 副本上仅新增 `/var/poki` 链 5 行、不影响 `/bin`；entitlements 与 nanoMuse 对比无相关差异；`ISHShellExecutor.m` 除环境变量外与 nanoMuse 一致。

**修复**（`native/ios-app/Poki/Linux/PokiFsRouter.swift`）：
- 新增 `backingStoreHostRoots`（生产 init 传入 `LinuxRootfsManager.shared.rootfsPath`）；
- `reverse(hostPath:)` 最前面：若宿主路径落在 rootfs 内（标准化后匹配 `backingStoreHostRoots`，兼容 `/private` 前缀）→ 返回 nil，让 `realfs_getpath` 回退到 mount-source 剥离；同时拒绝未知 session 目录回落到 app bucket；
- `realHostPath`/`hostPath`/`translate` 拒绝经由 `/var/poki/app` 桶访问 rootfs（`data/`、`meta.db`）或 `LinuxSessions`；`translate` 复用 `hostPath` 保持同一规则；
- 正常 app 桶其它路径、`/var/poki/files`、`/var/poki/shared`、已知 session 的 `/var/poki/workspace` 等映射保持不变。
- 测试：`PokiTests/SandboxCapabilityAccessTests.swift` fixture 改为生产布局（LinuxSessions/LinuxRootfs 位于 `app/Library/Application Support/Poki` 下），新增 `testFakefsBackingStoreIsNeverTranslatedThroughAppBucket`、`testSessionStoreFallbackDoesNotLeakIntoAppBucket`、`testProductionRouterProtectsBundledFakefsRootfs`。`ws-forensics` 在 WSL 用真实 `PokiFsRouter.swift` 逻辑模拟复现旧行为（reverse(rootfs/data) → 伪路径；forward 伪路径+/bin/sh → rootfs/data/bin/sh）并验证修复后 ALL CHECKS PASSED。

## 2. 应用名称回归修复（Poki → PokiMuse）

- **根因**：`native/ios-app/Poki/InfoPlist.xcstrings` 中 `CFBundleDisplayName` 的 en/zh-Hans/zh-Hant 本地化值仍是上游「Poki」（自初始导入 `69d2855` 遗留），覆盖了 Info.plist 的 PokiMuse，主屏应用名显示为 Poki。
- **修复**：`CFBundleDisplayName` 三语改为 `PokiMuse`；`HomeView.swift` PokiHead 名称胶囊（会话顶栏）与其无障碍/大内容文本改为 `PokiMuse`；`ChatView.swift` `MessageListHeader` 默认 title 改为 `PokiMuse`；新增 `PokiTests/AppNameTests.swift` 静态断言。模式名「Poki 自动化」与上游 Poki 引用保持不变。

## 3. 审计结论复核：为何上一轮审计未发现

- **范围锚定**：0.3.1 审计只审“本轮 diff”（0.3.1 的健康/恢复/UI 改动），并明确把未改动文件（含 `PokiFsRouter`）视为不受影响；根因实际在 0.2.4 `55f9516` 引入、0.3.1 未改。
- **前提未证**：审计直接接受了 0.3.1 子代理给出的“fakefs 元数据/guest 状态损坏”假说作为根因，围绕它审查恢复逻辑的正确性，而没有独立验证前提（例如对照 nanoMuse 的 reverse hook 语义、用历史提交二分定位）。
- **纯静态、无运行证据**：审计无 Simulator/真机/iSH 运行时，未编译、未实跑；在“未验证”一节已写明 'iSH 实机恢复路径未验证、do_execve errno 需设备日志确认'，但把这些当作未验证项而非阻断项，没有升级为“根因证据不足、不应发布”。
- **基线盲信**：iSH 沙盒自 0.2.0 起每轮都未在真机验证过，但各轮文档与审计默认把旧实现当作正确基线（未检查“Muse shell 是否曾在真机跑通”）；本轮用户反馈后本应要求复现/日志。
- **应用名未在检查清单**：`InfoPlist.xcstrings` 的本地化显示名不在 0.3.1 diff 里，构建核验只检查了版本/图标/包结构，没检查 localized InfoPlist 的应用名（主屏名由 CFBundleDisplayName 本地化决定）。
- **改进**：审计要求（1）根因必须与独立参照（nanoMuse/iSH 源码/历史提交）交叉验证，不得只继承子代理假说；（2）每轮把“沙盒真机可执行/关键路径首次验证”列为阻断未验证项；（3）构建核验增加 `InfoPlist.strings` 中 CFBundleDisplayName 的检查；（4）回归测试覆盖 host↔guest 映射的 self-containment。

## 4. 构建、发布与验证

- 构建：WSL Ubuntu-22.04 simbox/x86sim，`POKIMUSE_VERSION=0.3.2-alpha POKIMUSE_CHANNEL=alpha POKIMUSE_BUILD_NUMBER=8 bash tools/pokimuse-build/build-ipa.sh`；`BUILD SUCCEEDED`、`LM_SKIP_METADATA_EXTRACTION=0`。
- 交付：`81982977` 字节，SHA-256 `43de3841bcd7e7d59aeb837d831813ee40770003f8f1b11c313475b2b3fcc5d2`；`BUILD-INFO-0.3.2-alpha.json`（0.3.2-alpha / build 8）。
- Release：GitHub 与 Gitee `v0.3.2-alpha`（prerelease），资产 IPA + `BUILD-INFO.json`。
- 已执行：`tools/l10n/check_zh.py`（0 缺口/0 未解析 key）；改动 Swift `swiftc -parse` 全部通过；`InfoPlist.xcstrings` JSON 校验；WSL `xcodebuild` 成功；IPA 校验版本 0.3.2-alpha/build 8/图标真实；WSL 逻辑实跑 PokiFsRouter 修复前后对比（旧语义复现缺陷，修复后 ALL CHECKS PASSED）。
- 未执行/未验证：iOS Simulator/真机 XCTest 与 PokiUITests；真机上修复后 Muse shell_execute 实际恢复的端到端验证（建议查看设备日志 `ISHShellExecutor: do_execve failed` 是否消失）；CFBundleDisplayName 在主屏的实际显示需真机确认。
- 独立审计：`docs/merge/AUDIT-0.3.2-FIX-2026-12-20.md`（复核结论见该报告）。

## 5. 独立审计复核（AUDIT-0.3.2-FIX-2026-12-20.md）

- 复核结论：P0=0；P1=1（新增测试 `testSessionStoreFallbackDoesNotLeakIntoAppBucket` 只调 prepareDirectories 未调 context(for:)，knownSessionDirs 未登记会失败）→ 已修：`prepareDirectories` 也登记 knownSessionDirs（语义一致，生产 run 先 context 后 prepareDirectories 本不触发）；P2=6（前向守卫为词法比较、elevated system 桶未排除 rootfs、部分非应用名的 ‘Poki’ 残留、AppNameTests 覆盖有限、repairFakefsMetadata 在 booted 重试路径的推断风险、缺 do_execve errno 可观测性）。
- 审计独立核实：WSL `~/projects/ish-pinned @ 3f6384c` 的 libish.a/libfakefs.a/libish_emu.a sha256 与 native/ish/libs 一致；realfs_getpath → fakefs_bind_mount_resolve_path → reverse hook 无 self-containment 守卫；reverse 返回 nil 后 generic_getpath(root) 恢复 "/"；55f9516 引入 /var/poki/app 桶。
- 审计对“上一轮为何未发现”的复盘：范围锚定本轮 diff（未二分历史提交）；只读 Swift 未读 iSH C 契约；未对照 nanoMuse；沿用 rootfs 损坏假说导致不可证伪；无运行证据却给静态可发布口径、未把“沙盒首次可执行”列为阻断门槛；未检查本地化 CFBundleDisplayName。
- 修复后仍如实声明：XCTest/PokiUITests 未跑；真机端到端（shell_execute、/etc/motd、probeGuest、do_execve failed 日志消失、主屏名 PokiMuse）需用户安装验证。