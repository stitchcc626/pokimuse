# PokiMuse UI Fix Round v5 独立审计报告（2026-12-20，r2）

## 1. 结论

- **最终结论：通过（P0 = 0，P1 = 0）**。P1-1、P1-2、P1-3 均已关闭/确认：最终构建显式带 `POKIMUSE_BUILD_NUMBER=2`，`build-ipa.sh:73` 默认值已改为 `${POKIMUSE_BUILD_NUMBER:-2}`，本地产物与远端 Release（commit `73ddd09`）一致，Info.plist `CFBundleVersion=2`、`BUILD-INFO.json build=2`、live 更新脚本输出 `UPDATE_LIVE_OK` / `MODEL_UPDATE_OK`（0.2.0(1) → `updateAvailable`；安装后 0.2.1-alpha(2) → `upToDate`）。保留 P2 质量项与“未执行 `PokiTests`/无 Simulator/真机动态验证”的限制，见第 5、7 节。
- 静态功能面：G1（Muse 状态条 / tool_title / 模式门控 / 共享工作区）、G2（更新模型与视图逻辑）、G3（QuickRequest 启动确认 + 失败自动回退、decider 核对）、G4（模式选择按钮选中态）均有对应实现，未发现越界模块改动、明文凭据或新的注入面。
- 首轮发现的 P1 及修复复核：
- P1-1 复核（已关闭）：`Computer.swift:883` 改为 `observedBundleID: reading.foreground?.bundleID`，launch 错误路径 `observedBundleID: nil`（`:2321`）；`QuickRequest.swift:30-31` 收紧为 `readApp == bundle || (readApp == nil && observedBundleID == bundle)`；`QuickRequestFallbackTests.swift:37-43` 新增“readApp 不同/observed 匹配拒绝、readApp 匹配/observed 不同通过”用例。旧 `lastForeground` 回填路径不再作为 observed 证据。
- P1-2 复核（已关闭，静态）：新增 `QuickRequestChatFallbackTests.swift`（:71-110）覆盖 quick-open 失败→同轮 `runModel`、模型回复仅 1 次、无本地 `Done.`、AppLog 含 `quick open could not verify com.apple.calculator; handing off to the model`，以及成功时仅 1 次 `Done.` 且不调模型。测试 helper 均 internal 可复用，`SessionScreenTransport` 的 foreground 来自 `/wda/activeAppInfo`，成功/失败条件成立。**限制：最终未运行 `PokiTests`（无 Simulator/真机），该回归仅在编译解析与静态代码/测试逻辑层面确认。**
- P1-3（已关闭）：`tools/pokimuse-build/build-ipa.sh:73` 已改为 `CURRENT_PROJECT_VERSION="${POKIMUSE_BUILD_NUMBER:-2}"`，不再默认为 1；本次最终构建命令显式 `POKIMUSE_VERSION=0.2.1-alpha POKIMUSE_CHANNEL=alpha POKIMUSE_BUILD_NUMBER=2`，`project-base.yml:25-26` 同步 `0.2.1-alpha`/`2`；独立核对 `dist/PokiMuse-0.2.1-alpha.ipa` 为 81,482,312 B、SHA-256 `4a3836756585019b1e87437ac57027f8f5b89ada383573afbad3b6560f62d94c`，`dist/BUILD-INFO-0.2.1-alpha.json` `build=2` 且 sha/size 一致。
- 校验证据边界：本次只读审计；独立运行 `swiftc -parse`（首轮 15 个、复核轮 6 个关键 Swift 文件）退出码 0、`bash -n tools/pokimuse-build/build-ipa.sh` 退出码 0；独立复核最终 commit、dist 文件大小/SHA-256/BUILD-INFO、GitHub/Gitee Release 元数据。未运行 iOS Simulator/真机、`PokiTests`、iSH 沙箱、xcodebuild 或真实 IPA 下载安装（最终构建与 live 脚本输出由 lead 提供，见第 7.3 节）。
- 复核轮校验：对 `Computer.swift`、`ChatModel.swift`、`QuickRequest.swift`、`PokimuseUpdateDownloader.swift`、`QuickRequestFallbackTests.swift`、`QuickRequestChatFallbackTests.swift` 再跑 `swiftc -parse` 退出码 0；仍未执行 `PokiTests`、xcodebuild 与真实 Release 下载。

## 2. 审计范围与方法

- 工作区：`D:\workspaces\deepseekworkspace\pokimuse`（只读审查；唯一写入本报告）。
- 审查对象（最终）：上述 17 个文件 + 新增 `MuseSandboxStatusBar.swift`、`QuickRequestFallbackTests.swift`、`QuickRequestChatFallbackTests.swift`、两个 `verify-updates-*live.swift` 脚本，以及本报告，均已纳入最终提交 `73ddd091042642a5c8f53015785d86151ee35ece`（`git show --stat` 共 27 个文件）；工作区另有 lead 对 `docs/merge/IMPLEMENTATION-0.2.1-alpha.md`、`docs/releases/0.2.1-alpha.md` 的后续修改及本报告最终证据更新（未提交，不影响 `73ddd09` 产物）。
- 对照材料：共享任务 task-7/8/9 的交付范围与验收要求、`PokiCore` 的 `ToolResult`/`ToolAnswer`/`Computer.readAndReply`/`Runner.read` 链路、`QuickFixes`/`AuxiliaryDecider`/`ChatOnlyDecider` 现状、Release 解析/版本比较/URL 策略、`project-base.yml` 与 `tools/pokimuse-build/build-ipa.sh`、既有测试 `QuickRequestTests`、`PokimuseUpdatesTests`、`ChatHarnessTests`。
- 方法：逐 hunk 阅读 diff；全局检索 `observedBundleID`、`museToolTitle`、`tool_title`、`loadBuildInfo`、`User-Agent`、`composer.mode` 等符号；追踪 ChatModel → AppModel.runTool → PokiCore.callTool → Computer 的返回值传播；追踪 UpdatesModel → Fetcher → parser/compare 的调用链；静态推演并发/取消/缓存。

