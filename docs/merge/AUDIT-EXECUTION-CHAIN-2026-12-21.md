# Muse 执行链路迁移审计报告（0.3.5-alpha build 11）

- 日期：2026-12-21
- 工作区：`D:\workspaces\deepseekworkspace\pokimuse`（分支 `pokimuse`）
- 基线：`HEAD 5bf2af1`（未提交工作树）
- 审计角色：独立审计智能体（项目维度 + 代码维度），只读审计
- 审计范围：`git diff HEAD` 涉及的 9 个修改文件 + 2 个新增文件；`git diff --check HEAD` 通过

## 1. 结论摘要

**结论：有条件通过（建议先关闭 1 个 P1，再放行构建/合入）。**

- P0：**0** 个。未发现崩溃、数据损坏或既有测试 API 语义被破坏的问题。
- P1：**1** 个。`tools/pokimuse-build/build-ipa.sh:85` 的默认构建号仍为 10，未随 0.3.5-alpha build 11 同步；按默认方式调用构建脚本会产出 `CFBundleVersion=10` 的 IPA，与 `VERSION`/`project-base.yml` 的 build 11 不一致。
- P2：**7** 个。集中在 `ChatModel.activeMuseTurnToken` 清理缺少 token 比对（C1 健壮性）、失败轮次无 `.poki` 气泡导致链路不可见、内存 timeline/清理终端的边界、折叠态对勾可见性、Auto 模式行为扩展、可访问性标识重复与历史死代码。
- 核心功能设计成立：token 归属在现有时序下可靠；输入框上方状态条已彻底移除；链路按 turnToken 绑定并只挂在每轮最后一条 `.poki` 气泡下；默认折叠、展开记忆、运行高亮、展开后完成对勾/失败叉、终端入口与本地化均已落实；新增单测断言与 API 一致。
- 主要验证缺口：本机为 Windows 环境，未执行 `PokiTests`/XCTest、未做 Swift 编译与 xcodegen 校验、未做 Simulator/真机 UI 与截图验证。

## 2. 问题清单（P0 / P1 / P2）

### P0（0 个）

无。

### P1（1 个）

#### P1-1 构建脚本默认构建号仍为 10，与 build 11 不一致
- 位置：`tools/pokimuse-build/build-ipa.sh:85`
- 证据：
  - 命令行为 `CURRENT_PROJECT_VERSION="${POKIMUSE_BUILD_NUMBER:-10}"`，xcodebuild 命令行参数优先级高于工程设置；
  - 版本文件已升级：`native/ios-app/VERSION:1` = `0.3.5-alpha`；`native/ios-app/project-base.yml:25-26` = `"0.3.5-alpha"` / `"11"`；
  - 三处更新 User-Agent 均已是 `PokiMuse-Updates/0.3.5-alpha (iOS)`：`Poki/Updates/PokimuseUpdateService.swift:135`、`Poki/Updates/PokimuseUpdateDownloader.swift:454,487`。
- 影响：若最终构建未显式传 `POKIMUSE_BUILD_NUMBER=11`，IPA 内 `CFBundleVersion` 与 `BUILD-INFO` 会记为 10，而工程/UA/发布说明为 build 11，更新比较与版本记录可能错位。审计期间工作树新增 `dist/BUILD-INFO-0.3.5-alpha.json` 显示 `version=0.3.5-alpha`、`build=11`（说明本次实际构建显式传了环境变量，产物本身正确）；脚本默认值仍未同步，默认调用仍有回归风险。仓库历史审计（0.2.1 的 P1-3、0.3.0/0.3.1 一致性检查）均要求脚本默认值与 build 号同步。
- 建议：改为 `${POKIMUSE_BUILD_NUMBER:-11}`，或不再在无环境变量时硬编码旧值（缺省沿用 `project-base.yml`），并在构建命令显式传 `POKIMUSE_BUILD_NUMBER=11`、构建后校验 Info.plist/BUILD-INFO。

### P2（7 个）

