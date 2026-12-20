# 独立审计报告：PokiMuse 0.3.1-alpha 修复轮（沙盒自愈 / 执行流占位 / 用量入菜单 / 顶栏收缩 / 字体缩放）

- 审计对象：工作目录 `D:\workspaces\deepseekworkspace\pokimuse`，基线 `7882cbb`（0.3.0-alpha），本轮未提交改动（21 个修改文件 + 5 个新增文件 = 26 个路径；任务摘要写 23 个源文件，实际 git status 为 21 M + 5 ??）。
- 审计方式：只读静态审计（`git diff` 全量逐行 + 相关上下文阅读 + 根 fs 归档 `native/ish/resources/alpine-rootfs.zip` 只读检查 + 既有测试/调用点交叉核对）。未修改任何源码，唯一写入本文件。
- 审计时间：2026-12-20（Asia/Shanghai）。

## 1. 结论

| 级别 | 数量 | 说明 |
| --- | --- | --- |
| P0（阻断发布） | 0 | 未发现确定性 app 目标编译错误、必现崩溃或无条件数据丢失 |
| P1（发布前应修） | 3 | ① 新单测 `MessageTypefaceTests.swift:41` 引用不存在的 `.title1`，`PokiTests` 目标编译失败（所有 XCTest 跑不起来）；② `prepareLocked` 在 kernel 已 boot 时经 `installAndValidateRootfsForBoot` 重装 rootfs 后仍继续 provision/probe 并把状态置 `ready`（旧内核 + 新 rootfs 脑裂）；③ 校验器把 `SQLITE_READONLY/CANTOPEN/IOERR/PERM/NOMEM` 等一律判为 `corrupt`，热日志/瞬态错误会误触发破坏性重装 |
| P2（改进/记录） | 9 | 校验缺宿主 `data/bin/sh` 检查、booted 状态重装与在途命令的并发、keepUserData 只保留宿主文件不保留 meta 行、审批/系统行未缩放、UI 测试元素类型假设、`MuseSandboxTimelineView` 为死代码、恢复成功后重试仍失败即强制 needsRelaunch、健康状态未在 UI 暴露、少量文案/死变量 |

**可发布判断：有条件可发布（静态层面 app 目标可通过；发布前必须修 P1-1 才能产生任何可用的 XCTest 证据；P1-2、P1-3 建议本轮一并修，涉及自动重装路径的数据安全）。** 本轮没有真实构建产物、XCTest、真机/iSH 实机证据（详见第 5 节），版本号/UA 已一致，文档（IMPLEMENTATION-0.3.1-alpha、releases/0.3.1-alpha.md）存在但含 `__IPA_SIZE__`/`__IPA_SHA256__` 占位符，`dist/` 尚无 0.3.1 产物。

## 2. 需求核对表（用户 bug 报告 G1–G5 + 收尾）

| 需求 | 状态 | 证据 | 备注 |
| --- | --- | --- | --- |
| G1 沙盒 shell_execute 立即失败（execFailed -2）→ 自愈重连/重启 guest | 部分通过（静态） | `LinuxSandboxHealth.swift`（状态机/策略/校验器）、`LinuxSandbox.swift`（prepare 不再吞 provision 失败 + `/bin/sh` 探针 + 自动恢复去重 + 显式重试一次）、`LinuxShellExecutor.swift`（failure 分类）、`LinuxRootfsManager.reinstall` | 逻辑方向正确；有 P1-2/P1-3/P2-1/P2-2/P2-7/P2-8；未在真机/iSH 实机验证；不能进程内重启 iSH 内核，最终手段是重装 rootfs + 重开 App |
| G2 执行流展示不占位/不压输入框 | 通过（静态） | `MuseSandboxExecutionChainView.swift` `onGeometryChange` 测高 + `.frame(height: min(measured, maxHeight))` + 内联非惰性 VStack + 超限内滚 + 高度动画；`MuseSandboxStatusBar.swift` 去掉外层 `maxHeight` 帧、`showsInline` 过渡动画；详情内层滚动贴合 | 仍在 bottomBar 的 VStack/safeAreaBar 中参与布局，不是 overlay；未实机看观感与键盘/滚动交互 |
| G3 上下文用量卡片常驻占高 → 收进右上角「⋯」菜单 | 通过（静态） | `ChatView.swift` 移除底栏 `ContextUsageStrip`；`HomeView.swift` ChatTopBar 菜单新增 `home.contextUsage`（仅 `home == false` 传入 `contextSummary/openContext`）；`PokimuseContextView.swift` `ContextUsageText` 统一百分比/来源文案，sheet 顶部复用 `ContextUsageStrip` | 首页无该菜单项（符合“仅会话态”）；新 UI 测试断言方式有问题（P2-5） |
| G4 顶部毛玻璃/顶栏过大 → 减小到必要范围 | 通过（静态） | 会话态 `chatAvatar 36 + chatHeadSpacing 4 + chatPillHeight 20 + topBarPadding 6 = 66pt`（原 56+6+24+6=92）；`ChatTopBar.onGeometryChange` 回传高度；`ChatView.transcriptTopInset` iOS 26 用 `max(12, bar+4)`（默认 70pt，原 96pt），iOS<26 维持 12pt；首页 `sizes.avatar=56`、`homeAvatar=80` 不变；滚动隐藏 `.opacity(isScrolling ? 0 : 1)` 保留 | 高度减少 26pt（约 28%）；不缩放时测高 66 与常量一致；未实测首行是否仍被遮（依赖 safeAreaBar 只包 66pt 且 ScrollView 自带状态栏安全区） |
| G5 消息字体统一缩小约 1/4 | 部分通过（静态） | `Shared/Typeface.swift` `messageScale=0.75`、`messageFont/messageMonospacedFont/messageUIFont/alloMessage/messageMonospaced`；应用于 `MessageBubble`（正文/发出气泡/标题/行内代码/代码块/表格/胶囊）、`QuestionCard`、`TaskCard`、聊天内执行链/时间线（`scalesMessageText: true`），`MuseLinuxSandboxView` 传 `false` 保持终端字号 | 主消息内容已覆盖；审批/授权卡片等 transcript 内容未缩放（P2-4）；非消息 UI（顶栏/输入框/设置）未误伤；Dynamic Type 仍按同 style 缩放（Allo 分支 `Font.custom(...relativeTo:)`，回退分支 `UIFontMetrics`） |
| G6 多智能体并发 + 独立审计 | 通过 | 本报告即审计产出；任务板 task-8 | — |
| G7 收尾 0.3.1-alpha（版本/构建/推送/Release/文档） | 未验证 | `native/ios-app/VERSION`=`0.3.1-alpha`；`project-base.yml` `MARKETING_VERSION 0.3.1-alpha / CURRENT_PROJECT_VERSION 7`；`build-ipa.sh` 默认 `${POKIMUSE_BUILD_NUMBER:-7}`；3 处 UA 均 `PokiMuse-Updates/0.3.1-alpha (iOS)`（下载器 2 处、更新服务 1 处），全仓源码无 0.3.0 UA 残留；`docs/merge/IMPLEMENTATION-0.3.1-alpha.md`、`docs/releases/0.3.1-alpha.md` 已存在 | 审计时 `dist/` 最新仍是 0.3.0-alpha 的 IPA/BUILD-INFO，无 0.3.1 构建日志、无推送/Release 证据；两文档含 IPA 大小/SHA 占位符 |