## 3. P0（阻断）

- 无。

## 4. P1（高优先级）

### P1-1 QuickRequest 的 `observedBundleID` 可能沿用旧的 `lastForeground`，把未确认的启动判为已打开（证据新鲜度回归）
- **复核状态：已关闭（静态；`PokiTests` 未执行）**。现行代码 `Computer.swift:883` 使用 `reading.foreground?.bundleID`；`QuickRequest.swift:30-31` 已收紧；新增测试覆盖冲突组合。以下为首次发现记录。
- 位置：`native/ios/PokiCore/Sources/PokiCore/Computer.swift:883`（`observedBundleID: lastForeground?.bundleID`）、`Computer.swift:502`（`lastForeground = reading.foreground ?? lastForeground`）、`native/ios/PokiCore/Sources/PokiCore/Screen.swift:847-853,897-899`（`Runner.read` 在树读失败时 `Reading.foreground` 可以为 nil）、`native/ios-app/Poki/Chat/QuickRequest.swift:28-31`、`native/ios-app/PokiTests/QuickRequestFallbackTests.swift:33-35`。
- 现象：`readAndReply` 新加的 `observedBundleID` 取的是可被旧值回填的 `lastForeground`，而不是本次 `Reading` 的前台。`Runner.read` 在 AX 树失败但截图成功时返回 `reading.elements == []`、`reading.notes` 非空、`reading.png != nil`，若 `RunnerError.foreground` 为空则 `reading.foreground == nil`；`readAndReply` 此时不会早退（495 行只在 `png == nil && elements.isEmpty` 时以错误返回），继续执行 502 行 `lastForeground = nil ?? 上次值`，再在 878-886 行以 `isError` 取决于 `error`（此处可为 nil）返回 `observedBundleID` = 上一次的前台 bundle。
- 影响：`QuickRequest.verified` 现在用 `readApp == bundle || observedBundleID == bundle` 判定成功。若上次 `lastForeground` 恰好就是目标 app（例如重复打开、重试或此前已在前台的 app），而本次启动后树读失败、截图实际显示的是别的页面/系统弹窗，就会被误判为“已打开”并回复 `Done.`，绕过自动回退模型。这不是授权绕过，但属于启动确认的证据回归，违背 `QuickRequestTests.swift:19` 原有的“OnlyFreshForegroundEvidenceCanConfirmAnOpen”语义。
- 修复建议：
  1. 在 `readAndReply` 把 `observedBundleID` 改为本次读取的前台证据：`observedBundleID: reading.foreground?.bundleID`（树成功时会由 `t.foreground` 填充，树失败时保留 `RunnerError.foreground` 带回的新鲜前台；不要回落到旧的 `lastForeground`）。这样“树未读但前台已知”的真实场景仍能通过，树失败且前台未知时会进入新的自动回退模型路径。
  2. 顺手收紧 `QuickRequest.verified`：`answer.readApp == bundle || (answer.readApp == nil && answer.observedBundleID == bundle)`，避免未来出现 `readApp` 一个 app、`observedBundleID` 另一个 app 时仍按 OR 通过；并补冲突用例测试。
  3. 增加回归测试：在 `QuickRequestFallbackTests` 或 `PokiCoreTests` 覆盖 `readApp == nil && observedBundleID == nil` 拒绝、以及 `readAndReply` 在树失败/截图成功且 `Reading.foreground == nil` 时 `observedBundleID` 为 nil（不会返回旧的 lastForeground）。

