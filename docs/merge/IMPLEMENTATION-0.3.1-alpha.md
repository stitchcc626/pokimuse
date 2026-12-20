# pokimuse 0.3.1-alpha 实现、根因与验证记录

- 基线：0.3.0-alpha（`7882cbb`）；分支 `pokimuse`；版本 `0.3.1-alpha`（build 7）。
- 交付：`dist/PokiMuse-0.3.1-alpha.ipa`（81982191 B，SHA-256 `e3a06d090e592599fa5e86f9a743526693c8c75387ab2aeafe342bb0fd2c265e`）、`dist/BUILD-INFO-0.3.1-alpha.json`。
- 多智能体：lead 负责集成/版本/构建/发布；`sandbox-recover` 负责沙盒 shell 失败根因与自愈；`ui-chat-slim` 负责用量菜单入口与顶栏缩减；`ui-exec-font` 负责执行流高度贴合与消息字体缩放；`auditor-031` 独立审计（`docs/merge/AUDIT-0.3.1-FIX-2026-12-20.md`）。

## 1. Muse 沙箱 shell_execute 立即失败（根因与自愈）

**用户现象**：Muse 模式下 `shell_execute` 连续 5 次立即失败（`exit_code: -1`、`Error: Failed to execute command`，无 stdout/stderr，非超时）；同一时刻 `/var/poki/workspace` 的 `file_write`/`file_read` 正常，而 `file_read /etc/motd`（需经 guest shell）也失败。

**根因链（静态确定）**：
1. `LinuxSandbox.run` → `LinuxShellExecutor.run` → `ISHShellExecutor.executeExecutable("/bin/sh", …)`：进程创建/pipe/fd/`become_new_init_child()` 成功，随后 `ISHShellExecutor.m:587` 的 `do_execve("/bin/sh", …)` 返回负值，映射为 `ISHShellExecutorErrorExecFailed (-2)` → `exitCode -1` / `Error: Failed to execute command`（不是 `Failed to create process`，可排除未 boot/pipe/fd 失败）。
2. `do_execve` 经 fakefs 打开 `/bin/sh`（symlink → `/bin/busybox`）并装载 ELF；当 fakefs `meta.db` 中 `/bin`、`/bin/sh`、`/bin/busybox` 路径/stat 或宿主 `data/bin/busybox` 损坏时持续返回负 errno（ENOENT/EACCES/EIO/ENOEXEC 等）。具体 errno 在设备日志 `do_execve failed: %d`；与 0.2.4 审计记录的 libfakefs 运行期 `mkdir/rename/unlink` C 层元数据缺陷一致。
3. **为何持续不恢复**：旧 `LinuxSandbox.prepare()` 只要内核 `_isBooted` 就返回；`provisionGuest()` 的失败只记日志，`isPrepared` 仍被置真；`ISHKernel.bootWithRootPath:` 在 `_isBooted` 时直接 `return 0`；`LinuxRootfsManager.isInstalled` 只检查 `data/`、`meta.db`、tag 文件是否存在，不校验 `/bin`；启动自检 `repairWorkspace` 只修 `/var/poki`。于是损坏的 rootfs 可跨重启存活，后续命令全部在同一个坏状态上重复 `do_execve`。
4. **宿主文件桥为何正常**：`/var/poki/workspace` 的 `file_write/file_read` 由 `MuseSandboxTools.fileRoute` 直接走宿主目录（`LinuxSessions`），不经过 guest `/bin/sh`；`/etc/motd` 的 `file_read` 走 guest shell `cat`，与 `shell_execute` 在同一 spawn 点失败。