#### P2-1 `activeMuseTurnToken` 的清理未做 token 比对，C1 仅靠任务串联间接保证
- 位置：`Poki/Chat/ChatModel.swift:879`（prepareSend 置 nil）、`:1637`（began 置 nil）、`:1065-1072`（defer 无条件 `endTurn(activeMuseTurnToken)` 后置 nil）、`:1277-1278` / `:1087-1088`（写入）。对照 `Poki/Modes/MuseSandboxRuntime.swift:268-271` 的 `endTurn(token:)` 已做 `currentTurnToken == token` 防护。
- 分析：未发现当前可稳定复现的错清路径——`send` 有 `!running` 前置（`:795`），且新任务先 `await previous?.value`（`:850-856`），`stop()`/`newConversation()`/`applyRestoredSession()` 都未清空 `task`；因此旧轮 defer 会在新 executePreparedSend 之前跑完。stop 后立即发送时，`prepareSend` 先清 nil，旧轮 Stopped/Stopping 气泡已在 `stop()` 同步打上旧 token（`:1932-1936`，`:1947` 只改 kind 保留 token）。
- 风险：`activeMuseTurnToken` 是单槽属性，defer 无 token 比对。若将来任何路径允许两轮重叠（或新轮先于旧 defer 启动），旧轮 defer 会把新轮的 `activeMuseTurnToken` 清 nil，导致新轮最终 `.poki` 气泡无 token、链不显示，并使 `endTurn(新 token)` 被跳过。与 C1『旧任务返回不得清新闻任务状态』的契约不完全对称。
- 建议：轮次开始时把本轮 token 存为局部 `roundTurn`，defer 中使用 `if activeMuseTurnToken == roundTurn { activeMuseTurnToken = nil }; endTurn(token: roundTurn)`。

#### P2-2 失败轮次若没有任何 `.poki` 文本，整条执行链路不会显示；内存保存失败提示会抢占锚点
- 位置：`ChatModel.swift:1849-1851`（`.failed` 只 `add(.note(.problem(words)))`）；direct 引擎失败 `:1996-2000`（无 messageScroll 时只加 `.note(.problem)`）；`Poki/Modes/MuseSandboxExecutionChain.swift:289-296` 仅收集 `.poki` 条目，`:292` `guard case .poki`；`Poki/Chat/ChatView.swift:1063` 仅在 `.poki` 行渲染链。
- 影响：模型在首轮即报错（或运行若干沙盒步骤后失败且从未输出正文）时，该轮已有 thinking/command 时间线条目，但没有任何 `.poki` 条目携带 token，`lastAssistantEntryIDs` 返回空，链路在聊天流中完全不可见；旧状态条已删除，聊天区不再有兜底展示（终端仍可从模式菜单打开）。另 `saveTaskMemory` 失败时 `:1749` 追加 `.poki(notice)`，会让链从最终回复气泡挪到提示气泡下。
- 建议：锚点规则扩展到失败提示（如允许 `.note(.problem)` 行渲染链），或失败/保存提示作为次级条目时不抢占『最后助手气泡』。

#### P2-3 timeline 仅内存、200 条上限与运行中清空终端的交互边界
- 位置：`MuseSandboxRuntime.swift:143-145`（timeline 仅内存）、`:132` 与 `:352-357`（最多 200 条，从头裁剪）、`:341-347`（`clearTerminal(includingTimeline: true)` 会同时把 `currentTurnToken` 置 nil）。
- 分析：
  - 重启后旧会话条目仍保存 `museTurnToken`，但 timeline 为空，链路不显示——属于本轮任务已说明的可接受限制，仅记录；
  - 若用户在沙盒轮次运行中打开终端并执行『清空且含 timeline』，`currentTurnToken` 被清 nil，本轮后续 tool/thinking 条目将退化为 `currentTurnToken ?? token`（各自独立 token），既不会出现在该消息气泡的链里，也不会有任何气泡锚定它们；200 条裁剪同样会让超长轮次/较早轮次丢链。
- 建议：可接受则记录为已知限制；或在 `clearTerminal` 时保留当前活跃 `currentTurnToken` 不置空，并考虑每轮条目数上限/提示。