### P1-2 `ChatModel` quick-open 失败自动回退模型缺少回归测试，旧代码回退后测试集仍全过
- **复核状态：已关闭（静态；`PokiTests` 未执行）**。新增 `native/ios-app/PokiTests/QuickRequestChatFallbackTests.swift` 覆盖失败自动回退与成功单次本地回复；helper 可见性与 quick-open 判定链路已静态核对。无 Simulator/真机故未运行 XCTest，限制如实保留。以下为首次发现记录。
- 位置：`native/ios-app/Poki/Chat/ChatModel.swift:1024-1059`（尤其 1040-1046 的 `runModel` 回退、1051-1058 的单次回复逻辑）；`native/ios-app/PokiTests/QuickRequestFallbackTests.swift:1-72`；既有 `native/ios-app/PokiTests/QuickRequestTests.swift:19-33`、`ChatHarnessTests.swift:2241-2270`。
- 现象：`QuickRequestFallbackTests` 只测 `QuickRequest.verified` 的 `ToolAnswer` 合成值、`match` 和默认 `observedBundleID`；没有任何测试执行/验证“已知 app quick open 验证失败 → 同一轮自动调用 `runModel` → 不出现旧的‘我无法确认是否已打开目标页面…’提示且模型回复只出现一次”。把 `ChatModel.swift:1025-1059` 的回退逻辑恢复为旧代码，当前新增测试仍全部通过。
- 影响：本轮 G3 的核心修复没有自动化保护，后续重构/合并很容易重新引入“持续提示重试时会使用模型”的回归；不符合 `AGENTS.md` “Every bug fix needs a regression test that reproduces the defect before the fix and passes after it”。另外 `MuseToolTitle` 状态条与 `museToolTitle` 活动设置/清除也无测试覆盖。
- 修复建议：在 `ChatHarnessTests` 用现有 `FakeCompletions` + 测试宿主注入一个会失败的 quick open `do`（返回无 `readApp`/`observedBundleID` 的 `ToolAnswer`），开启 `SpeedOptions.instantKey` 后发送“open Notes”并断言：① 模型端点收到请求；② 聊天中只出现模型回复，不出现旧的 fallback 文案；③ 日志包含 `quick open could not verify com.apple.mobilenotes`；④ 成功 quick open 只出现一次 `Done.`。再补一个 `museToolTitle` 在工具执行期间非空、结束后/stop 后为 nil 的测试（或最小可测的状态机测试），避免状态条与清理逻辑裸奔。
### P1-3 发布构建的 build 号可能被 `build-ipa.sh` 默认值覆盖为 1（已关闭：脚本默认已改 2，最终产物 build=2）
- 复核状态：已关闭。`build-ipa.sh:73` 现为 `${POKIMUSE_BUILD_NUMBER:-2}`；最终构建显式 `POKIMUSE_BUILD_NUMBER=2`，`dist/BUILD-INFO-0.2.1-alpha.json` `build=2`、`size_bytes=81482312`、sha 与 IPA 一致，lead 的 `verify-ipa.sh` 输出 `IPA_VERIFY_OK` 且 `CFBundleVersion=2`。以下为首轮发现时的风险记录（脚本与产物均已修复）。
- 首轮位置：`tools/pokimuse-build/build-ipa.sh:73`（`CURRENT_PROJECT_VERSION="${POKIMUSE_BUILD_NUMBER:-1}"`）、`native/ios-app/project-base.yml:25-26`（已改 `0.2.1-alpha` / `2`）、`native/ios-app/VERSION:1`。
- 首轮现象：`project-base.yml` 虽已改为 `CURRENT_PROJECT_VERSION: "2"`，但 `run_xcodebuild` 仍以命令参数强制传入 `CURRENT_PROJECT_VERSION="${POKIMUSE_BUILD_NUMBER:-1}"`，xcodebuild 命令行设置优先于工程设置。若最终重建未显式设置 `POKIMUSE_BUILD_NUMBER=2`，IPA 内 `Info.plist CFBundleVersion` 与 `BUILD-INFO.json build` 仍为 `1`。
- 影响：本轮计划发布 0.2.1-alpha build 2；若实际资产为 build 1，已装 build 2 的设备比较同版本 build 时得到 `.installedNewer`，且发布清单与计划不一致，后续 build 2 修复难以通过同版本构建号正确下发。
- 修复建议：最终构建显式执行 `POKIMUSE_BUILD_NUMBER=2 bash tools/pokimuse-build/build-ipa.sh`；并长期改为脚本只在 `POKIMUSE_BUILD_NUMBER` 非空时覆盖（缺省沿用 project-base 的 2）或直接从 project-base/VERSION 派生。验收时同时记录 Info.plist `CFBundleShortVersionString=0.2.1-alpha`、`CFBundleVersion=2` 与 `BUILD-INFO.json` 的 `version=0.2.1-alpha`、`build=2`。

## 5. P2（中/低优先级与质量项）