**修复**（`Linux/LinuxSandbox.swift`、`Linux/LinuxSandboxHealth.swift`、`Linux/LinuxRootfsManager.swift`、`Linux/LinuxShellExecutor.swift`）：
- 健康状态机 `notPrepared / preparing / ready / unhealthy / needsRelaunch`（`LinuxSandboxHealthStore`，同步读取 `LinuxSandbox.shared.health`，变化时发 `PokiLinuxSandboxHealthDidChange` 通知，含 status/detail/isRecovering/recoveryCount/needsRelaunch）。
- `prepare()` 不再吞错：boot 后必须 provisioning 成功且 `/bin/sh` 健康探针（`echo poki-guest-ok`）通过才进入 `.ready`；失败进入可重试 `.unhealthy` 或 `.needsRelaunch`，不再永久缓存“已就绪”。boot 前先做 rootfs 关键文件校验；旧安装损坏时先 `reinstall(keepUserData: true)` 再 boot。
- 自动恢复：`run` 遇到 `execFailed/processCreationFailed`（exitCode -1、非 timeout、非 cancel）时，执行去重的一次自动恢复（并发失败共享同一恢复任务），成功后透明重试该命令一次；仍失败则置 `needsRelaunch` 并返回清晰错误（`Error: Muse sandbox is unhealthy; … will recover after reopening the app. (Failed to execute command)`）。
- 恢复动作：未 boot → 安装/校验/boot/provision/探针；已 boot → 只读校验 rootfs（`SQLITE_OPEN_READONLY`；`unavailable` 瞬态锁不触发重装）；根因 `corrupt`（`/bin`、`/bin/sh`、`/bin/busybox` 记录/stat 类型或宿主 `data/bin/busybox` 缺失/为空）→ 用捆绑 `alpine-rootfs.zip` 重装并暂存 guest `/root` 宿主文件（见已知限制：旧 meta.db 的 /root 行未合并），随后置 `needsRelaunch`；rootfs 健康或不可判定 → 重新探针/provision 一次，再探针，仍失败则 `needsRelaunch`。宿主 `LinuxSessions` workspace 不在 rootfs 内，不受重装影响。
- `LinuxShellExecutor`：`LinuxCommandResult` 保留底层 failure 分类（execFailed/processCreationFailed/timeout/cancelled/unknown），对外错误文案保持不变。
- `LinuxRootfsManager` 新增 `reinstall(keepUserData:)`，复用既有 kept-data 流程；kernel 已 boot 时设置 `didResetWhileBooted`，未 boot 时可直接替换。
- 测试：新增 `PokiTests/LinuxSandboxHealthTests.swift`（失败分类、重试上限一次、needsRelaunch 不再重试、恢复动作选择、状态机/通知、rootfs 校验 healthy/缺 sh/错误 stat/busybox 缺失或为空/meta.db 损坏/data 缺失、只读不改 DB）；在 WSL 以 Linux 可执行程序实跑策略/校验断言通过，并用真实解压的 `alpine-rootfs.zip` 验证校验器返回 healthy。
- **边界（如实说明）**：iSH 内核的 fakefs mount 全局且不能在进程内替换，因此运行期根因修复采用“校验/重装 rootfs/重建后置 `needsRelaunch`，用户重开 App 后自动恢复”；无法在进程内重启 iSH 内核。若 `/bin` 元数据表面健康但内核内存态损坏，恢复会要求重开 App 而非再次重装。

## 2. 执行流展示正确占位

- **根因**：`MuseSandboxExecutionChainView` 用 ScrollView + `.frame(maxHeight: maxHeight)`，在 ChatView 的 bottomBar VStack 中被贪婪撑到上限（190pt），只有一行时下方留出大块空白，挤压正文并顶高输入框。
- **改动**：`MuseSandboxExecutionChainView` / `MuseSandboxTimelineView` 用 `onGeometryChange` 测量内容真实高度，ScrollView 改为 `.frame(height: min(measured, maxHeight))`，移除会贪婪撑满的 `.frame(maxHeight:)`；内联面板用非惰性 VStack 一次量全，超过上限后内部滚动；高度变化加 `.animation(.snappy(duration: 0.25), value: fittedHeight)`；详情内层滚动也按内容贴合（上限 120/200）。`MuseSandboxStatusBar` 去掉外层 maxHeight 帧，`showsInline` 控制插入/移除并加 fade+scale 过渡与动画，任务结束/精简视图空闲时平滑收起；仍在 bottomBar VStack 内正常参与布局（不用 overlay）。`MuseSandboxExecutionChain` 新增纯逻辑 `fittedInlineHeight / inlinePanelScrolls / visibleRowCount / estimatedInlineHeight`。