#### P2-4 折叠态（默认）看不到『已完成对勾』，只有展开后单步才有
- 位置：`Poki/Modes/MuseSandboxExecutionChainView.swift:262-265`（折叠组头完成态用 `list.bullet.indent`，仅失败用红叉）、`:359-387`（单步运行中 ProgressView、成功 `checkmark.circle.fill`、失败 `xmark.circle.fill`）。
- 影响：G3/A2 的『执行完成的显示对勾』需展开组后才可见；默认折叠状态只显示『深度思考 N · 工具 N』和通用列表图标。运行中步骤在折叠态有绿色 spinner + `· 当前步骤标题`（`:256-280`），高亮满足。
- 建议：若希望不展开也能确认完成，可在组头完成态改用绿色 `checkmark.circle.fill`（与失败/运行区分）。

#### P2-5 Auto 模式下每轮都启动 timeline 轮次，纯手机轮次也可能出现『执行链路』
- 位置：`ChatModel.swift:1273-1278`、`:1083-1088` 由 `isSandboxOnly` 改为 `allowsSandboxTools`；`Poki/Modes/CrossModeAccess.swift:35` `allowsSandboxTools = preference != .poki`（Auto 恒为 true）；`MuseSandboxExecutionChain.swift:292` 只要有 token 的 `.poki` 就作为锚点；`MuseSandboxMessageChainView.swift:20-21` 只要有 timeline 条目就渲染。
- 分析：该改动是为了让 Auto 轮次的 sandbox command 卡带本轮 turnToken（修复旧 `isSandboxOnly` 下 Auto 卡片各自成组/可能继承旧 token 的问题），方向合理；副作用是 Auto 轮次即使用户只做手机自动化、未调用任何 sandbox 工具，只要模型流式输出 thinking，最终回复下方也会出现一个『深度思考 N』链卡片。若模型无 thinking 则不渲染（items 为空）。
- 建议：确认产品上接受；若只想显示沙盒步骤，可在 `MuseSandboxMessageChainView` 层过滤 thinking-only 或仅在存在 `.command` 条目时渲染（但会隐藏纯思考链路）。

#### P2-6 多条消息链的可访问性标识重复
- 位置：`MuseSandboxExecutionChain.swift:72-73`（`messageChainIdentifier="muse.chain.message"`、`terminalIdentifier="muse.chain.terminal"`）；`MuseSandboxMessageChainView.swift:43`；`MuseSandboxExecutionChainView.swift:180`；`MuseSandboxExecutionChain.swift:189-199` 只有 group/item 标识带 UUID。
- 影响：同一会话出现多轮带链消息时，会存在多个 `muse.chain.message` / `muse.chain.terminal` 元素，XCUITest 按标识唯一查询时会歧义（group/item 本身是唯一的）。
- 建议：如需可访问性自动化，把 terminal/message 标识后缀化为 `\(turnToken.uuidString)`，或保留旧常量再追加唯一标识。

#### P2-7 历史状态条代码与 `museToolTitle` 残留（无害死代码）
- 位置：`Poki/Modes/MuseSandboxStatusBar.swift`（全仓已无 App 内引用，仅 `PokiTests/MuseSandboxStatusBarTests.swift` 使用其 Presenter，以及 `Poki/Chat/ChatViewDensity.swift:2` 注释）；`ChatModel.swift:418-419` 定义 `museToolTitle`/`museToolTitleToken`，`:1915-1916` 与 `:2155-2161` 仍读写，但 ChatView 已不消费；`MuseSandboxStatusBar.swift:208-214` 原有按模式显示条的逻辑已成孤立代码。
- 影响：无功能影响；保留只是为了不破坏既有 `MuseSandboxStatusBarTests` 所依赖的 `MuseSandboxStatusPresenter` API。
- 建议：本轮保留可接受；后续如需清理，保留 Presenter（或同步迁移测试）再删视图。

## 3. 需求逐项对照