1. **状态条活动态吞掉 Alpine/workspace 信息**：`native/ios-app/Poki/Modes/MuseSandboxStatusBar.swift:21-43,68-80`。有 `activityTitle` 时 `status` 只返回“正在执行：〈tool_title〉”，标题仅“Muse Sandbox · iSH Linux”，不再显示 `Alpine Linux ready · /var/poki/workspace`；G1 要求状态条体现 iSH Alpine、`/var/poki/workspace`、当前活动与终端入口，活动期间 `Alpine` 和 workspace 文案消失。另 26 行 `LinuxRootfsManager.shared.isInstalled` 非可观察源，仅在其它聊天状态触发重绘时才更新。建议标题保留 `/var/poki/workspace` 或在活动行下保留静态副标题；把 readiness 提为可观察/定时刷新状态。
2. **`museToolTitle` 跨任务清除竞态（已修，仍缺单测）**：`ChatModel.swift:343,1707-1708,1920-1930` 已用 `museToolTitleToken: UUID?` 绑定清理：新调用写新 token，旧调用的 `defer` 只在 token 仍等于自身时清空，`stop()` 同时清空标题与 token。静态核对该竞态修复成立；仍缺覆盖该行为的 XCTest。
3. **`tool_title` 执行侧未强制校验**：`native/ios-app/Poki/Modes/MuseSandboxTools.swift:29-34,39-85`（schema required/string）与 `ChatModel.swift:1918-1919` / `MuseSandboxTools.swift:98-111`（仅读取，缺失/空串回退 `call.name`）。不强制 required 是合理的健壮性选择（避免模型漏字段直接让沙箱操作失败，兼容旧测试调用），但应在测试中明确覆盖“缺失/空串/非字符串回退为工具名 / 5-10 词描述不被截断进 schema”的预期；另可对展示的 `museToolTitle` 做换行折叠与长度上限（模型生成内容，虽只作文本渲染，仍避免超长/多行无障碍噪声）。
4. **BUILD-INFO 缓存不随同 tag 重新发布刷新**：`native/ios-app/Poki/Updates/PokimuseUpdatesModel.swift:137-141,151-159`（`buildInfos[release.id]` 永久命中，`release.id = source://tag`）。若同一 tag 下资产从 build 1 重传为 build 2，已拉取过旧缓存的会话在后续手动“检查更新”时仍复用 build 1，无法发现同一 Release 的构建号更新（当前 0.2.1-alpha 首次发布 build 2 不受影响，但“缓存”需求存在缺口）。建议显式手动刷新时对最新 release 强制重取（如 `refresh(forceBuildInfo: true)` 或按 asset URL/ETag 缓存），并新增“同 tag 重新发布后第二次刷新能更新 build”的测试。
5. **检查中短暂显示“已是最新版本”与页脚“正在检查更新…”矛盾**：`PokimuseUpdatesModel.swift:122-141` 在 `await loadBuildInfo` 期间 `isLoading` 仍为 true；`PokimuseUpdatesView.swift:44-50,124-138` 对同版本 latest 因 `buildInfos` 尚未写入得到 `relation == .upToDate`，行上显示绿色勾与“已是最新版本”，页脚同时显示“正在检查更新…”。建议 `relation(for:)` 在 `isLoading && buildInfoAsset != nil && buildInfos[release.id] == nil` 时不要判 `upToDate`（显示 pending/unknown 或暂缓更新状态行），并加模型/视图测试。
6. **User-Agent 固定版本字符串（已修）**：`PokimuseUpdateService.swift:135` 与 `PokimuseUpdateDownloader.swift:454,487` 均已改为 `PokiMuse-Updates/0.2.1-alpha (iOS)`；`487` 行缩进已在最终提交对齐。三处仍为硬编码版本，下次发版易漂移，建议由 `Bundle.main` 版本生成或集中为一个常量。
7. **XcodeGen 默认版本号（已修）**：`native/ios-app/project-base.yml:25-26` 已同步为 `MARKETING_VERSION: "0.2.1-alpha"`、`CURRENT_PROJECT_VERSION: "2"`，`build-ipa.sh:73` 默认值同步为 `${POKIMUSE_BUILD_NUMBER:-2}`；xcodegen 与最终构建证据见 7.3。
8. **归档命名规则边界**：`tools/pokimuse-build/build-ipa.sh:135-139` 仅在 `VERSION` 以 `-${CHANNEL}` 结尾时去重；若以后出现 `0.2.1-alpha.1` 或 `CHANNEL=beta` 而 VERSION 带 `-alpha`，仍会产生 `...-alpha.1-alpha.ipa` 之类重复后缀。当前 `0.2.1-alpha` + `alpha` 输出 `PokiMuse-0.2.1-alpha.ipa` 正确（`bash -n` 通过）。建议用更明确的后缀规则或显式允许的完整命名。
9. **模式按钮宽度变化与布局阈值硬编码缺少验证**：`native/ios-app/Poki/Modes/ModeQuickSwitch.swift:52-72` 移除旧 `32pt` 固定宽度后按钮固有宽度显著增大（图标+短标题+箭头+左右 7pt padding，约 66-70pt）；`native/ios-app/Poki/Chat/ComposerLayout.swift:43` 将阈值从 140 改为魔法数 100，且无布局/快照测试。按 375pt 屏粗算正常字号下 `inlineWidth` 仅约 107pt，距阈值 7pt，本地化文案/字体/安全区变化就可能触发整行展开导致输入区跳动；320pt 或大字号下会恒定展开。建议提取最小输入宽度常量并由 `ModeQuickSwitch` 实测宽度驱动，补 ComposerLayout 在不同宽度/Dynamic Type 下的单元/快照测试，并在 Simulator 走查中文/英文/繁体与 `xxxLarge` 字号。
10. **模式选择无障碍与选中态缺少 UI 测试**：`native/ios-app/Poki/Modes/ModeQuickSwitch.swift:24-37,74-78`。菜单项在 `Menu` 内使用 `.accessibilityValue`/`.accessibilityAddTraits(.isSelected)`，但 SwiftUI 菜单项常由 UIKit 渲染，`isSelected` trait 与 value 是否被 UI 测试暴露未验证；根按钮是“打开菜单”的控件却永久带 `.isSelected`，语义可再斟酌。可见文本已带“（当前）”短后缀，基本可读。建议在 Simulator 用 `XCTest`/Accessibility Inspector 核对 label/value/selected，确认 `composer.mode.<raw>` 在菜单展开后可命中，并截取三模式切换前后与浅/深色截图。
11. **新增状态条/标题缺少运行期验证**：`MuseSandboxStatusBar.swift:49-113`、`ChatView.swift:228-230` 未在 Simulator/真机验证模式门控隐藏、活动标题更新、终端按钮弹出 `MuseModeView`、与输入区/键盘/滚动底部的布局和安全区；`LinuxRootfsManager.shared.isInstalled` 文案只静态可见。建议在 IPHONE 真机或 Simulator 打开 Muse 模式，执行一次 `shell_execute` 并在执行中截图验证状态条与 tool_title，以及切换模式后立即消失。
12. **更新页新增中文字符串仍为硬编码**：`native/ios-app/Poki/Updates/PokimuseUpdatesView.swift:69-140` 全部 `Text(verbatim:)` 中文。该文件存量即中文硬编码，本轮未引入新语言，但与 `AGENTS.md` “Keep localization in sync”及 Localizable.xcstrings/三语约定存在存量债务，后续本地化时需迁移；若本轮要求本地化同步，应把新增“检查更新/正在检查…/正在读取 BUILD-INFO.json…”等加入 String Catalog。
13. **BUILD-INFO 等待采用 50ms 轮询而非共享任务**：`PokimuseUpdatesModel.swift:153-158`（等待循环）与 `202-206`（download 里重复等待循环）。@MainActor 下不会死锁（URLSession 超时 20s 且 defer 会移除 loading），但多个调用者（refresh、卡片 `.task`、download）会重复唤醒主线程轮询；极端情况下 fetch 不守时会让等待者长时间待机。建议改为 `[String: Task<PokimuseBuildInfo?, Never>]` 去重或用一个 continuation 表；同时 `download` 的旧轮询可删除。
14. **更新验证脚本与发布资产（已补齐证据，保留脚本限制）**：`verify-updates-live.swift` / `verify-updates-model-live.swift` 由 lead 在最终源码 WSL 编译运行并输出 `UPDATE_LIVE_OK` / `MODEL_UPDATE_OK`（见 7.3）；GitHub/Gitee Release 均已发布且由本审计独立查到。脚本默认参数为 `0.2.0 (1)`、期望 `updateAvailable`，后续复用时需按实际安装版本传环境变量；不应把其作为真机 App 内下载/安装的替代证据。
15. **自动化测试缺口（最终仍存在）**：最终提交补齐了 `QuickRequestChatFallbackTests.swift`，但未运行 `PokiTests`（无 Simulator/真机）；`museToolTitle` 的 token 清理仍无单元测试；状态条、模式选择无障碍、ComposerLayout 窄屏/大字号、更新页加载中状态也无动态验证。按 `AGENTS.md` 的回归测试与截图约定，这些属于已声明未闭合的验证项，不改变本轮 P0/P1=0 的结论。
16. **最终文件边界**：`QuickRequestChatFallbackTests.swift`、`verify-updates-live.swift`、`verify-updates-model-live.swift` 已随 `73ddd09` 提交，未纳入 App target（测试/本地验证脚本）；`PokimuseUpdateDownloader.swift` 与 `project-base.yml` 属 P2 修复范围；`73ddd09` 含 27 个文件（含 dist IPA/BUILD-INFO 与文档），未发现越界模块、密钥或本地私密路径。最终 `git diff --check clean`（lead 报告）。