## 3. 发现列表

### P1-1 `PokiTests/MessageTypefaceTests.swift:41` 使用不存在的 `Font.TextStyle.title1`，单测目标编译失败
- 级别：P1（阻断 XCTest，不阻断 app 目标构建）
- 位置：`native/ios-app/PokiTests/MessageTypefaceTests.swift:41`
- 问题：`XCTAssertLessThan(Typeface.messageBaseSize(.body), Typeface.messageBaseSize(.title1))`。`messageBaseSize` 的唯一重载参数类型是 SwiftUI `Font.TextStyle`（`Shared/Typeface.swift:69`），而 `Font.TextStyle` 只有 `.largeTitle/.title/.title2/.title3/.headline/...`，没有 `.title1`（`.title1` 是 `UIFont.TextStyle` 的成员；同文件 `Typeface.swift:233-249` 只给 `Font.TextStyle` 加了 `uiKit` 映射，未新增 `title1`）。
- 证据：`git grep 'title1' -- native/ios-app` 只有 `Typeface.swift:237`（switch 分支产出）与本测试行；IMPLEMENTATION 文档第 49 行只做了 `swiftc -parse`（仅语法解析、不做名字解析/类型检查）和 app 目标 `xcodebuild build`（不编译 `PokiTests`），所以该错误不会被现有构建暴露。
- 建议：改为 `Typeface.messageBaseSize(.title)`（或 `.title2`），并在 WSL 跑 `xcodebuild build-for-testing` / 单测目标编译确认；这是发布前产生任何 XCTest 证据的前置条件。

### P1-2 `prepare()` 在 kernel 已 boot 时重装 rootfs 后仍把状态置 `ready`（旧内核 + 新 rootfs 脑裂）
- 级别：P1（正确性/数据一致性，触发条件较窄）
- 位置：`native/ios-app/Poki/Linux/LinuxSandbox.swift:136-189`（`prepare`）、`:256-292`（`installAndValidateRootfsForBoot`）、`LinuxRootfsManager.swift:251-264`（`reinstall`）
- 问题：
  1. `prepare()` 只在入口检查 `didResetWhileBooted`（139-142）。
  2. 可到达路径：上一次 `prepare` 已 boot 内核，但 `provisionGuest()` 返回 `timedOut` 或 `exitCode != 0` 且 `failure == nil`（非 spawn 失败），走 217-236 行：登记 `.unhealthy` 并抛 `.guestUnavailable`，内核保持 booted。下一次命令再进 `prepare()`（`.unhealthy → proceed`），`installAndValidateRootfsForBoot()` 校验为 `corrupt` 时在 kernel 已 boot 状态下调用 `reinstall(keepUserData: true)`——删掉当前 rootfs、解压新 rootfs，并设置 `didResetWhileBooted = true`（`LinuxRootfsManager.swift:259-262`）。
  3. 但 `prepareLocked()` 随后 196-209 行看到 `kernel.isBooted == true` 直接跳过 boot，继续对**旧内核**执行 hooks/provision/probe；探针通过后 `prepare()` 166-169 行把状态设为 `.ready`。结果：会话显示就绪，命令在旧内核上执行（旧 meta.db 已 unlink，写入落在已删除 inode；宿主 `data/` 却指向新 rootfs），relaunch 后这些写入全部丢失，新 rootfs 也可能被旧内核的 journal/写入污染。
  4. 同一次重装还会在未取消/未等待其它 session 在途命令的情况下删除 rootfs（`performRecovery` 的 booted 分支同样如此，见 P2-2）。