## 3. 上下文用量入菜单 + 顶栏缩减

- **用量**：从 ChatView `bottomBar` 移除常驻 `ContextUsageStrip`；ChatTopBar 的 ⋯ 菜单新增「上下文用量」项（gauge 图标 + 百分比与来源摘要，如 `上下文用量 · 1% · 服务端用量`，标识 `home.contextUsage`，仅会话态显示），点击打开现有 `PomimuseContextView` sheet；sheet 顶部复用 `ContextUsageStrip`。新增纯逻辑 `ContextUsageText`（百分比取整、来源、菜单标题、无障碍文案，原逻辑不变）。
- **顶栏**：会话态顶栏从约 92pt 降到 66pt（avatar 56→36、名称胶囊 minHeight 24→20、间距 6→4、收紧上下 padding；首页保留 56pt 大图与原有观感）；`PokiFlight` 会话态按 36pt 缩放；`ChatTopBar` 通过 `onGeometryChange` 回传真实高度，`ChatView.transcriptTopInset` 在 iOS 26 改为 `max(12, topBarHeight + 4)`（默认 70pt，随动态字体自动匹配），旧系统保持 12pt；滚动隐藏/停稳淡入保留，`.softTopEdge()` 与 `.safeAreaBar` 保留（不画实底）。
- 新测试：`ChatTopBarSlimTests.swift`（66pt、首页 80pt、ContextUsageText 文案/百分比）、`ChatContextUsageUITests.swift`（菜单入口与 sheet，未实跑）。

## 4. 消息字体统一缩小 25%

- `Shared/Typeface.swift` 新增 `messageScale = 0.75`、`messageBaseSize / messageFont / messageMonospacedFont / messageUIFont` 与 Font 扩展 `.alloMessage / .messageMonospaced`；`usesAllo == false` 回退分支同样按 0.75 基字号 + `UIFontMetrics` 做 Dynamic Type 缩放。
- 应用到：`MessageBubble`（正文/发出气泡、Markdown 标题/行内代码/代码块、表格、代码块语言/展开按钮/代码正文、发出气泡应用胶囊）、`QuestionCard`（选项/Other answer/Suggested）、`TaskCard`（标题、subline、notes、resultSummary、Skill/Memory 行、步骤行、TaskPill 等）、聊天内执行链/时间线文本；`MuseLinuxSandboxView` 传 `scalesMessageText: false`，完整终端界面字号不变；顶栏/菜单/设置等非消息 UI 不变。
- 新测试：`MessageTypefaceTests.swift`（scale 0.75、body 17→12.75、不同 style 单调、Dynamic Type 放大且与非消息缩放比一致、等宽字体 trait 与 75%）；`MuseSandboxExecutionChainTests` 新增高度贴合/封顶/滚动/可见行数/估算高度断言。

## 5. 构建、发布与验证