| 需求 | 判定 | 证据与说明 |
| --- | --- | --- |
| G2 每个沙盒步骤按执行顺序显示在所属助手消息下方 | 通过（失败轮次见 P2-2） | `MuseSandboxMessageChain.items` 过滤 turnToken 保序（`MuseSandboxExecutionChain.swift:282-284`）；`ChatView.swift:1060-1068` 在 `.poki` 行下挂 `MuseSandboxMessageChainView`；`lastAssistantEntryIDs` 每 token 只选最后 `.poki`（`:289-296`）；`MuseSandboxExecutionChainView.swift:146-149` 分组绘制。 |
| G3 运行中步骤高亮、完成显示对勾 | 部分通过（折叠态见 P2-4） | 展开单步：运行中绿色底 `Tint.green.opacity(0.14)` + 绿描边 + ProgressView + 『运行中』徽标（`MuseSandboxExecutionChainView.swift:297-329,359-387,389-422,478-481`）；成功绿色 `checkmark.circle.fill`；失败红色 `xmark.circle.fill`；折叠组头运行 spinner + 当前步骤标题（`:256-280`）。 |
| G4 长列表默认折叠/收起，只留展开入口 | 通过 | 组默认收起（`MuseSandboxExecutionChain.swift:342-348`）；`MuseSandboxMessageChainView` 传 `showsBulkActions: false`、点组头 chevron 展开（`MuseSandboxExecutionChainView.swift:220-230`）；展开记忆按 `sessionID|turnToken` 持久化（`:485-495`、`MuseSandboxExecutionChain.swift:320-355`）；高度上限 150 + 内部滚动（`MuseSandboxMessageChainView.swift:26`、`MuseSandboxExecutionChainView.swift:63-68`）。 |
| G5 输入框上方不再常驻展示条 | 通过 | `ChatView.swift:255-258` 处已删除 `MuseSandboxStatusBar(...)`，Composer 直接位于原先位置；全仓 App 代码无 `MuseSandboxStatusBar(` 其它调用。 |
| C1 按轮/消息归属绑定，旧任务返回不清新闻任务状态 | 基本通过（P2-1 健壮性） | 运行时 `endTurn(token:)` 比对 `currentTurnToken`（`MuseSandboxRuntime.swift:265-271`）；旧 `finishActivity`/`clearActivity` 本身有 token 守卫（`:194-202,228-233`）；ChatModel 属性清理无比对但当前由任务串联保证不重叠。 |
| C2 保留终端查看能力 | 通过 | 链头 `terminalAction` 按钮（`MuseSandboxExecutionChainView.swift:163-183`）调用 `live.requestTerminalOpen(via: openMuseTerminal)`（`MuseSandboxMessageChainView.swift:30`）；模式快捷菜单仍有无条件『Linux 终端』入口（`Poki/Modes/ModeQuickSwitch.swift:39-51`）；固定 Muse 模式中心也有入口（`HomeModePicker.swift:100-120`）；终端 transcript 采集逻辑未改（`MuseSandboxRuntime.swift:304-348`）。 |
| C3 参考现有实现，不做无依据重构 | 基本通过（P2-5 为行为扩展） | 复用 `MuseSandboxExecutionChainView`/`MuseSandboxChainPresenter`/`MuseSandboxChainExpansionStore`；新增纯辅助 `MuseSandboxMessageChain`；将 timeline turn 启动从 `isSandboxOnly` 扩到 `allowsSandboxTools` 有明确注释与 Auto 需求关联，但带来 P2-5 行为面扩大。 |
| A1 任意助手消息正下方可见完整链路 | 部分通过（P2-2） | 每轮最后一条 `.poki` 下显示该轮全部时间线条目；错误轮次无 `.poki` 时不可见；重启后/被裁剪/清空后不可见（已知限制）。 |
| A2 运行中高亮、完成打勾、长列表默认折叠可展开 | 部分通过（P2-4） | 同 G3/G4。 |
| 版本 0.3.5-alpha build 11 / UA | 部分通过（P1-1） | VERSION、project-base、三处 UA 已同步；`build-ipa.sh:85` 默认值仍 10。 |

## 4. 审计重点逐条核对