- 证据：上述行号；`installAndValidateRootfsForBoot()` 返回后没有任何 `didResetWhileBooted`/`kernel.isBooted` 复查；`finishRecoveryNeedsRelaunch` 只在 `performRecovery` 路径调用，`prepareLocked` 的 install/validate 路径没有。
- 建议：`installAndValidateRootfsForBoot()` 中若 `ISHKernel.shared.isBooted`，不要直接 `reinstall`——应设置 `needsRelaunch` 并抛出（或把该分支统一路由到 `performRecovery` 的 booted 路径，结果恒为 `needsRelaunch`）；并在 `prepare()` 成功置 `ready` 之前加断言：`!LinuxRootfsManager.shared.didResetWhileBooted`，否则 `markNeedsRelaunch` 并抛出。同时建议把“内核已 boot 且校验 corrupt”直接视为终态而非可修复态。

### P1-3 校验器把非 `SQLITE_BUSY/LOCKED` 的 SQLite 错误一律判为 `corrupt`，可能误触发破坏性重装
- 级别：P1（数据安全；误判代价是重装 rootfs + 强制重开 App）
- 位置：`native/ios-app/Poki/Linux/LinuxSandboxHealth.swift:211-218`（open）、`:257-263`（prepare/step 异常）、`:274-303`（lookup）、`:305-317`（scalarInt）
- 问题：只有 `SQLITE_BUSY`/`SQLITE_LOCKED` 映射为 `.unavailable`；其余 open 失败（如 `SQLITE_CANTOPEN(14)`、`SQLITE_READONLY(8)`、`SQLITE_PERM(3)`、`SQLITE_IOERR(10)`、`SQLITE_NOMEM(7)`）以及 step 抛出的同类错误全部返回 `.corrupt`。典型误判场景：App 在 guest 写入期间被杀，`meta.db` 留下热日志（hot journal）；下次启动 `prepare()` 用 `SQLITE_OPEN_READONLY` 打开时 SQLite 无法回滚热日志，返回 `SQLITE_READONLY`/`SQLITE_CANTOPEN` → 被判 `corrupt` → `reinstall(keepUserData: true)` 删除整个 rootfs（只暂存宿主 `data/root`，其余 guest 文件、已安装包、rootfs 内配置全部丢失）并置 `needsRelaunch`。而实际上随后 boot 时内核以读写方式打开本可自动回滚热日志正常启动。
- 证据：`LinuxSandboxHealth.swift:213-218, 257-263`；`LinuxSandbox.swift:271-289`（boot 前校验 corrupt → reinstall）、`:495-500`（booted 路径 recoveryAction corrupt → reinstall）、`:513-523`（reinstallRootfs）；`LinuxRootfsManager.swift:251-263, 268-278`（重装只保留 `data/root` 宿主文件）。
- 建议：只把硬损坏判为 `.corrupt`（`SQLITE_NOTADB`、`SQLITE_CORRUPT`、表结构缺失、关键路径行缺失/stat 类型错误、宿主 busybox 缺失为空）；`READONLY/CANTOPEN/IOERR/PERM/NOMEM/PROTOCOL` 等归类为 `.unavailable` 并记录具体 code/extended code，让启动流程继续尝试 boot（内核会自行回滚热日志）；若要彻底消除只读打开的限制，可在 kernel 未 boot 时先做一次读写打开/PRAGMA quick_check（或复制到临时副本校验）。另可把 `sqlite3_extended_errcode` 写入 detail 便于设备日志定位。

### P2-1 校验器未检查宿主 `data/bin/sh`（符号链接目标文件）与 `data/bin` 目录
- 位置：`LinuxSandboxHealth.swift:172-176, 197-203`
- 说明：`/bin/sh` 在 Alpine rootfs 中是 12 字节符号链接文件（zip 中 `alpine-rootfs/data/bin/sh` 长度 12，内容指向 `/bin/busybox`）。校验只检查 meta.db 中 `/bin/sh` 的 stat 类型为 symlink/regular，以及宿主 `data/bin/busybox` 非空；若宿主 `data/bin/sh` 缺失/为空而 busybox 正常，校验仍判 healthy → 探针失败 → reprovision → needsRelaunch，用户重开 App 后再次同样循环（因为校验永远 healthy，不触发重装）。
- 建议：补充校验宿主 `data/bin` 为目录、`data/bin/sh` 存在且非空（或等于 `data/bin/busybox` 的内容/符号链接目标），并加入单测。