- 构建：WSL Ubuntu-22.04 simbox/x86sim，`POKIMUSE_VERSION=0.3.1-alpha POKIMUSE_CHANNEL=alpha POKIMUSE_BUILD_NUMBER=7 bash tools/pokimuse-build/build-ipa.sh`；`BUILD SUCCEEDED`、`LM_SKIP_METADATA_EXTRACTION=0`。
- 交付：`81982191` 字节，SHA-256 `e3a06d090e592599fa5e86f9a743526693c8c75387ab2aeafe342bb0fd2c265e`；`BUILD-INFO-0.3.1-alpha.json`（0.3.1-alpha / build 7）。
- Release：GitHub 与 Gitee `v0.3.1-alpha`（prerelease），资产 IPA + `BUILD-INFO.json`。
- 发布核验：GitHub Release id 489627905（prerelease，资产 `PokiMuse-0.3.1-alpha.ipa` 81,982,191 B + `BUILD-INFO.json` 528 B）；Gitee Release id 1481980（prerelease，同名资产）；两端 IPA 下载 HEAD 200 且 Content-Length=81,982,191；分支与标签 `v0.3.1-alpha` 在两端均指向提交 `e373e9c`（文档收尾提交在其后）。
- 已执行：`tools/l10n/check_zh.py`（0 缺口 / 0 未解析 key）；改动 Swift 文件 `swiftc -parse` 全部通过；WSL `xcodebuild` 成功；IPA 校验（版本 0.3.1-alpha / build 7 / 图标真实）。
- 未执行/未验证：iOS Simulator/真机上的 XCTest 与 PokiUITests；真机 UI（用量菜单入口、顶栏 66pt 观感、执行链高度动画、字体缩放）；iSH 实机恢复路径（exec 失败 → 探针 → 重装 → needsRelaunch → 重开 App 后恢复）；真实设备上的 `do_execve` errno 未捕获（需查看设备日志）。
- 独立审计：`docs/merge/AUDIT-0.3.1-FIX-2026-12-20.md`。首轮 P0=0、P1=3、P2=9；复核终审 **P0=0、P1=0**，P2 余 6 项为已知限制/小项（见第 6 节）。

## 6. 独立审计发现与修复

- P1-1（测试目标编译）：`PokiTests/MessageTypefaceTests.swift` 使用不存在的 `Font.TextStyle.title1` → 改为 `.title`。
- P1-2（旧内核 + 新 rootfs 脑裂）：`prepareLocked` 在 kernel 已 boot 时若校验为 corrupt 不再重装，改为 `markNeedsRelaunch` + 抛 `needsRelaunch`；`prepare()` 在 `prepareLocked()` 成功后检查 `didResetWhileBooted`，为真则置 needsRelaunch 而不置 ready。
- P1-3（SQLite 误判 corrupt）：`LinuxRootfsValidator` 新增 `isTransientSQLiteError`（BUSY/LOCKED/READONLY/CANTOPEN/IOERR/PERM/NOMEM/PROTOCOL/FULL 按主码判断）→ `.unavailable`；只有 NOTADB/CORRUPT、schema 缺失、关键行缺失/stat 类型错等硬损坏才判 `.corrupt` 触发重装；通用 catch 改为 `.unavailable`。
- P2-1：校验器新增宿主 `data/bin/sh` 存在且（regular 时）非空检查，测试夹具补 `data/bin/sh` 并新增缺失/空断言。
- P2-4：审批/授权卡片正文（`ApprovalNoteCard` 的 summary/context/reason/allow）改用 `.alloMessage`，消息字体缩放覆盖 transcript 卡片。
- P2-5：`ChatContextUsageUITests` 的 sheet 卡片断言改为 `app.descendants(matching: .any)["context.usageStrip"]`。
- P2-7：恢复+重试一次后仍失败但探针成功时，不再强制 `needsRelaunch`，保持 ready 并返回原失败。
- P2-8：`MuseSandboxStatusPresenter.readinessDetail` 增加 `health` 参数：`needsAppRelaunch` 显示「沙箱已自动修复 · 重新打开 App 即可继续」，`isRecovering` 显示「正在自动恢复沙箱…」。
- 保留为已知限制（未在本轮处理）：P2-2 kernel 已 boot 时重装与非在途命令的极端并发（当前 booted 路径已不再重装，仅 markNeedsRelaunch）；P2-3 `keepUserData` 只暂存宿主 `/root` 文件、不合并旧 meta.db 的 `/root` 行（且 `data/root` 不存在时可能残留旧暂存目录）；P2-6 `MuseSandboxTimelineView` 为保留的一致性死代码；P2-9 少量死变量/过时注释。