## 6. 各目标静态核验

### G1 Muse 沙箱对齐 nanoMuse（静态通过，存在 P2 项）
- `tool_title`：`MuseSandboxTools.swift:29-34` 生成 `type: string`、`description` 含 5-10 word 与“shown to the user”说明；四个工具 schema required 均含 `tool_title`（`:51,63,74,85`）；instructions 在 `:21` 强制要求每次调用带 `tool_title` 并按用户语言描述；`MuseSandboxToolsTests.swift:47-73` 已更新 schema/instructions 断言。
- 状态条：`MuseSandboxStatusBar.swift:7-113` 已实现，`body` 由 `modes.active == .muse` 门控；展示标题、Alpine readiness/workspace、活动 `activityTitle`（运行中带 ProgressView）与可选终端按钮；`ChatView.swift:228-230` 已插入聊天底栏输入区上方并保持 18pt 横向边距/720 最大宽度。
- 活动标题：`ChatModel.swift:342-343` 定义 `private(set) var museToolTitle`；`performCall` 在 `MuseSandboxTools.handles` 且 `museActive` 通过后按 `args["tool_title"]` 设置（空则回退 `call.name`），`defer` 清除；`stop()` 在 `:1706` 清理；`ChatModel` 为 `@MainActor @Observable`，ChatView 通过 `chat.museToolTitle` 读取可触发刷新。
- 门控/共享工作区：`modelLoop`（`:1389-1417`）按 `museActive` 重建 loop 并声明 specs；`performCall:1914-1923` 先 `handles` 再 `museActive` 守卫，非 Muse 返回错误不执行；工具与终端统一 `MuseSandboxTools.workspaceSession`（`workspaceSession = "muse-mode"`）。
- 遗留：P2-1（活动态吞掉 Alpine/workspace 文案、isInstalled 非可观察）、P2-3（tool_title 校验策略/展示长度）；P2-2 标题清理竞态已用 UUID token 修复（缺单测）。

### G2 更新链路（通过：代码静态审计 + 最终构建/发布/live 证据；保留 P2 项）
- 版本比较：`PokimuseRelease.swift:404-431` 对 `0.2.0` vs `0.2.1-alpha` 走 semver 数值比较，`0.2.1-alpha` 高于 `0.2.0` → `.updateAvailable`；同版本 `0.2.1-alpha` 下 build 1 vs release build 2 → `.updateAvailable`；`0.2.1` stable 高于 `0.2.1-alpha` → `.installedNewer`。新测试 `PokimuseUpdatesTests.swift:697-706` 覆盖这些边界。
- 自动加载 BUILD-INFO：`PokimuseUpdatesModel.swift:137-141` 在 `refresh()` 成功后对 `releases.first` 且存在 `buildInfoAsset` 的 release 调用 `loadBuildInfo`；`:151-178` 新增 `buildInfoFetcher` 注入、并发等待与错误/成功写回；`:77-88` `relation(for:)` 使用 `buildInfos[release.id]?.build`。`hasUpdate` 对目标 `0.2.0(1) → 0.2.1-alpha build 2` 为 true。
- 视图：`PokimuseUpdatesView.swift:38-104` 在当前 section 顶部增加“检查更新”按钮（`updates.check`，loading 时显示 ProgressView+“正在检查…”并 disabled，完成后恢复）；`:46-50,106-142` 显示“最新版本 0.2.1-alpha（构建 2）”、状态行 symbol/summary、upToDate 绿色 done accessory、页脚状态解释与错误提示；`:63-66` “检查时间”移到有/无 Release 都展示。
- 测试可编译性：`PokimuseUpdatesTests.swift:651-788` 新增离线 StubFetcher 测试覆盖同版本 build 提升、新版本 build 比较、BUILD-INFO 失败不阻断版本比较、无 Release 状态；`makeUpdatesModel` 通过 `buildInfoFetcher` 注入，不触发真实网络；`swiftc -parse` 通过（注意不等于类型检查/运行通过）。
- 最终 live 证据：`verify-updates-model-live` 输出 `SOURCE=gitee HAS_LOADED=true LATEST=v0.2.1-alpha BUILD_INFOS=[0.2.1-alpha build 2] ERRORS=0 RELATION=updateAvailable HAS_UPDATE=true LOAD_ERROR=nil`，安装后 `0.2.1-alpha(2)` 为 `upToDate`；详见 7.3。
- 遗留 P2：P2-4（同 tag 缓存不刷新）、P2-5（检查中瞬态误显已是最新）、P2-6（UA 仍硬编码版本字符串，已统一 0.2.1-alpha）、P2-8（归档命名边界）、P2-13（BUILD-INFO 轮询等待）；P2-7 已修，P2-14 证据已补。