### P2-2 kernel 已 boot 时重装 rootfs 与在途命令/旧内核 journal 的并发风险
- 位置：`LinuxSandbox.swift:407-523`（`performRecovery`/`reinstallRootfs`）、`LinuxRootfsManager.swift:251-263`
- 说明：`reinstallRootfs` 在旧内核仍运行时删除 rootfs 目录并解压新 rootfs；期间未调用 `cancel(session:)`/`stopAll()`，也未等待 `inflight` 清空，其它 session 的命令可能正在 rootfs 内写文件。旧内核仍持有已 unlink 的 meta.db fd，SQLite journal 文件名按路径派生（`meta.db-journal`），若旧连接之后再提交，理论上会在新 rootfs 目录创建/回滚 journal，存在污染新 meta.db 的风险。当前以 `needsRelaunch` 阻断后续命令，但无法阻止内核里已在运行的进程。
- 建议：`reinstallRootfs` 前先取消/等待在途命令（`stopAll` + 等待 inflight 为空）；评估在已 boot 状态下改为“只标记 corrupt + needsRelaunch，把重装推迟到下次启动（未 boot）时执行”，从根上避免在运行中的内核下替换 rootfs。至少应把该限制写进实现文档的边界说明。

### P2-3 `keepUserData` 只保留宿主 `data/root` 文件，不保留 fresh meta.db 中不存在的 paths/stats 行
- 位置：`LinuxRootfsManager.swift:268-278, 324-337`
- 说明：`preserveGuestRootForReset` 把 `rootfs/data/root` 复制到 `LinuxRootfsKeptData/root`，重装后 `restoreKeptUserDataIfNeeded` 复制回新 rootfs 的 `data/root`（先删除新 rootfs 自带 /root）。但新 rootfs 的 `meta.db` 来自捆绑归档，不含用户在 /root 下新建文件/目录的 `paths/stats` 行；iSH fakefs 以 meta.db 为准（本项目 `LinuxFakefsMetadata.swift:4-25` 的注释与 repair 逻辑只针对 `/var/poki`），这些用户文件在 guest 中很可能不可见。这是 0.3.0 `reset(keepUserData:)` 的既有行为，本轮自动重装复用同一路径，使“保留 guest /root”的宣传在自动恢复路径上也成立不了。
- 建议：实现文档不要把 keepUserData 表述为完整保留 /root；如需真正保留，需在重装后把旧 meta.db 中 `/root` 子树的 paths/stats 行合并进新 meta.db（或至少明确“仅恢复归档内已有路径的文件内容”）。另注意 `preserveGuestRootForReset` 在 `data/root` 不存在时直接 return，会遗留上一轮的 `LinuxRootfsKeptData` 并在下次安装时被恢复（陈旧数据回灌），建议此时清理旧暂存目录。

### P2-4 G5 覆盖不完整：审批/授权卡片等 transcript 内容未缩放
- 位置：`native/ios-app/Poki/Chat/ChatView.swift:1488`（`note.summary` 用 `.allo(.subheadline)`）、`:1494`（`note.reason` 用 `.allo(.footnote)`）、`:1491/1498`；`ChatView.swift:237/246/253`（底栏提示）等
- 说明：`MessageBubble`、`QuestionCard`、`TaskCard`、聊天内执行链文本均已用 `.alloMessage`/`.messageMonospaced`；但消息列表里的审批/授权请求卡片（`ApprovalNote` 样式，1476-1504 行）正文仍是原始字号，系统提示行（如 237-253 行的 footnote）也未缩放。用户要求“消息字体统一缩小约 1/4”，这部分视觉上仍偏大。
- 建议：按“消息列表内容”口径把 1488/1491/1494/1498 一并改为 `.alloMessage(...)`（注意 don't 改到输入框/顶栏/设置等非消息 UI）；或在实现文档中明确“仅聊天气泡/问答/任务卡/执行链”，与用户预期对齐。

### P2-5 新 UI 测试 `ChatContextUsageUITests` 的 sheet 内断言很可能失败（未实跑）
- 位置：`native/ios-app/PokiUITests/ChatContextUsageUITests.swift:19, 25`；`PokimuseContextView.swift:136-151`
- 说明：默认密度 `.detailed`（`ChatViewDensity.defaultValue`），sheet 内 `ContextUsageStrip` 走 expanded 分支；由于 `onTap == nil`，渲染为普通 `VStack` + `.accessibilityElement(children: .combine)` + `.accessibilityIdentifier("context.usageStrip")`，未附加 button trait。XCUITest 的 `app.buttons["context.usageStrip"]` 很可能匹配不到（元素类型为 other/staticText）。另外第 19 行在菜单已打开时断言 `app.buttons["context.usageStrip"].exists == false`，属于弱断言（应关闭菜单后再查主界面）。
- 建议：把该断言改为 `app.otherElements["context.usageStrip"]` 或 `app.descendants(matching: .any)["context.usageStrip"]`，或给 sheet 内只读卡片加 `.accessibilityAddTraits(.isStaticText/.isButton)`；把负向断言移到 dismiss 之后。该文件头部已注明“Not run yet”，实跑后再确认。