### 4.1 token 归属正确性
- `startThinking()` 是 `@MainActor` 同步方法，先 `currentTurnToken = UUID()` 再返回（`MuseSandboxRuntime.swift:253-263`）；`ChatModel` 为 `@MainActor`（`:372-374`），紧随其后读取 `currentTurnToken`（`:1277-1278`、`:1087-1088`）可靠。
- pi 引擎：`runModel` 在 `loop.run` 前启动 timeline（`:1275-1294`）；最终文本回调 `onText` 通过 `add(.poki(text))`（`:1308-1313`），`add` 统一给 `.poki` 打 `activeMuseTurnToken`（`:2706-2711`）。`ended()` 的最终/counted/Stopped/overTurns/stuck 气泡均走 `add(.poki)`（`:1819-1853`），此时 `executePreparedSendInAutomationScope` 的 defer 尚未执行（`:1065-1072` 在函数退出时运行），token 有效。
- direct 引擎：`executePreparedSendInAutomationScope` 在 `began` 后按 `prepared.access.allowsSandboxTools` 启动 thinking 并设置 `activeMuseTurnToken`（`:1083-1091`），`run()` 中文本/错误气泡同样走 `add`（`:1996-2005`），结束 `endThinking`（`:1098`），defer `endTurn`。
- `stop()`：`stop()` 不重置 `activeMuseTurnToken`，先 `resetForStop()` 仅清运行时的 `currentTurnToken` 并封口本轮条目（`ChatModel.swift:1914`、`MuseSandboxRuntime.swift:238-247`）；随后 `add(.poki(stoppedText))`（`:1932-1933`）仍能带上本轮 token；`phoneStepUnderWay` 时 Stopping 条目显式打 token（`:1934-1936`），异步改文案只替换 `.kind`（`:1947`）保留 token。
- stop 后立即新发送：`prepareSend` 先清 nil（`:879`），新任务 `await previous?.value`（`:853`）等旧任务结束；旧 defer 跑时 `activeMuseTurnToken` 为 nil 不会清到新轮（新 executePreparedSend 尚未开始）。`newConversation()`/`applyRestoredSession()` 也清 nil（`:607`、`:639`）。
- 非沙盒轮次（固定 Poki）：`allowsSandboxTools == false`（`CrossModeAccess.swift:35`），`runModel` 不 `startThinking`，active token 在 prepareSend/began 已为 nil，`.poki` 不打标，`lastAssistantEntryIDs` 不选它；`QuickRequest` 本地回复（`ChatModel.swift:1202,1206`）同样无 token。
- 固定 Muse 与 Auto：`allowsSandboxTools == true`，启动 timeline 并被 `accessForTurn` 允许 sandbox 工具（`ChatModel.swift:2144-2148`）；`startActivity` 用 `currentTurnToken ?? token`（`MuseSandboxRuntime.swift:180-188`）。
- 旧轮返回：runtime 侧 `finishCommand`/`finishActivity`/`endTurn` 均按 token 匹配，不会改新轮条目或清掉新轮 token；ChatModel 属性侧见 P2-1。
- 附注：`museRuntimeUsed` 现对 Auto 轮次也置 true（`:1086`、`:1276`），`stop()` 会调用 `resetForStop()`；对无 timeline 条目/仅手机工具轮次无副作用，手动终端命令自带 token 不受影响（`MuseSandboxRuntime.swift:214-225,238-247`）。

### 4.2 Codable 向后兼容与 timeline 限制
- `ChatEntry.museTurnToken: UUID?` 为可选属性（`ChatModel.swift:132-136`），Swift 合成 Codable 对 Optional 使用 `decodeIfPresent`，旧会话 JSON 缺该键可正常解码；新会话会多写一个可选字段。
- timeline 仅存在 `MuseSandboxRuntime.shared` 内存（`MuseSandboxRuntime.swift:143-145`），重启后恢复的旧会话虽保留 token 但无条目，链路不显示；这是可接受限制，但需在发布说明/已知限制中注明。