### G3 QuickRequest 启动确认与自动回退模型（通过：P1-1/P1-2 关闭；保留测试未执行限制）
- `ToolResult.observedBundleID`（`Computer.swift:36-41`）经 `ToolAnswer`（`Core.swift:817-837`）与 `callTool` 映射（`Core.swift:849-856`）完整透传；`Computer.readAndReply:883`、verifyLaunchOnly 成功/失败路径 `2354/2377`、stream 路径 `2415` 均已填充。`PokiCore.ToolAnswer` 新增参数带默认 nil，旧调用源码兼容。
- `QuickRequest.verified`（`QuickRequest.swift:28-32`）保留 `isError/waitingForOwner/automationAuthorizationDeclined/manualUnlockRequired` 拒绝，最终条件为 `readApp == bundle || (readApp == nil && observedBundleID == bundle)`；`Computer.swift:883` 的 `observedBundleID` 已改为本次 `reading.foreground?.bundleID`，launch 错误路径为 nil（`:2321`）。首轮 P1-1 证据新鲜度风险已消除。
- `ChatModel.share prepareSend:869-871` quickRequest 仍受 `SpeedOptions.instant`、`kind == .poki`、首轮、非 Split View、无附件/continuation/countedScroll 等条件限制；`executePreparedSendInAutomationScope:1024-1059`：`.version` 仍本地回复；`.open` 调用 `openApp`，成功时 `quickSucceeded=true` 且仅记录一次 `Done.`；`.failed` 时写 `AppLog` 并检查 `runToken == token, !stopAsked, !Task.isCancelled` 后 `await runModel(...)`，不再直接返回旧验证失败文案；`.authorizationDeclined/.manualUnlockRequired/.stopped` 不进入成功回复。`quickHandled` 分支只在成功时 `recordLocalReply`+`add(.poki(reply))`，未发现双回复路径；`runModel` 的 onText 回调负责模型流式文本（`:1119-1127`）。
- `QuickRequestTests.swift:19-33` 旧断言（readApp 匹配/为空/springboard/失败标志）仍成立；`QuickRequestFallbackTests.swift:29-79` 覆盖 observedBundleID 接受/拒绝（含冲突组合）、失败标志、默认 nil、match；新增 `QuickRequestChatFallbackTests.swift:71-110` 覆盖失败自动回退与成功单次本地回复。**限制：未运行 `PokiTests`，仅静态核对。**
- `QuickFixes`/`AuxiliaryDecider`/`ChatOnlyDecider`：三者本轮未改动；核对现状——`QuickFixes.makeDecider/combined` 在 primary 不可构建时回退 chat（ChatOnlyDecider），primary+chat 一律包装 AuxiliaryDecider；AuxiliaryDecider 仅在 primary 失败/未运行/弱答案时询问 chat，主模型成功则直接返回，不改变用户所选决策模型；日志只含模型名和问题数量，不写 state/prompt/key。该提示文案实际来自 `ChatModel.openApp` 的 `QuickRequest.verified` 失败路径（本地化 key `I couldn’t verify that screen. Try again to use the model.` → `我无法确认是否已打开目标页面。重试时会使用模型。`），并非 decider 产生；decider 现状没有会导致该提示反复的已知缺陷，本轮修复点位于 quick-open 确认与 ChatModel 回退（P1-1/P1-2）。

### G4 模式选择按钮选中态（静态通过，P2 布局/UI 测试缺口）
- `ModeQuickSwitch.swift:14-20` 新增 `shortTitle`（Poki/Muse/Auto↔自动/自動，使用 `ModeCopy` 三语）；`:52-72` 标签由纯图标改为“图标+短标题+下箭头”，蓝色胶囊背景+描边，`fixedSize(horizontal:true)` 防截断，`contentTransition(.symbolEffect(.replace))`+`.animation(.snappy, value: modes.preference)` 提供切换反馈；`modes.select(mode)` 同步更新 `preference/active` 并持久化（`ModeController.swift:143-161`），视图立即响应。
- 菜单：`:24-38` 每项计算 `isCurrent = modes.preference == mode`，当前项文本追加 `（当前）/(Current)/(目前)`、图标换成 `checkmark.circle.fill`，并设置 `accessibilityValue` 与 `.isSelected`；根标签 `:74-78` 提供“模式”label、当前模式+“（当前）”value、提示与 `isSelected`、identifier `composer.mode`。
- `ChatView.swift:1752-1757` 移除了给 `ModeQuickSwitch` 的固定 `32x44` frame，改由控件固有宽度参与 `ComposerLayout` 的 `trailing` 测量（`ComposerLayout.swift:40-49`）；`inlineWidth` 会变小，阈值调到 100 逻辑自洽但接近边界，详见 P2-9。`ChatView.swift:1757` 仍限制 `.dynamicTypeSize(...xxxLarge)`；未发现明显编译问题（`swiftc -parse` 通过），实际布局与无障碍需 Simulator 验证（P2-10）。

## 7. 已验证项、安全/边界与限制

### 7.1 本次审计实际验证
- `git status --short` / `git diff` 全量核对并核对最终提交 `73ddd09`（27 文件）：17 个源码/配置改动 + 2 个新视图/测试文件 + 2 个回归测试 + 2 个 verify 脚本 + 文档/dist；未发现越界模块改动、`.env`/密钥/令牌/个人绝对路径进入 diff。新增测试 URL 仅公开 Gitee/GitHub 占位地址。
- `native/ios-app/project-base.yml:38,174` 以目录方式收集 `Poki` 与 `PokiTests`，新文件 `MuseSandboxStatusBar.swift`、`QuickRequestFallbackTests.swift`、`QuickRequestChatFallbackTests.swift` 会自动进入 XcodeGen 目标，无需额外 project 配置改动。
- 独立静态解析：WSL 中 `swiftc -parse` 对 15 个改动/新增 Swift 文件返回 `rc=0`（仅语法解析，不做类型检查/链接/运行）。
- 脚本语法：WSL 中 `bash -n tools/pokimuse-build/build-ipa.sh` 返回 0；按当前 `VERSION=0.2.1-alpha`、`CHANNEL=alpha` 逻辑推导归档名为 `PokiMuse-0.2.1-alpha.ipa`。
- 逻辑推演：`0.2.0(1)` 对 `0.2.1-alpha (build 2)` → `updateAvailable`；`0.2.1-alpha (1)` 对 `0.2.1-alpha (2)` → `updateAvailable`；`0.2.1-alpha (2)` 对同版本 build 2 → `upToDate`；`0.2.1` stable 对 `0.2.1-alpha` → `installedNewer`。
- 复核轮：`Computer.swift`、`ChatModel.swift`、`QuickRequest.swift`、`PokimuseUpdateDownloader.swift`、`QuickRequestFallbackTests.swift`、`QuickRequestChatFallbackTests.swift` `swiftc -parse` 退出码 0；`QuickRequestChatFallbackTests` 依赖的 `FakeCompletions`/`FakeAutomation`/`SessionScreenTransport`/`FakeLauncher`/`FakePairing`/`AppLog`/`SessionStore` 成员均为 internal 且签名匹配；`SessionScreenTransport` 的 `/source` 虽固定 XML 名为 Settings，但 `Runner.tree`（`Screen.swift:659-680`）的前台 bundle 来自 `/wda/activeAppInfo`，故成功用例 `activeApp=calculator` 会得到 `com.apple.calculator`，失败用例默认 Settings 会得到 `com.apple.Preferences` 而触发回退。