### P2-6 `MuseSandboxTimelineView` 在本 app 目标内无调用点
- 位置：`Modes/MuseSandboxTimelineView.swift`（整文件改动约 100 行）；`git grep 'MuseSandboxTimelineView' -- native/ios-app` 只命中自身定义、`Style` 枚举引用（`MuseSandboxExecutionChainView.swift:13`、`MuseSandboxExecutionChain.swift:114`）和自身 preview 常量
- 说明：执行链面板实际只用 `MuseSandboxExecutionChainView`；对 `MuseSandboxTimelineView` 的测高/字体改动在本构建里是死代码，不产生回归但也不被 UI 验证。
- 建议：确认是否有其它入口（或预览/未来页面）会用到；若无，记录为“为一致性同步修改的死代码”，避免误以为它承担了 G2/G5。

### P2-7 探针健康但重试后命令仍失败时强制 `needsRelaunch`，可能过度升级
- 位置：`LinuxSandbox.swift:633-657`（`trigger: "post-retry"`, `allowProbeRecovery: false`）、`LinuxSandboxHealth.swift:400-405`
- 说明：`allowProbeRecovery: false` 使 `probeDecision` 在探针成功时也返回 `.markNeedsRelaunch`，随后 `run()` 强制调用 `finishRecoveryNeedsRelaunch`。也就是说只要“第一次 spawn 失败 → 恢复（探针成功）→ 重试仍 spawn 失败”，即使探针证明 `/bin/sh` 能跑，也会把整个沙箱置为 `needsRelaunch` 直到重开 App。对命令特定的失败（例如超大 stdin、特定 fd/资源条件）属于过度升级。
- 建议：探针成功时不置 `needsRelaunch`，保持 `ready` 并返回原错误文本；仅在探针失败且 reprovision 无效时升级。若保留现状，应在日志/文档说明这是有意的“停止循环”策略。

### P2-8 健康状态未在 UI 暴露（无观察者）
- 位置：`LinuxSandboxHealth.swift:86-120`（通知）、`MuseSandboxRuntime.swift:410-425`（`resolvedReadiness`）
- 说明：全 app 目标内没有 `PokiLinuxSandboxHealthDidChange` 的订阅者；`resolvedReadiness` 只区分 `.ready/.rootfsInstalled/.notInstalled`，`unhealthy` 与 `needsRelaunch`（非重装导致时）都显示为 `.rootfsInstalled`。用户只能从模型收到的 shell 错误文案得知“重开 App”，Muse 状态栏/终端不会提示“沙箱已损坏/需重开”。`detail`、`isRecovering` 字段目前只进日志。
- 建议：在 `MuseSandboxStatusBar`/`MuseSandboxRuntime` 订阅健康通知，`needsRelaunch` 时显示明确的状态条文案（本地化 ModeCopy），恢复中显示 `isRecovering`。

### P2-9 其它小项
- `LinuxSandbox.swift:608/620` `var retriesUsed` 自增后不再被读取（死存储，仅编译告警级）；`LinuxSandbox.swift:583` prepare 失败返回的 `LinuxCommandResult` 未带 `failure`（为 nil，行为正确，仅不一致）。
- `PokimuseContextView.swift:3-5` 顶部注释仍写“shown in the conversation page under the top bar area”，与“已移入菜单、仅 sheet 内展示”不符。
- `LinuxRootfsValidator.validate` 的 `sqlite3_busy_timeout(db, 1500)` 在 `sqlite3_open_v2` 成功后设置，正确；`lookup` 中 `IN`/JOIN 形状与 `LinuxFakefsMetadata` 文档的 `paths(path blob, inode)`/`stats(inode, stat blob 16 字节 LE ish_stat: mode,uid,gid,rdev)` 一致，mode 解析（前 4 字节 LE）与 `LinuxFakefsMetadata.swift:645-663` 一致，未发现 schema/字节序错误。
- `LinuxShellExecutor` 的 timeout/cancel 映射：pid<0 分支 `-2→execFailed`、`-1→processCreationFailed`、`-3→timeout`、`-4→cancelled`，默认 `.unknown`；超时看门狗返回 `timedOut: true, failure: .timeout`；取消返回 `.cancelled`。策略 `shouldRecoverAndRetry` 明确排除 `timedOut`/`taskCancelled`/`exitCode != -1`/`healthStatus != .ready`，不会把超时/取消误判为 spawn 失败，也不会重试普通非零退出。

## 4. 已验证（静态）