### 4.3 UI 检查
- 输入区上方：`ChatView.swift` 原 `MuseSandboxStatusBar` 调用已删除；无其它 App 调用点。
- 只显示一次：`ChatTranscript.body` 先算 `chainEntryIDs`（`ChatView.swift:864`），`.poki` 行仅当 `entry.museTurnToken != nil && chainEntryIDs.contains(entry.id)` 才渲染（`:1060-1068`）；`lastAssistantEntryIDs` 每个 token 只返回最后一个 `.poki` id（`MuseSandboxExecutionChain.swift:289-296`）。
- 无条目时不渲染：`MuseSandboxMessageChainView.swift:20-21` `if !items.isEmpty`，不会留下空卡片。
- 折叠默认/记忆：见 G4；组展开状态按 sessionID+turnToken 存 UserDefaults，折叠默认 false（`MuseSandboxExecutionChain.swift:342-348`）。单步详情 `expandedItems` 仅 @State，滚动回收后不保留（可接受）。
- 运行中折叠态显示当前步骤：`MuseSandboxExecutionChainView.swift:272-281` 取首个 `endedAt == nil` 条目标题，绿色显示。
- 展开后运行行高亮：绿色底/描边/运行中徽标；完成/失败图标替换原小圆点；thinking 行运行中额外显示 ProgressView+『运行中』（`:392-407`）。
- 终端按钮：位于 `chainHeader`（`showsHeader` 在 `terminalAction != nil && !groups.isEmpty` 时为 true，`:50-52,156-183`），与 group 行 Button 分离，无 Button 嵌套；`accessibilityIdentifier/Label/Hint` 齐备。
- 可访问性标识保持：原有 `muse.chain`、group/item/detail、expandAll/collapseAll 均保留；新增 `muse.chain.message`、`muse.chain.terminal`；单步图标全部 `accessibilityHidden(true)`，状态保留在 `accessibilityValue`（`MuseSandboxExecutionChain.swift:261-268`）。重复问题见 P2-6。
- `.poki` 行布局：外层 row 仍受 `entryHorizontalInset`/720 列宽约束；内部 `VStack(alignment: .leading, spacing: 6)` 将链紧接气泡；链自身 `.padding(.horizontal, MessageBubbleLayout.assistantHorizontalMargin)`（10pt）与 `MessageBubble` 的同一常量一致（`MessageBubble.swift:61,842`），左对齐合理。链内 `ScrollView` 高度受 `maxHeight=150` 约束（嵌套于外层滚动，沿用原状态条内联面板做法）。

### 4.4 既有测试/API 语义与新测试
- 既有 `MuseSandboxExecutionChainTests`：`MuseSandboxChainPresenter`/Grouper/Store 的公开 API、文案、标识、`estimatedInlineHeight` 公式均未变；`showsHeader` 在 `terminalAction == nil` 时等价于原 `showsBulkActions && !groups.isEmpty`，相关断言不受影响。
- 既有 `MuseSandboxStatusBarTests`：`MuseSandboxStatusPresenter` 与状态条文件未删改，API 语义保持。
- 既有 `CrossModeAccessTests`：`CrossModeAccess.swift` 未改动。
- 新测试 `PokiTests/MuseSandboxMessageChainTests.swift:31-103`：
  - `MuseSandboxTimelineItem` 参数标签顺序与声明一致（test `:18-26` 对应 `MuseSandboxRuntime.swift:75-77`）；
  - `XCTAssertEqual(ids, Set([...]))` 两侧均为 `Set<UUID>`，比较正确；
  - `entryKey` 断言 `"session-a|\(turn.uuidString.lowercased())"` 与 `MuseSandboxExecutionChain.swift:320-322` 一致；UserDefaults suite 清理方式与既有测试一致；
  - 测试类未标 `@MainActor`，但只用非隔离纯类型/结构体，可编译通过；`project-base.yml:187` 以目录 `sources: [PokiTests]` 收集，新测试文件经 xcodegen 自动纳入，无需改工程文件。
  - 覆盖缺口：新测试只覆盖纯辅助函数与展开存储，未覆盖 `ChatModel` 的 token 打标/`stop()`/defer 清理与 UI 渲染。