### 7.2 未验证项与限制
- 未启动 iOS Simulator/真机，未运行 `PokiTests`；SwiftUI 实际布局、状态条/键盘/滚动底栏、模式按钮在中文/英文/繁体及不同屏宽/字号下的选中样式与无障碍、终端弹出、`LinuxRootfsManager.isInstalled` 的重绘时机均未动态验证。
- 未运行真实的 iSH 沙箱命令，未验证 tool_title 在真机工具调用流中的出现/清除、stop 取消与标题竞态。
- 未验证真实 iSH 下的 QuickRequest 启动确认与自动回退（包括 `do` 返回 picture-only/树读失败时的 `observedBundleID` 行为），相关结论基于 `Computer`/`Runner`/`ChatModel` 源码静态链路。
- 审计侧独立核实了 GitHub/Gitee Release 元数据（GitHub id 489349224、Gitee id 1481425、tag `v0.2.1-alpha`、资产名称与 IPA 大小）及本地 dist 的 SHA-256/BUILD-INFO；但未亲自重新运行 `xcodebuild`、未从远端下载 IPA 做独立重哈希/解包，也未在 App 内实际点击下载/校验/安装；上述由 lead 的 `verify-ipa.sh` 与 live 脚本输出佐证。
- 未由审计复跑 `xcodebuild`/`verify-ipa.sh`/`PokiTests`/live 脚本；本报告将 lead 提供的输出原样记录于 7.3，并标注审计侧独立核对的范围。

### 7.3 lead 提供的最终验证证据与审计侧独立核对

#### 7.3.1 lead 提供的最终证据（未由审计复跑，原样记录）
- 构建：最终命令显式 `POKIMUSE_VERSION=0.2.1-alpha POKIMUSE_CHANNEL=alpha POKIMUSE_BUILD_NUMBER=2`；`build-ipa.sh` 默认 `${POKIMUSE_BUILD_NUMBER:-2}`，`project-base.yml` 同步 `0.2.1-alpha`/`2` 且 xcodegen 通过。`xcodebuild`：日志 921 行、`BUILD SUCCEEDED=1`、`LM_SKIP_METADATA_EXTRACTION=0`、`grep error:` 0；App Intents 12 actions / 2 shortcuts、Widget 9 actions。
- IPA：`dist/PokiMuse-0.2.1-alpha.ipa`，81,482,312 B，SHA-256 `4a3836756585019b1e87437ac57027f8f5b89ada383573afbad3b6560f62d94c`；`verify-ipa.sh` 输出 `IPA_VERIFY_OK`，`CFBundleIdentifier=io.github.stitchcc626.pokimuse`、`CFBundleShortVersionString=0.2.1-alpha`、`CFBundleVersion=2`、arm64、signature=none。`dist/BUILD-INFO-0.2.1-alpha.json`：build=2、size=81482312、sha256 同上。
- Release：GitHub release id `489349224`，tag `v0.2.1-alpha`，prerelease=true，assets `BUILD-INFO.json` 528 B + `PokiMuse-0.2.1-alpha.ipa` 81,482,312 B；Gitee release id `1481425`，tag `v0.2.1-alpha`，prerelease=true，同名资产；两端 IPA HEAD 200。
- Live（最终源码 WSL 编译，Gitee 主源）：`verify-updates-live`：`SOURCE=gitee COUNT=1 LATEST_TAG=v0.2.1-alpha VERSION=0.2.1-alpha PRERELEASE=true IPA_URL_ALLOWED=true BUILD_INFO version=0.2.1-alpha BUILD=2 SIZE=81482312 SHA256=4a383675…62d94c；INSTALLED=0.2.0(1) RELATION=updateAvailable SUMMARY=发现新版本 HAS_UPDATE=true；AFTER_INSTALL=0.2.1-alpha(2) RELATION=upToDate SUMMARY=已是最新版本；UPDATE_LIVE_OK`。
- Live model：`SOURCE=gitee HAS_LOADED=true LOADING=false LATEST=v0.2.1-alpha BUILD_INFOS=[0.2.1-alpha build 2] ERRORS=0 RELATION=updateAvailable HAS_UPDATE=true LOAD_ERROR=nil LAST_CHECKED=2026-12-19T18:47:03Z MODEL_UPDATE_OK`；`INSTALLED=0.2.1-alpha BUILD=2 → RELATION=upToDate HAS_UPDATE=false MODEL_STATE_OK`。
- 代码/测试：`swiftc -parse` 改动/新增 19 个 Swift 文件 exit 0；l10n 3487 keys / 0 gap / 0 unresolved；`git diff --check clean`；**未运行 `PokiTests`（无 Simulator/真机），回归测试只经静态核对**。
- 提交：`73ddd091042642a5c8f53015785d86151ee35ece`；GitHub/Gitee `pokimuse` 分支与 `refs/tags/v0.2.1-alpha` 均为 `73ddd09`；该提交 dist 与 Release 资产一致。