1. **变更清单**：`git status --porcelain` 21 M + 5 ??；`git diff --check` 通过（无空白/冲突标记）；ObjC 文件（`ISHShellExecutor.m` 等）未改动。
2. **失败分类向后兼容**：`LinuxCommandResult` 新增 `failure: LinuxShellFailureKind?` 并显式提供 `init(output:exitCode:timedOut:failure: = nil)`；全仓 `LinuxCommandResult(` 构造点（`LinuxShellExecutor.swift:183/213/241`、`LinuxSandbox.swift` 各返回点、新测试）全部核对，旧的 3 参数调用仍可编译；`LinuxSandboxError` 新增 `guestUnavailable/.unhealthy` 后全仓无其它 `switch` 穷举点被破坏。
3. **恢复策略**：`shouldRecoverAndRetry` 仅接受 `execFailed/processCreationFailed`；`retriesUsed < 1`；`recoveryAction` 未 boot→`bootFresh`，booted+corrupt→`reinstallRootfs`，booted+healthy/unavailable→`reprovisionGuest`；`prepareDisposition` `needsRelaunch→refuseNeedsRelaunch`；`recoverFromFailure` 用 `recoveryState` 共享同一 `Task` 并按 id 清理（actor 内先赋值再 `await`，去重窗口正确）；`probeGuest` 绕过 `run()` 不递归；`run()` 取消/epoch 变化在恢复后重试前再次检查。
4. **rootfs 校验数据形状**：只读检查了 `native/ish/resources/alpine-rootfs.zip`：含 `alpine-rootfs/meta.db`（94,208 B）、`data/bin/sh`（12 B，符号链接目标文件）、`data/bin/busybox`（919,304 B 非空）、`data/root/`；与校验器假设（`/bin` 目录、`/bin/sh` symlink/regular、`/bin/busybox` regular+可执行位、宿主 `data/bin/busybox` 非空）一致。SQLite 表名 `paths/stats`、path 为 UTF-8 blob、stat 16 字节 mode 在偏移 0 LE，与既有 `LinuxFakefsMetadata` 完全一致。
5. **数据安全边界**：`reinstall(keepUserData: true)` 只在 `validation.isCorrupt` 时调用（`LinuxSandbox.swift:271-277, 495-500`）；宿主会话目录 `Application Support/Poki/LinuxSessions` 位于 rootfs 之外（`LinuxRootfsManager` 只动 `LinuxRootfs`、`LinuxRootfsKeptData`、staging/broken 目录），重装不触碰；本轮 diff 未新增密钥/令牌/凭据，未新增删除类操作（`discardExistingRootfs` 为既有实现）。
6. **版本/UA 一致性**：`VERSION`、`project-base.yml:25-26`、`build-ipa.sh:74`、3 处 UA 均为 0.3.1-alpha / build 7；源码/工具中无 `0.3.0-alpha` UA 残留（旧值仅出现在 `docs/merge/AUDIT-0.3.0*`、`IMPLEMENTATION-0.3.0*` 历史文档）。
7. **UI 静态核对**：
   - `ChatTopBar` 成员顺序 `sizes,status,home,busy,openThreads,newConversation,openDetails,openModel,openCustomization,contextSummary,openContext,onHeightChange` 与 `ChatView.swift:208-222` 调用一致；另一调用点 `AppInterfaceSize.swift:211` 使用默认值，不受影响。`HomeSizes.chatAvatar` 存在（`HomeView.swift:69`）；`PokiFlight` 与 `PokiHead` 会话态都用 36pt（`HomeView.swift:183, 243`），首页保持 56/80。
   - 会话态高度静态推算：`PokiHead = 36 + 4 + 20 = 60`；`HStack` 按钮 44 < 60，外层 `.padding(.top,2/.bottom,4)` → 66；`topBarPictureSide(36) > sizes.button(44)` 为 false 故按钮无需再下移；`HomeMotion.chatTopBarHeight = 66` 与实测默认值一致。首页 56+6+24+6=92，按钮顶距 (56-44)/2=6。
   - `ContextUsageStrip` 全仓仅剩 `PokimuseContextView.swift:238` 一个调用点（底栏已移除）；`ContextUsageText` 百分比取整、来源与旧 `ContextUsageStrip` 公式一致（`fraction * 100` 四舍五入、`usage.isEmpty ? contextSourceLabel : sourceSummary`）。
   - `MuseSandboxExecutionChainView` 属性顺序与两个调用点（`MuseSandboxStatusBar.swift:328`、`MuseLinuxSandboxView.swift:62`）参数顺序一致；`scalesMessageText: false` 仅传给终端视图；`Style` 嵌套枚举存在；`estimatedInlineHeight` 公式与测试期望值一致（行数 2 含 header=96、不含=68、0 行=8）。
   - `Typeface`：`messageFont/messageMonospacedFont/messageUIFont` 与 `Font.alloMessage/.messageMonospaced` 签名自洽；`usesAllo` 回退分支返回 `Font(UIFont)`；`messageUIFont` 复用同文件 `uiFont(size:_:face:)`（非 POKI_APP 编译时也定义）；`MessageBubble.swift:98-99` 的 `?? UIFont.preferredFont(...)` 类型正确。
8. **既有测试影响**：`PokiTests/PokiUITests` 中无对已删除 `ContextUsageStrip` 底栏、`96pt` inset、`ContextUsageStrip(onTap:)` 旧签名或 `LinuxCommandResult` 旧成员逐一匹配的断言（grep 核对）；`LinuxFakefsRepairTests` 已先例 `import SQLite3`，测试目标可链接 SQLite3。

## 5. 未验证 / 风险与后续