### 4.5 本地化
- 新增可视文案全部走 `ModeCopy.text(en:zhHans:zhHant:)`：`Poki/Modes/MuseSandboxExecutionChain.swift:177-185`（Terminal / Opens the Muse live terminal）与 `ModeCopy` 内联表（`Poki/Modes/ModeModels.swift:9-18`），用词与既有 `MuseSandboxStatusBar.swift:190-198` 完全一致；未新增 `LocalizedStringResource` 键，不会引入 String Catalog key gap。所述『3459 keys 0 gap 已通过』与本次改动方向一致（本次未触碰 `Shared/Localizable.xcstrings`）。

### 4.6 无依据重构/遗漏
- 未改动既有 `MuseSandboxRuntime` 的 startActivity/finish/animate 逻辑，只新增 `endTurn`；View 内部把私有 `bulkActionsHeader` 泛化为 `chainHeader` 并有 `showsHeader` 集中判定，属于必要复用而非无依据重构。
- `MuseSandboxStatusBar.swift` 保留只为历史测试/死代码（P2-7）；`chat.museToolTitle` 迁移后仍被写入但无 UI 读取，无语义影响。
- 未发现对 `MuseSandboxTools`、`ModeRouting` 等无关模块的改动；`generated-images/` 为工作树未跟踪目录，与本轮改动无关。

## 5. 验证缺口

- **未执行 XCTest / `native/ios-app/scripts/app-tests.sh`**：当前为 Windows 环境，无法运行 iOS 模拟器/测试；新测试与既有测试仅做静态审查，未获得编译或运行结果。
- **未执行 Swift 类型检查 / xcodebuild / xcodegen**：新增视图与测试文件未在本轮实际编译；`MuseSandboxMessageChainView` 的 SwiftUI body 语法、闭包隔离、目录收集纳入工程均基于静态阅读判断。
- **未做 UI/真机验证与截图**：仓库 `AGENTS.md` 要求 UI 改动附前后截图；本轮未在 Simulator/真机验证折叠、展开、运行高亮、对勾、终端跳转、滚动性能及输入区布局，也未验证无嵌套 Button 的实际点击行为。
- **未做本地化脚本复核**：本轮只确认 `ModeCopy` 用法与既有文案一致，未重新运行本地化审计脚本。
- **已执行**：`git diff HEAD` 全量审阅、`git diff --check HEAD`（无输出，通过）、相关源码/测试交叉检索。

## 6. 放行建议

1. 关闭 P1-1：把 `tools/pokimuse-build/build-ipa.sh:85` 默认构建号改为 11（或去硬编码），并在最终构建命令显式 `POKIMUSE_BUILD_NUMBER=11`，构建后核对 Info.plist `CFBundleVersion=11` 与 `BUILD-INFO`。
2. 合并前补齐验证：至少在 WSL/Xcode 环境跑一遍 `xcodegen` + 构建 + `PokiTests`，并补 UI 截图/真机或模拟器手动验证。
3. P2-1（token 比对清理）建议顺手加固；P2-2/P2-3/P2-5 可在本轮记录为已知限制或后续跟进；P2-4/P2-6/P2-7 为体验/清理项。
4. 完成以上后，代码层面建议放行 0.3.5-alpha build 11。

## 7. 复核（修复后）

- 复核时间：2026-12-21 06:59:04 +08:00（Asia/Shanghai）
- 复核范围：工作树相对 `HEAD 5bf2af1` 的最新改动，重点核对 `tools/pokimuse-build/build-ipa.sh`、`Poki/Chat/ChatModel.swift`、`Poki/Modes/MuseSandboxExecutionChain.swift`、`Poki/Modes/MuseSandboxExecutionChainView.swift`、`Poki/Modes/MuseSandboxMessageChainView.swift`；仍为只读审计，未改源码。

### 7.1 结论

**P1-1、P2-1、P2-4、P2-6 均已关闭。** 修复方式与建议一致，未发现新增回归；此前结论更新为：P0 = 0，P1 = 0，保留 P2 = 4（P2-2、P2-3、P2-5、P2-7，其中 P2-7 为无害历史死代码仅记录）；代码层面建议放行，仍受第 5 节验证缺口约束（未跑 XCTest/构建/UI 验证）。

### 7.2 逐项复核