#### 7.3.2 审计侧独立核对（本次实际执行）
- `git log -1 --oneline` = `73ddd09 fix(pokimuse): ship 0.2.1-alpha with Muse status, update delivery, and quick-open fallback`；`git show --stat 73ddd09` 列出 27 个文件，包含两处回归测试、两个 verify 脚本、`dist/PokiMuse-0.2.1-alpha.ipa` 与 `dist/BUILD-INFO-0.2.1-alpha.json`。
- 本机 PowerShell `Get-Item`/`Get-FileHash`：`dist/PokiMuse-0.2.1-alpha.ipa` 长度 81,482,312 B，SHA-256 `4a3836756585019b1e87437ac57027f8f5b89ada383573afbad3b6560f62d94c`；`dist/BUILD-INFO-0.2.1-alpha.json` 528 B，`version=0.2.1-alpha`、`build=2`、`size_bytes=81482312`、`sha256` 与 IPA 一致、`bundle_id=io.github.stitchcc626.pokimuse`、`arch=arm64`、`signed=false`、`ipa=PokiMuse-0.2.1-alpha.ipa`。
- `build-ipa.sh:73` 实际为 `CURRENT_PROJECT_VERSION="${POKIMUSE_BUILD_NUMBER:-2}"`；`project-base.yml:25-26` 为 `MARKETING_VERSION: "0.2.1-alpha"` / `CURRENT_PROJECT_VERSION: "2"`；下载器 454/487 两处 UA 均已为 `PokiMuse-Updates/0.2.1-alpha (iOS)` 且缩进对齐；工作区仅余文档改动（`docs/merge/IMPLEMENTATION-0.2.1-alpha.md`、`docs/releases/0.2.1-alpha.md` 及本报告）。
- 独立调用 GitHub API：`id=489349224 tag=v0.2.1-alpha prerelease=True assets=BUILD-INFO.json:528,PokiMuse-0.2.1-alpha.ipa:81482312`；Gitee API：`id=1481425 tag=v0.2.1-alpha prerelease=True assets=PokiMuse-0.2.1-alpha.ipa,BUILD-INFO.json,...`（Gitee 列表未返回大小字段，但名称/id/tag 与 lead 证据一致）。
- 复核轮对关键文件 `swiftc -parse` 退出码 0（见 7.1）。

#### 7.3.3 仍未闭合的运行时证据
- **无 Simulator/真机执行 `PokiTests`**：`QuickRequestChatFallbackTests`、`QuickRequestFallbackTests`、`MuseSandboxToolsTests`、`PokimuseUpdatesTests` 的通过与否未由测试运行器验证；lead 与本审计均只做了 `swiftc -parse` 和静态核对。
- **无 UI/真机走查**：Muse 状态条实际显示/布局/终端弹出、`museToolTitle` 活动标题与 stop 竞态、模式选择按钮短标题与无障碍选中态、窄屏/动态字体、更新页按钮与“已是最新/发现新版本”状态、App 内实际下载校验安装均未动态验证。
- **无真实 iSH 沙箱执行**与 App 内直接连接 Release 下载流程验证。

### 7.4 交付前检查清单
1. ~~修复 P1-1~~（已关闭，静态）；~~修复 P1-2~~（已关闭，静态；**未运行 XCTest**）。
2. ~~关闭 P1-3~~（已关闭：脚本默认 2、最终构建显式 `POKIMUSE_BUILD_NUMBER=2`、Info.plist `CFBundleVersion=2`、BUILD-INFO `build=2`，本地与远端证据一致）。
3. ~~修复 P2-6/7 的 UA/版本号、对齐下载器 487 行缩进~~（已完成）；BUILD-INFO 同 tag 缓存、检查中瞬态状态仍为 P2，`museToolTitle` token 测试仍缺。
4. ~~IPA 校验、Gitee/GitHub Release（含 `PokiMuse-0.2.1-alpha.ipa`、`BUILD-INFO.json` build 2）发布与两个 live 脚本验证~~（lead 已提供证据；审计侧独立核对 dist 哈希与 Release 元数据）。
5. **仍待环境具备时完成**：在 Simulator/真机跑 `PokiTests`（含新 `QuickRequestChatFallbackTests` 与其余新增测试）、留存 UI 截图与运行结果，并执行真实 iSH/App 内下载走查。

## 8. 变更边界 / 安全 / 质量汇总

- 越界改动：未见；改动文件均对应 G1-G4 或本轮版本号/打包命名（`VERSION`、`build-ipa.sh`），无无关模块触碰。
- 复核轮新增改动：`PokimuseUpdateDownloader.swift`（UA）、`project-base.yml`（版本/构建号）、`QuickRequestChatFallbackTests.swift`（回归测试）及两个 verify 脚本，均与本轮目标相关；未见越界。
- 明文凭据：未见；diff 中无 token/key/密码/私有路径；新增日志仅 `bundle` 标识和固定说明。
- 注入/渲染面：`museToolTitle`、状态条文案均通过 `Text(verbatim:)` 渲染并 `lineLimit(1)`，不参与代码/命令拼接；`tool_title` 仅展示，建议做长度/换行规整（P2-3）。
- 测试缺失：自动回退已有 `QuickRequestChatFallbackTests`（静态核对）但 `PokiTests` **未实际执行**；`museToolTitle` token 清理、P2-10/11 UI/状态条、P2-4 缓存场景无自动化覆盖。
- 局部硬编码/本地化：UA 三处尚为固定版本字符串（已统一 0.2.1-alpha，P2-6）；P2-12（UpdatesView 中文硬编码）仍在。
- 与既有约定冲突：P1-2 的回归测试已补（静态核对，未执行）；`AGENTS.md` 的“UI 改动附前后截图/测试结果”仍需在有 Simulator/真机时补齐；其余代码风格/注释语言（新增文件英文注释、测试英文命名）与仓库一致。