1. **XCTest / PokiUITests 未运行**：本机为 Windows，无 Swift/Xcode；且 P1-1 使 `PokiTests` 当前无法编译，必须先修。`ChatContextUsageUITests` 未实跑且预期有元素类型问题（P2-5）。
2. **真机/iSH 实机未验证**：G1 的完整路径（execFailed → 恢复 → 探针/provision → 重装 → needsRelaunch → 重开 App 后 boot 成功）均无设备日志/屏幕证据；真实 `do_execve` errno、`meta.db` 的 journal 模式（是否会出现 P1-3 的热日志场景）未在设备确认。
3. **UI 观感未验证**：顶栏 66pt 后首行是否仍被 soft scroll edge 遮住、执行链面板在 bottomBar/safeAreaBar 内的高度动画与键盘交互、字体 12.75pt 在中文/等宽下的可读性，均需 Simulator/真机截图核对（仓库 AGENTS.md 要求 UI 改动附前后截图）。
4. **构建/发布未验证**：审计时 `dist/` 无 `PokiMuse-0.3.1-alpha.ipa` / `BUILD-INFO-0.3.1-alpha.json`，无本轮 `xcodebuild` 日志；`docs/merge/IMPLEMENTATION-0.3.1-alpha.md` 与 `docs/releases/0.3.1-alpha.md` 中 IPA 大小/SHA-256 仍是占位符；推送、GitHub/Gitee Release、live 更新证据均未见。IMPLEMENTATION 第 49 行声称的 `swiftc -parse` 不能替代类型检查，不能证明 `PokiTests` 可编译（与 P1-1 一致）。
5. **建议的发布门槛**：修 P1-1 并在 WSL 跑通 `build-for-testing` + `PokiTests`（至少 `LinuxSandboxHealthTests`、`MessageTypefaceTests`、`ChatTopBarSlimTests`、`MuseSandboxExecutionChainTests`、`ContextUsageTests`）；修 P1-2/P1-3；重新构建 IPA 并回填文档占位符；真机至少验证 Muse shell 正常、字体会话观感、⋯ 菜单用量入口与执行链面板高度。


---

# 复核（r2，2026-12-20）

- 复核方式：只读复查修复后的 `LinuxSandbox.swift:136-307, 615-663`、`LinuxSandboxHealth.swift:189-293`、`LinuxSandboxHealthTests.swift:33-52, 245-252`、`MuseSandboxStatusBar.swift:73-95`、`ChatView.swift:1485-1501`、`ChatContextUsageUITests.swift:19, 25`、`MessageTypefaceTests.swift:41`；`git diff --stat` = 21 M + 8 ??（新增 3 个未跟踪文档/源码路径）；`git diff --check` 仍干净。

## 复核结论

**P0=0，P1=0，P2=6（4 项已知限制保留 + 2 项残留小项）。静态层面可发布（r2 产物 + 测试证据落地后即可）。**

| 原编号 | 复核状态 | 核对要点 |
| --- | --- | --- |
| P1-1 `.title1` 编译错误 | **已关闭** | `MessageTypefaceTests.swift:41` 已改为 `.title`（`Font.TextStyle` 合法成员）；同文件其余 `Font.TextStyle` 用法核对无误 |
| P1-2 booted 状态下重装后置 ready | **已关闭** | `installAndValidateRootfsForBoot()` 在 `validation.isCorrupt && ISHKernel.shared.isBooted` 时不再调用 `reinstall`，改为 `markNeedsRelaunch` + `throw .needsRelaunch`（276-283 行）；`prepare()` 在 `prepareLocked()` 返回后复查 `didResetWhileBooted`，为真则 `markNeedsRelaunch` + `throw`，不再置 `.ready`（166-171 行）。错误路径 `catch` 只在状态仍为 `.preparing` 时改写为 `.unhealthy`，`needsRelaunch` 不会被覆盖；等待者收到抛出错误。booted 时的 corrupt 由“重装”改为“下次启动（未 boot）再重装”，与 `performRecovery` 的 booted 分支一致 |
| P1-3 SQLite 错误误判 corrupt | **已关闭** | 新增 `isTransientSQLiteError(code & 0xFF)`：BUSY/LOCKED/READONLY/CANTOPEN/IOERR/PERM/NOMEM/PROTOCOL/FULL → `.unavailable`（open 失败 228-230 行、`ValidationError` catch 270-273 行）；NOTADB/CORRUPT/缺行/stat 类型错/缺表/宿主文件缺失仍 `.corrupt`；非 `ValidationError` 的 catch 兜底改为 `.unavailable`（275-277 行）。`prepare` 对 `.unavailable` 仅记日志并继续 boot（304-306 行），内核可以读写方式打开并回滚热日志 |
| P2-1 缺宿主 `data/bin/sh` 校验 | **已关闭** | `LinuxSandboxHealth.swift:205-216` 校验 `data/bin/sh` 存在且类型为 regular/symlink、regular 时 size>0；错误文案含 `data/bin/sh`。真实归档里 `data/bin/sh` 为 12 字节 regular 文件，可通过。测试夹具 `setUpWithError` 补写 `data/bin/sh`（40 行），新增 `testValidatorDetectsMissingOrEmptyHostSh`（245-251 行）与实现文案一致 |
| P2-4 审批卡片未缩放 | **已关闭** | `ChatView.swift:1488-1498`（ApprovalNoteCard）summary/context/reason/allow 文案改为 `.alloMessage(...)`；标题/时间戳/图标属元信息保持原字号，合理。底栏/输入框/顶栏/设置等非消息 UI 未被误改 |
| P2-5 UI 测试元素类型 | **基本关闭** | `ChatContextUsageUITests.swift:19, 25` 改用 `app.descendants(matching: .any)["context.usageStrip"]`，可匹配合并后的非 button 元素；第 19 行负向断言仍在菜单打开期间执行，属弱断言（非失败项），实跑时建议关闭菜单后再查（保留为残留小项） |
| P2-7 探针成功仍强制 needsRelaunch | **已关闭** | `LinuxSandbox.swift:647-652`：恢复成功 + 重试仍为可重试失败时只 `NSLog` 并原样返回第二次失败结果，不再 `finishRecoveryNeedsRelaunch`，health 保持 `.ready`；恢复失败（`.needsRelaunch` 结果）分支仍返回清晰 unhealthy 文案（653-659 行）。无未使用变量告警 |
| P2-8 健康状态未在 UI 暴露 | **部分关闭（残留）** | `MuseSandboxStatusPresenter.readinessDetail(_:health:)` 新增默认参数 `LinuxSandbox.shared.health`（nonisolated，线程安全），`needsAppRelaunch` / `isRecovering` 返回中英繁三语状态文案并保留 workspace 路径；默认参数在读取时求值，既有单测（health 初始态）行为不变。**残留**：全 app 目标仍无 `PokiLinuxSandboxHealthDidChange` 订阅者，`strip` 仅在其它已观察状态（如 `live.activity?.token`）变化时重渲染，`isRecovering` 可能不会实时显示；且 P1-2 的“booted 时发现 corrupt、重装推迟到下次启动”路径也会显示“沙箱已自动修复”，措辞略早于实际重装（下次打开 App 会先重装再启动，结果正确） |
| P2-2 booted 重装并发 / P2-3 keepUserData meta 行 / P2-6 死代码 / P2-9 小项 | **保留（已知限制）** | 本轮未改，与 lead 说明一致；其中 P1-2 修复后，`prepare` 路径已不再于 booted 状态重装，P2-2 仅剩 `performRecovery` 的 booted+corrupt → `reinstallRootfs` 一条路径（立即置 `needsRelaunch`，但仍未先取消/等待在途命令，旧内核 journal 理论风险保持记录）；P2-3 keepUserData 仍只恢复宿主 `data/root` 文件、不合并 meta 行且 root 不存在时残留旧暂存目录；`MuseSandboxTimelineView` 仍无调用点；`retriesUsed` 死存储、`PokimuseContextView.swift:3` 过时注释仍在 |