| 项 | 状态 | 修复证据与复核结论 |
| --- | --- | --- |
| P1-1 构建号默认值 10 | **已关闭** | `tools/pokimuse-build/build-ipa.sh:85` 已改为 `CURRENT_PROJECT_VERSION="${POKIMUSE_BUILD_NUMBER:-11}"`；与 `VERSION:1`、`project-base.yml:25-26` 的 0.3.5-alpha / 11 一致；`dist/BUILD-INFO-0.3.5-alpha.json` 记录 `build=11`。 |
| P2-1 activeMuseTurnToken 清理无比对 | **已关闭** | `ChatModel.swift:487-497` 新增 `activeMuseTurnRunToken` 与 `resetMuseTurn()`；direct（`:1101-1102`）与 pi `runModel`（`:1293-1294`）在写入 turn token 时同步记录本轮 `token`；`executePreparedSendInAutomationScope` 的 defer（`:1076-1084`）仅当 `activeMuseTurnRunToken == token` 时才 `endTurn(token: activeMuseTurnToken)` 并 `resetMuseTurn()`；`newConversation`（`:617`）、`applyRestoredSession`（`:649`）、`prepareSend`（`:889`）、`began`（`:1654`）均改为 `resetMuseTurn()`。旧轮 defer 因 runToken 不匹配不会清到新轮绑定/不会结束新轮 runtime turn；stop 后旧轮清理时 runtime `currentTurnToken` 已由 `resetForStop()` 清空，`endTurn` 跳过无副作用。C1 契约在 ChatModel 属性侧与 runtime 侧均闭环。 |
| P2-4 折叠组头完成态无对勾 | **已关闭** | `MuseSandboxExecutionChainView.swift:262` 改为 `group.hasFailed ? "xmark.circle.fill" : "checkmark.circle.fill"`（失败红叉、成功绿勾；运行中仍由 `:256-260` ProgressView 分支显示）；折叠态即可区分运行/成功/失败。 |
| P2-6 可访问性标识重复 | **已关闭** | `MuseSandboxExecutionChain.swift:188-196` 新增 `terminalButtonIdentifier(_:)`（`muse.chain.terminal.<首组 turnToken>`，空则 `shared`）与 `messageChainElementIdentifier(_:)`（`muse.chain.message.<turnToken>`）；调用点 `MuseSandboxExecutionChainView.swift:180`（`groupTokens`）与 `MuseSandboxMessageChainView.swift:43`（`turnToken`）。每轮消息链的 wrapper 与终端按钮标识均带唯一 turnToken 后缀；`MuseSandboxStatusBar` 的链面板未传 `terminalAction`，不会产生同名终端按钮；原 group/item 标识未变。 |

新增标识辅助函数暂无单测断言（现有 `MuseSandboxExecutionChainTests:279-289` 只覆盖旧标识常量），属测试覆盖小缺口，不影响功能。

### 7.3 仍保留的问题与限制

- **P2-2（未关闭）**：失败轮次无任何 `.poki` 气泡时链路仍无锚点不可见（`ChatModel.swift` 失败分支只加 `.note(.problem)`；`MuseSandboxExecutionChain.swift` 锚点仅认 `.poki`）；`saveTaskMemory` 失败提示仍可能抢占最后 `.poki` 锚点。
- **P2-3（未关闭/已知限制）**：timeline 仅内存、200 条裁剪、重启后不显示属已记录限制；运行中 `clearTerminal(includingTimeline: true)` 清 `currentTurnToken` 导致后续条目脱链的边界仍在（`MuseSandboxRuntime.swift:341-347`）。
- **P2-5（未关闭/待产品确认）**：Auto 轮次统一启动 timeline（`allowsSandboxTools`），纯手机工具轮次若流式输出 thinking 仍可能出现「执行链路」卡片。
- **P2-7（保留，无害）**：`MuseSandboxStatusBar` 视图与 `museToolTitle` 仍为无 UI 消费的死代码，保留用于既有 `MuseSandboxStatusBarTests`；后续可清理。
- **验证缺口不变**：本轮复核仍为静态审查，未运行 XCTest、未重新构建 IPA、未做 Simulator/真机 UI 验证；修复后的编译与行为需由构建/测试流水线最终确认。