## 复核新增/残留 P2

- **P2-10（残留，原 P2-5 负向断言）** `ChatContextUsageUITests.swift:19` 在菜单展开时断言主界面不存在 `context.usageStrip`，该断言几乎恒真；建议在 sheet 关闭、菜单收起后再断言主界面底栏无该元素。
- **P2-11（残留，原 P2-8 UI 刷新/措辞）** `MuseSandboxStatusBar`/`MuseSandboxRuntime` 未订阅 `LinuxSandboxHealthStore.didChangeNotification`，恢复中/需重开状态可能滞后到下一次渲染；`needsAppRelaunch` 的“沙箱已自动修复”文案在“booted 发现 corrupt、重装推迟到下次启动”时略不准确，建议改 “沙箱需要重新打开 App 以完成修复”，或在 `LinuxSandboxHealth.detail` 基础上区分 repaired/deferred。

## 复核后仍未验证

1. **XCTest/PokiUITests 仍未在本机运行**（Windows 无 Swift/Xcode）：P1-1 已解除 `PokiTests` 的确定性编译错误，但 `LinuxSandboxHealthTests`、`MessageTypefaceTests`、`ChatTopBarSlimTests`、`MuseSandboxExecutionChainTests`、`ChatContextUsageUITests` 的实跑结果仍需 WSL/Simulator 证据。
2. **r2 构建产物未验证**：lead 称 r1 已成功（IPA 81,981,501 B，SHA `a9dadbe6…`，不含本轮复核修复）、r2 重建中；审计时 `dist/` 仍未见 0.3.1 IPA/BUILD-INFO（以实际落盘为准），`IMPLEMENTATION-0.3.1-alpha.md`/`docs/releases/0.3.1-alpha.md` 中 IPA 大小/SHA-256 需回填 r2 数据，并与最终 IPA `Info.plist`（0.3.1-alpha / build 7）核对。
3. **真机/iSH 实机与 UI 截图观感**仍缺证据（G1 恢复闭环、G2/G4 布局与键盘交互、G5 12.75pt 中文/等宽可读性）；按仓库 AGENTS.md 需附前后截图。
4. **发布证据**（两端推送、GitHub/Gitee Release、live 更新）未见。

## 可发布判断（更新）

- 静态代码：**通过**。P0=0、P1=0；3 个 P1 与 P2-1/4/5/7 已按报告修复且复核无误，未发现新 P0/P1；P2-8 部分关闭，其余为已声明接受的已知限制。
- 发布前清单：① r2 重新构建成功并产出 `dist/PokiMuse-0.3.1-alpha.ipa` + `BUILD-INFO-0.3.1-alpha.json`（版本 0.3.1-alpha / build 7），回填两份文档的 `__IPA_SIZE__`/`__IPA_SHA256__` 占位符；② 在 WSL/Simulator 至少编译并运行 `PokiTests`（含 `LinuxSandboxHealthTests` 新增用例、`MessageTypefaceTests`、`ChatTopBarSlimTests`、`MuseSandboxExecutionChainTests`）并记录结果；③ 推送两端、发布 Release 并核对资产；④ 真机至少验证 Muse shell、⋯ 菜单用量入口、执行链面板与字体观感。
