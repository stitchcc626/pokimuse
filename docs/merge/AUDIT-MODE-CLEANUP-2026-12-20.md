# 独立代码与项目审计：模式严格互斥 / 移除安装与签名 / 移除本地提供商 / OpenCode Go 语音（0.2.3-alpha build 4）

- 审计角色：auditor-r4（独立只读审计，不参与 task-17/18/19 实现；唯一写入为本文件）
- 审计范围：工作区 D:\workspaces\deepseekworkspace\pokimuse 未提交改动（基线 dd2230a）
- 对象：task-17 模式路由、task-18 移除安装与签名、task-19 移除本地提供商 + OpenCode Go 语音，以及对应测试与本地化
- 结论状态：**静态有条件通过（3 个 P1 待修复）；最终结论待 lead 的 build / IPA / live / release 证据补齐**

## 1. 结论摘要

| 编号 | 级别 | 结论 | 说明 |
| --- | --- | --- | --- |
| F-1 | P1 | 未通过 | Muse 模式会向模型暴露并可执行 connector 工具，违反“Muse 只有 4 个沙箱工具” |
| F-2 | P1 | 未通过 | 语音 / FastVoiceActions 无模式门控，Muse 下仍可操作手机（打开微信等） |
| F-3 | P1 | 未通过 | 选择 OpenCode Go Voice 后，标准语音常规入口被 canTalkLive 挡住，听写+Go 文本+朗读回退实际不可达 |
| F-4~F-6 | P2 | 建议修复 | Auto 续接/restoredContext/共享 active、本地迁移 senses.model off、Go Voice 切换与文案、本地化死键 |

静态验证已通过项：
- `python tools/l10n/check_zh.py`：8 个 String Catalog、3459 keys、0 gap、0 unresolved（Localizable 中 intentional untranslated: Dream）。
- 全量解析：`*.xcstrings` 8 个、`*.json` 10 个、`*.plist/*.storyboard/*.xcscheme/*.entitlements` 3 个，0 个解析失败。
- `git diff --check`：0 错误。
- 被删文件（SigningViews/RenewSignIn/LocalModels）删除的声明未在现存 Swift/YAML 中发现悬空引用；`DetailsRoute.updates`、`RenewSignIn`、`SigningUpdatesPage`、`SigningSection`、`AppleAccountPage`、`VerificationCodeSheet`、`ProviderRef.local`、`ModelPick.local`、`ModelUse.local`、`OnDeviceDecisions`、`QuickFixes.Choice.apple/.downloaded` 等引用均为 0。
- Localizable 本轮删除 31 个 key，逐一比对现存非测试 Swift 源码，0 个“已删但仍被引用”。
- 未执行：XCTest、Simulator/真机、IPA 构建与安装、GitHub/Gitee release、在线更新 live 验证（由 lead 补齐）。

## 2. 需求 1：严格模式互斥（task-17）

### 2.1 已确认正确的部分
- `ModeRouting.parse`（`native/ios-app/Poki/Modes/ModeModels.swift:89-157`）：支持 `@沙箱执行` / `@sandbox` / `@poki执行` / `@poki 执行` / `@poki`，大小写不敏感、连续多个标签、最后标签生效、标签剥离、空白 trim；`@pokimuse`、`@sandboxed` 因边界检查不误判；多标签用例与测试一致。
- `ModeRouting.resolve`（`ModeModels.swift:103-128`）：固定 `.muse` 恒为 muse、固定 `.poki` 恒为 poki，忽略反向标签但剥离标签文本；Auto 顺序为 显式标签 → `QuickRequest.match(body)` → `requestsSandbox(body)` → 保留 active（active 仅 .muse/.poki）。
- `ModeController.applyActive`（`ModeController.swift:173-179`）：仅 `preference == .auto` 生效，只改 `active` 不写 preference、不落盘；固定模式无副作用；init/select 维持 pref 与 active 一致（`ModeController.swift:61-65,144-161`）。
- `ChatModel.prepareSend`（`ChatModel.swift:784-791`）：先路由、Auto 时 applyActive、`routedText` 用于 QuickRequest / 模型消息 / `taskRequest` / SessionNamer / ChatContinuation / countedScroll；用户条目保留原文（`:850-859`）。空 body 回退原文，仅导致纯标签消息把标签当正文发给模型（见 F-4）。
- QuickRequest 门控（`ChatModel.swift:878-880`）：`!museActive` 且匹配 `routedText`；`:1033` 执行分支再次 `!museActive`；Muse 下 `quickRequest` 为 nil，不会走 `openApp`。
- `Harness.toolSpecs`（`Harness.swift:421-443`）：`museOnly=true` 直接返回 `MuseSandboxTools.specs`（4 个：shell_execute/file_read/file_write/file_edit，`MuseSandboxTools.swift:24,90-95`），即使传入 split-view 标志也如此；默认/显式 `includeMuseSandbox: false` 的 Poki 目录不含 4 个沙箱工具；生产代码无 `includeMuseSandbox: true` 调用。
- `Harness.taskInstructions`（`Harness.swift:290-293,362-369`）：`museSandbox=true` 提前返回 Muse 身份 + `MuseSandboxTools.instructions` + 可选 MuseGoals/Jailbreak/Plugins，notes 为空；不再拼接 Poki 手机工具、bundle ids、skills、memory。`museSandboxIdentity` 明确“仅 4 个沙箱工具、不操作 iPhone 应用、遇到打开微信须说明并提示切换”。
- `MuseSandboxTools.instructions`（`MuseSandboxTools.swift:20-22`）：保留“无 phone tools、不得声称已操作 iPhone”，无 Poki 工具说明。
- `performCall`（`ChatModel.swift:1891-1952`）：先 `MuseSandboxTools.handles` → 仅 `museActive` 时执行 sandbox；其余工具在 `museActive` 时统一返回错误，位于 `switch call.name` 之前；Poki 模式下 sandbox 工具被 `guard museActive` 拒绝。
- `modelLoop`（`ChatModel.swift:1398-1428`）：`loop.museSandbox != museActive` 时重建 loop 并传入 `museOnly: museActive`；direct 引擎声明工具也走 `museOnly`（`:1769-1777`）并在 `declared.contains` 后才 `perform`（`:1802-1807`）。
- 测试：`ModeRoutingTests.swift`（固定模式反向标签、Auto 标签/QuickRequest/关键词/保留 active/注入 quickMatch、applyActive 仅 Auto 且不持久化）与 `MuseSandboxToolsTests` 新增 3 个用例覆盖 Harness 层；这些断言对修复前的旧行为会失败（旧实现 Muse 下会 QuickRequest match 并暴露 Poki 工具）。

### 2.2 F-1（P1）Muse 模式仍暴露并可执行 connector 工具，不是“只有 4 个沙箱工具”
- 证据链：
  - `ChatModel.runModel`（`ChatModel.swift:1112-1118`）在任何模式下执行 `ConnectorTools.mentioned(prepared.message)`、`await ConnectorTools.prepare(mentioned)`、`loop.connectorTools = splitSession != nil ? [] : ConnectorTools.tools(...)`，并把 `Harness.connectorInstructions(...)` 拼进 instructions。
  - `PiLoop` 在初始化和 `prepareRequest` 中把 `shelf.tools` 合并进 tools：`PiLoop.swift:620-630`（`+ shelf.tools`）、`PiLoop.swift:689-694`（`agent.tools = ... + shelf.tools`）。
  - connector 的 `AgentTool` 闭包直接 `MCPSessions.shared.call(...)`（`ConnectorTools.swift:87-111`），不经过 `ChatModel.performCall`，因此 `museActive` 拒绝分支对其无效。
  - `Harness.connectorInstructions`（`Harness.swift:167-172`）文本为 “Prefer a connector’s tool over opening its app on the phone…”，属于 phone 文案，且在 Muse 下会被追加。
- 影响：Muse 偏好或 Auto 路由到 Muse 时，只要存在自动 connector 账户或消息中 @connector，模型实际可用工具 = 4 个沙箱工具 + 若干 connector 工具，并能真实执行 connector 调用（读写外部服务）；违反“Muse 只走 iSH 沙箱 / 仅 4 个沙箱工具 / 指令无 phone 残留”。
- 为什么测试没抓到：`MuseSandboxToolsTests.testMuseOnlyToolSpecsDeclareOnlyTheFourSandboxTools` 只验证 `Harness.toolSpecs(museOnly: true)` 的返回值，未验证 `PiLoop` 组装后的最终 tools，也未覆盖 `runModel` 的 connector 注入。
- 修复建议：`runModel` 中当 `museActive` 时跳过 `ConnectorTools.mentioned/prepare`，设置 `loop.connectorTools = []`，不打 `connectorInstructions`；如需保留 connector 能力须明确产品决策。补回归测试验证 Muse 最终工具集合仅 4 个（含 connector 已配置场景）。

### 2.3 F-2（P1）语音 / FastVoiceActions 绕过模式隔离，Muse 下仍可操作手机
- 证据链：
  - 语音工具直接调用核心：`AppModel.swift:497-518` 的 `runVoicePhoneTool`（`core.tool`）与 `runFastVoicePhoneTool`（`core.fastVoiceTool`），不经过 `ChatModel.performCall` 或任何 `ModeController` 判断。
  - `FastVoiceActions.match` 直接执行 `QuickRequest.match(clause)` 并返回 `.openApp`（`FastVoiceActions.swift:453`），`executeFastPath` 的 `.openApp` 发 `do`/launch（`:1239-1241,1252-1254`）；标准语音 `VoiceModel` 的 phoneTools（`look/do/open_app`，`VoiceModel.swift:5807`）也通过 `phoneToolResult` 直连 core。
  - 入口无模式门控：`PokiApp.chatPage` 把 `openVoice: openLiveVoice` 传给 `ChatView`（`PokiApp.swift:230-233`）；`openLiveVoice`（`:637-642`）只判断 `canTalkLive`；`takeEntry`（`:663,684`）同样；`VoicePage`/`TalkActivity.startHere`（`TalkActivity.swift:136`）会启动 `VoiceModel.start`。全仓 `ModeController`/`museActive` 搜索显示语音代码零引用。
  - UI 可达性：选择 Muse 后主界面仍是 Chat + `MuseSandboxStatusBar`（`Modes.active` 只影响状态栏/模式中心等），没有隐藏语音按钮；`ChatView` 输入框主按钮空文本时调用 `openVoice`（`ChatView.swift:2256-2263`）。
- 影响：Muse 固定模式或 Auto 路由到 Muse 时，用户用语音说“打开微信”，可由 `VoiceModel`/`FastVoiceActions` 直接执行 `do`/launch 设备工具，完全绕过 `prepareSend` 的模式路由与 `performCall` 守卫。这是需求 1“Muse 模式无论怎样都走 iSH 沙箱（不得触发设备工具）”的直接违反。
- 修复建议：在语音入口（`openLiveVoice`/`takeEntry`/`VoiceModel.start`）和 `FastVoiceActions`/phoneTool 闭包统一检查 `app.modes.active == .muse` 并拒绝/给出模式提示；或在 Muse 下禁用 Talk/Voice 入口。补测试：Muse + voice 入口不得执行 phone tool，FastVoiceActions 不 launch app。

### 2.4 F-3（P1）选择 OpenCode Go Voice 后标准语音入口不可启动（需求 4 回退实际不可达）
- 证据链：
  - `ModelPicks.pick(.voice, .go)` 调用 `VoiceDirect.disableAllLive` 后写入 Go pick（`ModelUses.swift:448-457`）；`disableAllLive` 关闭所有 liveVoice/OpenAI/Gemini 开关并设 `routePreference = .off`（`VoiceDirect.swift:179-193`）。
  - `VoiceModel.canTalkLive`（`VoiceModel.swift:1296-1301`）只返回 `usesChatGPTSubscription || VoiceDirect.apiKey != nil || bridge != nil || rehearsing`，不含 `VoiceDirect.canDictate`；而 `canTalk`（`:1287-1292`）才包含 `canDictate`。
  - 常规入口：`PokiApp.openLiveVoice`（`:637-642`）与 `takeEntry`（`:663,684`）用 `canTalkLive` 门控；仅选 Go Voice 时 `account=nil`、`apiKey=nil`（route off 的 `VoiceDirect.account` guard，`VoiceDirect.swift:93-100`）、`usesChatGPTSubscription=false`，故 `canTalkLive=false`，点击聊天主按钮不会进入 `VoiceModel.start`，而是触发 `keyAsked` → 提示 “No Voice Key Set Up / Talk needs ChatGPT, an OpenAI key, or a Gemini key…”（`ChatView.swift:1659-1667,1785-1789`）。
  - `VoiceDirect.canDictate` 虽支持 Go pick + provider key（`VoiceDirect.swift:195-203`），且 `VoiceModel.start` 内部有 `startDictation` 回退（`:1550-1579`），但该分支依赖 `start` 被调用；只有后台 `TalkHereIntent → TalkActivity.startHere`（`TalkActivity.swift:136`，未检查 canTalkLive）等旁路可能触达，普通 UI 的 Talk 按钮/前台入口均不可达。
  - `VoiceView.liveModel` 会显示 Go 模型名并给绿色圆点（`VoiceView.swift:114-128`），但无独立启动按钮；`VoiceView` 的 Standard Voice 卡片仍写 “Talk back and forth in real time”（`:39-41`）。
  - `VoiceGoSelectionTests` 只断言 `canDictate` 与 `ModelPicks.current`，没有 `canTalkLive`/`openLiveVoice` 路径测试，因此漏检。
- 影响：需求 4 的 “OpenCode Go 语音 = 听写 + Go 文本回答 + iOS 朗读” 回退在常规语音入口不可用；用户选择 Go 后主按钮报错“没有语音密钥”，形成死路（除非同时有 Mac voice bridge 或调试旁路，而有 bridge 时 Go pick 又会被 bridge 路由盖过）。
- 修复建议：让 `canTalkLive`（或 `openLiveVoice`/`takeEntry` 的门控）在 `VoiceDirect.canDictate(in:)` 为真时放行；确认 Go 路由下 `start` 走 `startDictation` 而非 live session；补充针对 `VoiceModel.canTalkLive` / `openLiveVoice` 条件的单元测试。

### 2.5 F-4（P2）Auto 逐条路由与会话状态一致性残余
- `ChatModel.prepareSend` 在 `kind == .poki` 时仍执行 `ChatContinuation.resolve(routedText, ...)`（`ChatModel.swift:795-821`）：Muse 模式 / Auto 路由到 Muse 的用户输入“继续/continue/继续执行”等，可能命中旧 Poki 会话的 `resume` 并 `applyRestoredSession` 切换会话（`:801`），或 `clarify` 直接返回并回复“Which task would you like to continue?”（`:802-820`）。该路径属于 Poki 自动化会话逻辑，与 Muse 模式无关，却会拦截本轮 Muse 消息。
- 同函数与 `runModel` 会无条件拼接 `restoredContext`（`restoredSession?.modelContext`，`ChatModel.swift:373,905,1117`）与 `continuation`：`modelContext` 来自 `SessionStore` 保存的会话（含历史 tool call 的 `do/look` 参数与结果、`Plan/Step` 等，`SessionStore.swift:102-140`）。Auto 从 Poki 会话恢复或应用自动恢复旧会话后，切到 Muse 时会把旧手机工具历史注入 Muse instructions，违背“Muse 指令无 phone/bundle/skills 残留”的意图（静态 `Harness.taskInstructions` 测试测不到）。
- `routedText = modeRoute.body.isEmpty ? text : modeRoute.body`（`ChatModel.swift:791`）：纯标签消息（如 `@沙箱执行`）会把原始标签文本当正文发给模型，属小瑕疵。
- `ModeController.active` 是共享可变状态：Auto 路由在 `prepareSend` 里 `applyActive` 修改全局 active，`museActive` 是实时计算属性（`:341`），`modelLoop` 只在 `modelLoop` 调用时按当时 active 重建（`:1398-1428`），`performCall` 用实时值（`:1925,1950`）。同一 App 内多个 Chat 实例（如 Duo companion / AskPoki / 后台）在 Auto 下并发发送，或一轮执行中用户切换模式（`ModeController.select` 直接改 active），会出现 loop 工具集与实时 `museActive` 不一致：沙箱工具被 `guard museActive` 拒绝、或手机工具被 muse 分支拒绝；这是 fail-closed 的隔离（不会越权执行），但会产生误导性的工具错误和半途任务失败。建议把“本轮模式”固化到 PreparedSend/loop（每轮捕获），或至少在模式切换时中止/重建当前任务。
- `requestsSandbox` 关键词（`ModeModels.swift:130-137`）含“文件、目录、命令、指令、脚本、编译、终端”等宽泛词；Auto 下“把文件发给张三”“整理目录”等手机任务会被路由到 Muse，需用户加 `@poki执行`。属可接受启发式的误判，建议在文档/UI 中提示或收窄词表。

## 3. 需求 2：移除“安装与签名”（task-18）

### 3.1 已确认移除
- 入口/路由/页面：`PokiDetailsView` 删除 “Signing & Installation” 行（accessibility id `moreSettings.updates`）、`DetailsRoute.updates` case 与 `SigningUpdatesPage()` 目标，`DetailsRoute` 枚举剩余 case 无 updates；全仓不存在 `SigningUpdatesPage` / `DetailsRoute.updates` 引用（仅保留 `SetupIssueHint.Target.updates` 兼容路由，指向 About，`PokiApp.swift:226,244`；`ChatView.swift:638` 仍处理 target，但无 hint 产生它）。
- Setup/Welcome：`SetupItem.appleAccount` 删除、`appleAccountSection` 删除、`WelcomeLocalModels()` 与 footer 本地模型文案删除（`WelcomePanel.swift` diff）；`StartStyle.swift` 删除 `case .item(.appleAccount)`；`SetupView.swift` 删除 `SigningSection()` 与验证码 sheet；`SetupState.swift` 注释同步。
- 通知/提示：删除 `RenewSignIn.swift`、`PokiApp` 的 `renewAsk/RenewSignInSheet/afterSetup/renewDue` 与 `.task { signer.handedAtLaunch }` 引导；`SelfSigner.remindIfExpiring()` 删除、prepare 成功后的 “Poki Renewal Ready → Settings > Signing & Installation” 通知删除；`ChatView.SetupIssueHint.homeLine` 删除签名到期提示；`SetupView`/`PokiDetailsView` 的 `VerificationCodeSheet` 入口删除。
- 兼容项：`SigningViews.swift` 仅剩 `UpdateStep`、`ExpiryWarning`、`@Entry var pokiDetailsOpen`（文件 37 行）；`SelfSigner` 保留 `profileIsFree/profilePlist/installedProfile/installedProfileExpiry/installedProfileIsFree/warnWithDaysLeft/sessionExpired*` 等供 `SelfSignerTests`/`SigningProfileTests`/`AppModelTests` 编译；`UpdateStep`/`ExpiryWarning` 未被任何现存 UI 使用。
- 测试：`SigningPageTests.swift`、`RenewSignInTests.swift` 删除；新增 `SigningProfileTests.swift` 验证 profile 的 7 天免费/年费/企业/incomplete、`profilePlist` 解包、`installedProfile(at:)` 的路径与 mtime 缓存逻辑；`AppModelTests` 将 `testHomeLineAndDrawerWarnInTheLastTwoDaysOfSigning` 改为 `...DoNotWarn...`，断言不再 link `.updates`、不再包含 “Poki’s signing ends soon”，且回退到 `SetupIssueHint.first/relayIssue`；`SettingsRowLayoutTests` 将签名行样例替换为 Notifications 行（保留布局回归目的）。
- 本地化：`tools/l10n/check_zh.py` 通过（0 gap/0 unresolved）；本 diff 删除的 31 个 key 无任何仍被源码引用；非测试源码中无 “Signing & Installation / Signing & Updates / 安装与签名 / SigningUpdatesPage / RenewSignIn / AppleAccountPage / VerificationCodeSheet” 等用户可见引用（`SigningViews` 的 “Poki stops opening after …” 仅作为兼容 `ExpiryWarning.message` 存在，无 UI 调用）。

### 3.2 残余风险（P2，不阻塞）
- `Localizable.xcstrings` 仍保留一批签名/续期旧文案 key（如 “A free Apple Account signs Poki for 7 days. Signed in here, Poki renews itself.”、“Optional. Sign in to your Apple Account here to renew Poki without a Mac.”、“Connect this iPhone, open Poki Setup, then choose Set up Poki or Renew.” 等）。源码静态扫描无法完全区分“已删页面遗留”与“SelfSigner 动态错误文案（`localizedErrorText` 运行时查表）”，但至少多条为已删页面遗留；它们当前无 UI 引用、不会显示，属死 key 清理不彻底。建议对照 `SelfSigner` 动态 key 白名单再清一次，避免误删动态错误文案。
- `SelfSigner` 仍保留 `installMessage`、`needsAppleAccountForRenewal`、`freeSigning` 等内部状态；`ChatModel.send`（`:695`）与 `:1585`、`PokiApp`（`:397,:440,:477,:483`）、`AppModel` 仍读取 `signer.installMessage` 作为“更新安装中”守卫；`SelfSigner.notify("Poki Will Close to Finish the Update")` / `"Poki Was Updated"` 仍在代码中，但删除页面后没有用户入口调用 `install`，所以常规路径不可达。属保留基础设施的预期残留，需在最终报告注明“内部运行时保留、无用户入口”。
- `AppModelTests` 仍保留 `testExpiryWarningOnlyInTheLastTwoDays` 与 `testSigningPageOffersTheWayToTheUpdate` 两个测试（名称/注释仍称 Signing page），它们只测试保留的 `ExpiryWarning`/`UpdateStep` 兼容类型，不验证 UI 已移除；不构成功能回归，但容易误以为签名页仍存在。

## 4. 需求 3：移除“本地”模型提供商（task-19）

### 4.1 已确认正确
- `ModelUses.swift`：`ProviderRef.local`、`ModelUse.local`、`ModelUse.accounts` 删除；`ProviderRef.all` 不再以 `.local` 开头（`:86-92`）；`ModelPick.local` 删除；`ModelPicks.groups` 删除 local 分支；`ModelPicks.current(.decision)` 不再返回 `.local`（`:413-425`）；`ModelPicks.pick` 删除 `.local` 相关 case；`ModelTickList` 删除 local rows/toggle/refresh 分支（`case .local` 全清）；`SensesLocalModel.current` 改用 `LocalModels.onPhone`，`LocalModels` 仅保留 `onPhone`/`downloadFinished`（History 内部）。
- `QuickFixes.swift`：`Choice` 只剩 `.none/.account`，`raw`/`init?(raw:)` 对旧 `apple`/`downloaded` 返回 nil；`choice(in:)` 对无法识别的遗留 raw 写回 `none`、删除 `quickFixes.settings` 与 keychain token（`:44-52`）；`OnDeviceDecisions` 整段删除；`makeDecider` 只剩 `.account` 分支。
- `ModelSettingsView.swift`：删除 `LocalRecommendation`/`LocalProviderDetail`/`LocalProviderRow` 渲染与 “Local is always there” 文案（AddAccount footer 改为无 Local）；新增 `ProviderUseValue`（`:722-744`）供 provider 行显示当前用法；`Local` 行不再出现在 providers 列表。
- `Settings/LocalModels.swift` 删除；`LocalModels` 类型移回 `ModelUses.swift`（History 内部保留）；`LocalModels.downloadFinished` 不再操纵 `QuickFixes`。
- `LocalProviderMigration.runIfNeeded`（`ModelUses.swift:265-289`）：一次性（`models.localProvider.removed`）迁移：调用 `QuickFixes.choice(in:)` 将旧 `apple/downloaded` 读成 Off 并写回 `none`；删除 `senses.model`/`local.offered.senses`/`local.offered.decision`/`local.useWhenReady`；旧 Go Voice pick + routePreference `.automatic` → `VoiceDirect.disableAllLive`；`ModelKeys.saved += 1`。
- 旧持久化安全：`ModelUsesTests.testLocalProviderIsGoneAndLegacyLocalPicksMigrateSafely` 覆盖 apple/downloaded 决策、senses/offered 清理、无 local 组、ProviderRef 无 local；`QuickFixes.choice` 对旧 raw 写回 `none` 的断言有效；迁移入口挂在 `ModelPicks.groups/current` 与 `SensesLocalModel.current`，首次读取即触发。
- 全仓删除枚举引用检查：`ProviderRef.local`/`ModelPick.local`/`ModelUse.local`/`OnDeviceDecisions`/`LocalModels.available|setOffered|recommends|downloadRecommended|offered|isOffered|useWhenReady` 无残留；`LocalModels`/`SensesLocalModel`/`LocalModel` 仍被 History 的 `BacktapeModel/BacktapeWriter/SensesViews/ModelUses` 内部使用，且 `SensesViews` 仅让用户选 “Insights Model” 的既有 Senses 设置（非模型提供商），符合“History Backtape/Apple 内部保留”。
- 本地化：源码扫描无残留“用户可见本地模型提供商”文案；“Poki thinks with a model from your own account.”（Welcome footer 已改）、AddAccount footer 已改；`tools/l10n/check_zh.py` 通过。

### 4.2 F-5（P2）本地迁移与内部保留的边界问题
- `LocalProviderMigration` 无条件 `defaults.removeObject(forKey: "senses.model")`（`ModelUses.swift:279`）。`SensesLocalModel.set(nil)` 写入的 “off” 会被一并清除，迁移后 `SensesLocalModel.current` 回落到 `models.first`（Apple Intelligence 或已下载模型），原本被用户关闭的 Senses 本地笔记模型会重新启用。`SensesLocalModel` 仍保留 `if saved == "off" { return nil }` 语义（`ModelUses.swift:173-183`），因此建议迁移仅在 saved 为 `apple/downloaded` 时清除，保留 `"off"`。属数据迁移边界缺陷（隐私偏好回归），非崩溃。
- `ModelUsesTests` 新测试只检查 `senses.model` 被删除并回退 `.off`（模型 pick 侧），未覆盖 `SensesLocalModel.current` 在 `"off"` 情形应保持 nil；也未覆盖 History 的 Apple/Backtape 在移除 Local 提供商后仍可用的回归。建议补充用例。
- `Localizable.xcstrings` 仍存在未被引用的本地模型文案（如 “Apple Intelligence is downloading its model…”、“A small model on this iPhone makes quick choices…” 等），若这些 key 来自已删 Local 页面则可继续清理；`LocalModels.swift` 删除后无遗漏引用。

## 5. 需求 4：OpenCode Go 语音（task-19）

### 5.1 已确认正确
- OpenCode Go 目录只有 `chat`/`decision` 类型（`OpenCodeGoCatalog.swift`），代码与注释/UI 多处明确“无 Realtime 端点，Voice 为听写+Go 文本+朗读”（`ModelUses.swift:261-263,339-341,409-411,449-452,570,756`；`CustomProviderViews.swift:68`；`ModelSettingsView.swift:448`），未发现把 Go 描述为 Realtime 的实现代码或 API 调用。
- `VoiceDirect.account(in:)` 在 `routePreference == .off` 时返回 nil（`VoiceDirect.swift:93-100`）；`disableAllLive` 关闭所有 custom `liveVoice`、OpenAI/Gemini 开关并写 `routePreference=.off`（`:179-193`）。
- `ModelPicks.pick(.voice, .go)`：校验 Go 提供商/`isChatModel` → `disableAllLive` → 写 Go Voice pick（`ModelUses.swift:448-457`），不再设 `.automatic`；`pick(.voice, .voice(...))` / `.chatgptVoice` 清除 Go pick（`:435-443`）；`pick(.voice, .off)` 关闭 live 并清 Go（`:444-447`）。
- `ModelPicks.current(.voice)` 顺序：ChatGPT Voice active → live account → Go pick → off（`:402-412`）。Go pick 后 `routePreference=.off`，`chatGPTVoiceStatus` 为 off、`VoiceDirect.account` nil，因此即使存在 ChatGPT/OpenAI/Gemini live 账户，Go pick 也生效（`VoiceGoSelectionTests.testGoVoicePickOverridesChatGPTSubscriptionVoice` / `...DisablesLiveAccounts...` 覆盖）。
- `groups(.voice)` 对 Go 提供商用 `goItems` 列出所有 Go chat 模型（`ModelUses.swift:338-359,380-384`），不受 Chat tick 限制；`ModelPicks.pick` 选 Go 不触碰 Chat 选择（测试断言 Chat 不变）。
- `VoiceDirect.canDictate` 在无 Chat key 但 Go Voice pick + provider key 时返回 true（`:199-203`）；`VoiceView.liveModel` 在无 live/ChatGPT 时显示 Go 模型名（`VoiceView.swift:114-128`）；`VoiceModel.route` 有 “Dictation to X; Poki reads the answer aloud” 文案（`:1385-1388`，但见 F-6）。
- 测试：`VoiceGoSelectionTests` 5 个用例覆盖持久化/不移动 Chat/route off/覆盖 ChatGPT/关闭 live/切 live 清 Go/再次选 Go/仅 Go pick 可 dictation/旧 Go pick 自动路由迁移；与 `ModelUses`/`VoiceDirect` 当前实现逻辑一致。

### 5.2 F-3（P1，详见 2.4）
仅选 Go Voice 时 `VoiceModel.canTalkLive` 为 false，常规 Talk 入口（`openLiveVoice`/`takeEntry`）不启动 `startDictation`，Go 语音回退不可达。这是需求 4 的主要功能缺口。

### 5.3 F-6（P2）Go Voice 的 UI/路由切换细节
- `VoiceView` 的 Standard Voice 卡片详情固定写 “Talk back and forth in real time”（`VoiceView.swift:39-41`），而 Go Voice 实际是听写+朗读；`VoiceModel.route` 的准确文案（`:1387`）当前未见 UI 使用点。建议在 Go pick 下调整卡片/说明，避免称实时对话。
- “切换 live 清除 Go”只在 `ModelPicks.pick(.voice, ...)` 路径成立（`:435-447`）。直接保存 Gemini key 会自动 `VoiceDirect.set(.gemini, on: true)`（`ModelSettingsView.swift:664`），设置 `routePreference=.direct` 并让 live 生效，但 **不清除** 已存储的 Go Voice pick；之后关闭 Gemini live（`VoiceDirect.set(..., on:false)` 在 route 为 direct 且无 account 时回 `.automatic`，`VoiceDirect.swift:173-175`）时，旧 Go pick 会重新在 `current(.voice)` 出现。OpenAI key 保存路径（`:663`）在 route off 时不会把 route 改回 direct（`set` 条件不含 openai+非 chatgpt），所以 Go pick 保持生效但 live 未启用。行为不完全一致，建议所有 live 启用/切换入口统一清 Go pick，或在 current/route 层显式定义优先级。
- `ModelPicks.current(.voice)` 在 `routePreference == .direct` 且 `VoiceDirect.apiKey == nil`、`selectedProvider == .chatgpt` 时返回 `chatgptVoice active`；同时 `VoiceDirect.account` 也可能非 nil。这与旧逻辑一致但优先级规则分散在三处，建议补文档/测试覆盖边界。

## 6. 测试、项目质量与验证边界（需求 E）

### 6.1 新增/修改测试评估
- `ModeRoutingTests`：覆盖标签解析边界/大小写/连续标签/最后标签、固定模式反向标签、Auto 标签优先于 QuickRequest/关键词、中文“打开微信”与 open Calculator、关键词→Muse、保持 active、注入 quickMatch、applyActive 仅 Auto 且不改 preference/不持久化、固定模式忽略 applyActive。**未覆盖**：空 body 纯标签回退；Auto 多标签之后 body 路由；`ModeController.select` 与 active 一致性；Muse 下 continuation/restoredContext；实际 PiLoop 最终工具集（connector 泄漏漏检）。
- `MuseSandboxToolsTests` 新增：museOnly 4 工具（含 split 标志）、排除 do/look/open_app/finish_task/ask_user/web_open 等、Poki 目录与沙箱工具互斥、Muse 指令无 phone 词且含身份/工作区，Poki 指令仍含 find_app。**局限**：只测 `Harness.toolSpecs/taskInstructions` 纯函数，不测 `ChatModel.runModel` 组装（connectorTools/connectorInstructions/restoredContext）与实际 `performCall` 拒绝路径；因此 F-1/F-2 未被现有测试拦截。
- `ModelUsesTests`：新增本地提供商移除与旧 apple/downloaded 迁移断言（legacy raw 回写 none、local 组消失、ProviderRef 无 local、senses/offered 清理）；原 `testSensesOffersOnlyLocalModels`/`testLocalIsAlwaysListedFirst` 删除。**局限**：未覆盖 `senses.model == "off"` 保留、History Backtape/Apple 内部可用性、Go Voice live 切换边界。
- `VoiceGoSelectionTests`：覆盖 Go pick 持久化、route off、current go、Chat 不变、picker 列全部 Go 模型、ChatGPT active 覆盖、live 账户开启时选 Go 关闭账户、切 live/ChatGPT voice 清 Go、再次选 Go、仅 Go pick 可 dictation、旧自动路由迁移。**局限**：未覆盖 `VoiceModel.canTalkLive`/`openLiveVoice` 入口（F-3 漏检）；未覆盖 `VoiceView.liveModel` 显示与保存 key 自动切换 live 的 Go 残留（F-6）。
- `SigningProfileTests`：覆盖 7 天/年费/企业/incomplete profile、envelope 解包、installedProfile 路径+modificationDate 缓存刷新；对保留的 SelfSigner 运行时解析有效。注意 `testInstalledProfileReusesTheSameFileUntilItsPathOrModificationDateChanges` 依赖文件 mtime，若文件系统时间精度/时区异常可能不稳（本地 macOS 应正常）。
- 删除 `SigningPageTests`/`RenewSignInTests` 后，签名页 UI 行为不再有测试；`AppModelTests` 保留 2 个仅测兼容类型的旧测试（名称仍如 Signing page）易误导。

### 6.2 静态检查结果
- `python tools/l10n/check_zh.py`：通过（8 catalogs / 3459 keys / 0 gap / 0 unresolved）。
- 全量 `*.xcstrings`(8)/`*.json`(10)/XML 资源(3) 解析：0 失败。
- `git diff --check`：通过。
- 删除符号悬空引用扫描：0（仅 `UpdateStep`/`ExpiryWarning` 兼容项在 AppModelTests 中被有意使用）。
- 未发现明显编译风险的新删枚举引用（ProviderRef/ModelPick/ModelUse/QuickFixes/DetailsRoute/SetupItem/StartStyle/SetupStep 均已同步；`WelcomeLocalModels` 仅删除不再引用）。但 Swift 实际类型检查仍以 lead 的 0.2.3-alpha build 4 为准；本轮无编译器输出。

### 6.3 仍需 lead 补充的证据（本审计不替代）
1. 0.2.3-alpha build 4 的 xcodebuild/构建日志、IPA 字节数与 SHA-256、`dist/BUILD-INFO-0.2.3-alpha.json`。
2. XCTest / Simulator / 真机（至少模式切换、@标签、打开微信、语音、Go Voice、移除签名入口/本地提供商迁移的实机验证记录）；本审计只做静态审计，未运行测试。
3. GitHub/Gitee `v0.2.3-alpha` release、在线更新 live 验证证据。
4. 修复 F-1/F-2/F-3 后的复审 diff 与回归证据。

## 7. 修复清单（按优先级）

- [ ] P1 F-1：`ChatModel.runModel` 在 `museActive` 时禁用 ConnectorTools 注入（tools + instructions）；补 Muse 最终工具集测试。
- [ ] P1 F-2：语音/FastVoiceActions/Talk 入口统一门控 `app.modes.active != .muse`（或 Muse 下禁用 Talk），并补测试。
- [ ] P1 F-3：`VoiceModel.canTalkLive` 或 `openLiveVoice`/`takeEntry` 放行 `VoiceDirect.canDictate`，确认 Go Voice 走 dictation + spoken reply；补入口测试。
- [ ] P2 F-4：Muse 下跳过 ChatContinuation/restoredContext 的 Poki 会话注入（或按本轮模式清理）；固化本轮模式到 PreparedSend/loop 以消除共享 active 竞态；明确纯标签消息行为；评估 `requestsSandbox` 宽泛关键词。
- [ ] P2 F-5：迁移保留 `senses.model == "off"`；补 History 内部回归测试。
- [ ] P2 F-6：Go Voice 下 VoiceView 文案/路由文案显示；统一所有 live 切换路径清理 Go pick。
- [ ] P2：清理剩余签名/本地模型死本地化 key（先与 SelfSigner 动态错误字符串白名单核对）；更新过时的 AppModelTests 名称/注释与 Implementation doc 中“仅 4 个沙箱工具”等与现状不符的表述（修复 F-1 后成立）。

## 8. 审计方法与限制

- 只读检查了 git diff/新文件、相关源码与测试，未修改任何源码或测试，未 commit/push。
- 行号基于当前工作区（基线 `dd2230a` + 未提交改动）；若 lead 修复后行号会漂移。
- 本地化“死 key”判断基于静态文本匹配，无法完全覆盖运行时动态 `LocalizedStringResource(error)` 查表；因此对 SelfSigner 动态错误文案列 P2 而非 P1，并建议人工复核。
- 结论：**三个 P1 修复并通过 build/live 验证后，可判定四项需求达成；此前不能给出无条件通过。**

## 9. 第二轮复审：build 4 证据与源码现状（2026-12-20）

### 9.1 已核对的本地产物（auditor-r4 只读复核）
- `dist/PokiMuse-0.2.3-alpha.ipa` 存在，大小 81,371,232 字节；本地 `Get-FileHash -Algorithm SHA256` 结果 `AD9838DED249F9B5BE4951792BDE8DE117BC47E7199CDC92173815FFC456EC39`，与 lead 提供值及 `dist/BUILD-INFO-0.2.3-alpha.json` 的 `sha256` 一致。
- `dist/BUILD-INFO-0.2.3-alpha.json`：name PokiMuse、version `0.2.3-alpha`、build `4`、bundle_id `io.github.stitchcc626.pokimuse`、minimum_os `18.0`、arch `arm64`、signed `false`、size_bytes 81371232、built_at `2026-12-20T04:31:24+08:00`。
- 当前 Git 仍停在 `dd2230a`（未 commit）；`dist/*` 与 `docs/releases/0.2.3-alpha.md` 为本轮新增未跟踪产物。
- lead 提供（未在本次审计中复跑）：WSL xcodebuild BUILD SUCCEEDED=1、LOG_LINES=2868、LM_SKIP=0、error:=0；verify-ipa.sh IPA_VERIFY_OK（CFBundleShortVersionString=0.2.3-alpha、CFBundleVersion=4、arm64、signature=none）；l10n 3459 keys/0 gap/0 unresolved；31 个改动/新增 Swift parse exit 0。这些证据支持“可编译、产物可校验”，不等同于行为验收。

### 9.2 源码现状核对（P1 修复未进入本轮 build 4）
- 复读当前工作区：`ChatModel.swift` 1112-1118 仍无条件注入 `ConnectorTools.mentioned/prepare`、`loop.connectorTools` 与 `connectorInstructions`（F-1 未修复）；`VoiceModel.swift` 1296-1301 的 `canTalkLive` 仍不含 `canDictate`（F-3 未修复）；`VoiceModel.swift`/`FastVoiceActions.swift`/`AppModel.swift` 仍无 `ModeController`/`museActive` 读取（F-2 未修复）。
- 文件时间戳：ChatModel.swift 2026-12-20 04:03:57、PokiApp.swift 04:04:01、VoiceModel.swift/FastVoiceActions.swift 2026-12-19 13:35:39、AppModel.swift 2026-12-19 10:34:41；均早于 build 4 的 built_at 04:31 与本轮审计后的修复窗口，且当前 `git status` 无新增修复改动。
- 因此 build 4 是在包含 F-1/F-2/F-3 的源码上构建成功的：编译通过不消除上述 P1。请 lead 在本轮提交/Release 前先修复三项 P1（或明确将其记录为已知缺陷并调整验收结论）。

### 9.3 当前结论与待补证据
- 静态审计结论维持：**有条件通过，3 个 P1 未关闭**；build 4 成功与 IPA 校验通过已补上“编译/产物”证据，但模式隔离、语音绕过、Go Voice 入口三项行为验收仍为“未通过/未验证”。
- 待 lead 补齐：修复 F-1/F-2/F-3 后的新 build 与复审 diff；XCTest/Simulator/真机（Muse 打开微信不执行设备工具、Muse 语音、Go Voice 启动、connector 配置下 Muse 工具集）；GitHub/Gitee `v0.2.3-alpha` Release 与在线更新 live 验证；随后更新本报告“pending commit/Release/live”证据并给出最终通过/不通过结论。

## 10. 第三轮复审：P1 修复（task-21，工作区未 commit）

### 10.1 复核方式与结论
- 复核了当前工作区新增/修改源码与测试（ChatModel.swift、VoiceDirect.swift、AppModel.swift、VoiceModel.swift、FastVoiceActions.swift、PokiApp.swift、ChatView.swift、ModelUses.swift，以及新增 MuseConnectorIsolationTests.swift、VoiceModeGateTests.swift、ModeRoutingTests.swift 扩充）。
- 结论：**F-1 / F-2 / F-3 的修复在源码层已到位，未发现新的 P0/P1；P1 状态更新为“已修复（待新 build + XCTest/真机验证）”**。两处新发现 P2 见 10.3。此前 build 4（built_at 04:31）早于本批修复，不能作为修复后行为的验证；需等待 lead 重建后的新 IPA/hash 与测试/实机结果。

### 10.2 P1 逐项确认
- **F-1（connector 隔离）已修复**：`ChatTurnConnectors.resolve`（`ChatModel.swift:43-66`）在 `museActive` 时直接返回 `tools: [], instructions: nil`，不调用 `mentioned/prepare/tools/connectedNames`；`runModel`（`:1185-1201`）把 `connectors.tools` 写入 `loop.connectorTools`（Muse 下为 `[]`，清空 shelf），并通过 `ChatTurnCarryover.instructionSections` 在 Muse 下不拼接 connector 指令。Poki 分支与 Split View 行为保持（Poki 仍 mention/prepare，Split View 不声明 connector 工具）。`MuseConnectorIsolationTests` 用计数器断言 Muse 0 调用、最终工具恰 4 个且无 `notion__search`，Poki 保留工具/指令，Split View 保持 mention/prepare 但不声明工具；该测试在旧代码会失败（旧实现 mention/prepare/tools 均被调用且注入工具）。
- **F-2（语音手机控制绕过）已修复**：新增 `PhoneVoiceModeGate`（`VoiceDirect.swift:19-27`）仅阻止 `.muse`；`AppModel.runVoicePhoneTool/runFastVoicePhoneTool`（`AppModel.swift:453-488`）在执行 `core.tool/fastVoiceTool/openLink` 前检查 `activeMode`，实例 `phoneVoiceTool/fastPhoneVoiceTool`（`:490-496`）取 `modes.active`；`clearTap` 闭包在 Muse 下返回 `.refused(blockedNotice)`（`:551`）；`VoiceModel` 注入 `phoneActionsAllowed: { modes.active != .muse }`（`:562`），并在 `canTalk`/`canTalkLive`（`VoiceModel.swift:1291-1308`）、`start`（`:1497-1501`，置 `modeBlockedNotice`）、`runPhoneToolResult`/`runFastVoicePhoneToolResult`（`:5116-5141`）、Fast Voice toolRunner（`:5975-5989`）、openLinkHandler（`:6007-6012`）统一门控；`FastVoiceActions` 在 `prewarm`（`:1011`）、`run`（`:1089`）、`invokeTool`（`:1214`）、`executeFastPath`（`:1231`）、`performDirectAction`（`:1284`）门控，`PhoneVoiceModeGate.blockedNotice` 返回 `.failed`；`PokiApp.openLiveVoice`/`takeEntry`/`poki://voice`（`PokiApp.swift:610-614,637-641,664-668`）显示 notice，`ChatView` 新增 alert（`ChatView.swift:1791-1793`）。语音代码中剩余 `phoneTool(`/`runPhoneToolResult` 调用均经上述门控；Codex 语音工具走 `runCodexTool` → `runPhoneToolResult`，亦受控。`VoiceModeGateTests` 覆盖门三模式、FastVoiceActions false 时 tool/openLink 0 调用且 run/prewarm 拒绝、Go-only `canTalkLive/canTalk` 放行与 blocked 时 `start` 返回 nil 且写 notice、AppModel Muse 下 `phoneVoiceTool/fastPhoneVoiceTool` 拒绝且 `canTalkLive/canTalk` false。
- **F-3（Go Voice 标准入口不可达）已修复**：`VoiceModel.canTalkLive`（`VoiceModel.swift:1301-1308`）增加 `VoiceDirect.canDictate(in: storage)`；Go-only（route off、无 live key/bridge）时 `canTalkLive=true`，`openLiveVoice` 放行，`VoiceModel.start` 进入 `!subscription, key == nil, bridge == nil, !rehearsing` 分支并因 `canDictate` 走 `startDictation`（`:1550-1579` 既有逻辑）。`VoiceModeGateTests.testVoiceModelGoOnlyCanTalkLiveAndMuseBlocksStart` 覆盖 Go-only `canTalkLive/canTalk` 与 Muse 阻止；`VoiceGoSelectionTests` 仍覆盖 `canDictate`/persistence。仍未实际运行 `startDictation` 集成（需真机/模拟器）。

### 10.3 新发现 P2（不阻塞 P1 关闭，但建议尽快处理）
- **P2-A Auto 且 active=.muse 时手机语音被误挡，提示文案自相矛盾**：`PhoneVoiceModeGate.blocks(active)` 只看 `modes.active`；Auto 逐条路由到 Muse 后 `active` 保持 `.muse`（直到下一条文本路由回 Poki），此时用户用语音（`openLiveVoice`/`takeEntry`/`FastVoiceActions`）会被拒绝并提示 “Switch to Poki Automation or Auto…”——用户本来就在 Auto。需求 1 是“仅 Auto 保留自动选择（含打开微信）”，建议门控按 `preference == .muse` 判定（真正固定 Muse 才禁语音），Auto 下保留语音/或自动按 Poki 处理；同时修正 notice 文案。至少应补 Auto + active Muse 的测试。
- **P2-B Fast Voice + Go-only 仍不可达，且 Go Voice 规则与 Fast Voice 的 Execution Model 显示不一致**：`VoiceModel.canTalkLive` 在 `fastVoiceEnabled` 分支只认 `hasUsableKey`（`VoiceModel.swift:1303-1304`），`startFastVoice` 也 guard `ModelKeys.hasUsableKey(in: storage) || fastVoiceActionsFactory != nil`（`VoiceModel.swift:5922` 附近）；仅 Go Voice pick + 无 Chat key 时选 Fast Voice 无法启动，尽管 `FastVoiceActions.resolveFastModel`（`FastVoiceActions.swift:907-918`）明确优先使用 Go Voice pick。有 Chat key 时 Fast Voice 又会优先走 Go Voice pick，覆盖用户在 Fast Voice 卡片选择的 Execution Model。建议明确 Go Voice pick 是否作用于 Fast Voice：若作用则放行 `startFastVoice`/`canTalkLive`；若只属于 Standard Voice，则移除 `resolveFastModel` 的 Go Voice 优先分支，避免 UI 与路由不一致。
- **P2-C 保存 OpenAI key 自动启用 live 的边界**：`VoiceDirect.set(.openai, on: true)` 现在清 Go pick（`VoiceDirect.swift:181-186`），但 `explicit=false` 且 `selectedProvider == .openai` 时不会把 `routePreference` 从 `.off` 改回 `.direct`；若当前因 Go Voice 而处于 `.off`，添加 OpenAI key 后 Go 被清、route 仍 off，`current(.voice)` 变成 `.off`（既非 Go 也非 OpenAI live），直到用户在 Voice picker 再选一次。建议 `set(on:true)` 清 Go 时同步把 route 设为 `.direct`（或在 Go 被清且 live 开启时），并补该场景测试。
- 既有 P2（F-4 共享 `ModeController.active` 竞态、F-6 VoiceView 文案等）仍未在本次修复中处理；`ModeRoutingTests` 新增的 ChatTurn 测试与 F-4 的 restoredContext/continuation 清理已覆盖部分，但共享 active 并发与 voice 文案仍建议后续处理。

### 10.4 静态复核结果与待补证据
- 修复后重新运行 `python tools/l10n/check_zh.py`：8 catalogs / 3459 keys / 0 gap / 0 unresolved；`git diff --check` 通过。
- `VoiceModeGateTests` 中测试字符串在 PowerShell 控制台显示为乱码仅为终端编码；文件为 UTF-8，源码逻辑是 `run("打开微信")`/`open_app "微信"` 语义。
- 当前最终结论：**源码层 P1 已闭环，有条件通过；待 lead 重建后的新 build 4（含本次修复）日志与 IPA/hash、XCTest（至少 MuseConnectorIsolationTests/VoiceModeGateTests/ModeRoutingTests/VoiceGoSelectionTests）、真机/模拟器验证及 commit/Release/live 证据后，再更新为最终通过或列出失败项。**

## 11. 第四轮复审：上轮 P2 修复与最终静态结论

### 11.1 本轮 P2 逐项确认（源码已复核）
- **P2-A（Auto + active Muse 误挡手机语音）已修复**：`PhoneVoiceModeGate` 的判定改为按 preference 传入。`AppModel.runVoicePhoneTool/runFastVoicePhoneTool` 参数改为 `modePreference`（`AppModel.swift:456-457,477-478`），实例 `phoneVoiceTool/fastPhoneVoiceTool`、`clearTap`、`phoneActionsAllowed` 闭包均传 `modes.preference`（`:491,495,551,562`）；`VoiceModel` 默认闭包改用 `ModeController.shared.preference`（`VoiceModel.swift:1090`）。固定 `preference == .muse` 仍拒绝并三语提示；Auto 偏好下即使 `active` 为 Muse 也允许手机语音（Auto 的自动选择保留）。新增 `VoiceModeGateTests.testAutoPreferenceKeepsPhoneVoiceAllowedEvenWhenActiveIsMuse`（select auto → applyActive muse → notice nil；再 select muse → notice 非 nil），覆盖正确。
- **P2-B（Fast Voice 仅 Go Voice）已修复**：`VoiceModel.canTalk`/`canTalkLive` 的 `fastVoiceEnabled` 分支加入 `VoiceDirect.canDictate(in: storage)`（`VoiceModel.swift:1293-1294,1303-1304`），`startFastVoice` guard 同样加入 `VoiceDirect.canDictate(in: storage)`（`:5938`）；Go Voice pick + key 可进入 Fast Voice，`resolveFastModel` 优先 Go 的逻辑与入口一致。新增 `VoiceModeGateTests.testFastVoiceGoOnlyCanTalkLive`（Go pick、Fast Voice 开启、无 Chat key，断言 `canTalkLive == true`）。
- **P2-C（OpenAI live 路由恢复）已修复**：`VoiceDirect.set(on:true)` 在 `explicit || account == .gemini || selectedProvider == .chatgpt || routePreference(in: storage) == .off` 时设置 `.direct`，并同时清除 Go Voice pick（`VoiceDirect.swift:183-188`）；Go pick 处于 `.off` 时保存 OpenAI key 会清 Go 并把 route 恢复 `.direct`，`VoiceDirect.account` 返回 `.openai`。新增 `VoiceGoSelectionTests.testEnablingOpenAIAfterGoClearsGoAndRestoresDirectRoute` 断言 Go 清空、route `.direct`、account `.openai`。
- **迁移保留 `senses.model == "off"`** 已确认（`ModelUses.swift:279-281` 仅在 saved 值非 `"off"` 时删除）。

### 11.2 本轮静态复核
- `python tools/l10n/check_zh.py`：8 String Catalogs / 3459 keys / 0 gap / 0 unresolved（intentional untranslated: Dream）。
- `git diff --check`：通过。
- 重新核对门控调用点：生产代码中 `PhoneVoiceModeGate.blocks(...)` 调用全部传 `preference`（AppModel 的 `modePreference`/`modes.preference`、VoiceModel 默认 `ModeController.shared.preference`），无遗留按 `active` 判定的路径；AppModel 闭包捕获的是构造时创建的同一 `modes` 实例（`self.modes = modes`），与 UI/路由共享 preference。
- lead 提供（尚未在本次审计中复跑）：P1 重建已成功 errors=0，中间 IPA 81,383,620 字节、SHA-256 `a69bd46a…`；该产物早于本轮 P2 修复，将被最终 P2 重建替换。

### 11.3 最终静态结论
- **P1（F-1/F-2/F-3）与上轮 P2-A/B/C 均已在源码层关闭；本轮未发现新的 P0/P1/P2 阻断项。** 剩余为非阻断记录项：共享 `ModeController.active` 的 Auto 并发竞态（fail-closed，仅可能产生工具拒绝/任务失败，不影响隔离边界）、`VoiceView` 在 Go 下沿用 “Talk back and forth in real time” 通用文案、`Localizable.xcstrings` 残留旧签名/本地模型死 key、`AppModelTests` 两个旧签名兼容测试名称/注释过时。
- **最终判定：静态审计通过（条件：以最终 P2 重建产物 + 测试/实机证据为准）。** 待 lead 提供最终 P2 后的 IPA 字节数/SHA-256、`verify-ipa`、XCTest（至少 `VoiceModeGateTests`、`VoiceGoSelectionTests`、`MuseConnectorIsolationTests`、`ModeRoutingTests`）、真机/模拟器实测（固定 Muse 下语音/文本 “打开微信”不执行设备工具；Auto 下语音可用；Go-only Standard/Fast Voice 可启动；connector 配置下 Muse 工具仅 4 个）以及 commit/Release/live 更新证据后，将本报告最终结论更新为“通过/不通过”。

## 12. 最终交付证据核对与归档结论（task-23）

### 12.1 本轮本地复核（auditor-r4）
- `dist/PokiMuse-0.2.3-alpha.ipa`：81,381,907 字节；本地 `Get-FileHash -Algorithm SHA256` 结果 `ED1FD42730D6DE35BD4B73245B5036E8C2F304067B93CFC8C63F7477754A6920`，与 lead 提供值及 `dist/BUILD-INFO-0.2.3-alpha.json` 的 `sha256` 一致。
- `dist/BUILD-INFO-0.2.3-alpha.json`：PokiMuse / 0.2.3-alpha / build 4 / io.github.stitchcc626.pokimuse / arm64 / minimum_os 18.0 / signed false / size_bytes 81381907 / launcher real / codex_voice fallback / built_at `2026-12-20T05:02:15+08:00`。
- Git：HEAD = `595448c7803e5c69c98358f579684d09ad5296fa`（`feat(pokimuse): enforce strict mode isolation, remove signing/local providers, support Go voice`）；`v0.2.3-alpha` tag 指向同一 commit；工作区无未提交源码改动（仅本审计报告为未跟踪审计产物）。
- 复核时再次运行 `python tools/l10n/check_zh.py`：8 String Catalogs / 3459 keys / 0 gap / 0 unresolved；`git diff --check` 通过。
- 未在本次审计中复跑：xcodebuild、verify-ipa、GitHub/Gitee 网络请求与 live 更新脚本；以下 12.2 的构建/Release/live 数字为 lead 提供，已与本地 IPA/BUILD-INFO/commit/tag 交叉核对一致。

### 12.2 lead 提供的最终证据（归档）
1. **最终 P2 重建（0.2.3-alpha build 4，含全部 P1+P2）**：WSL `xcodebuild BUILD_SUCCEEDED=1`、LOG_LINES=1189、LM_SKIP=0、errors=0（此前 P1 重建的 errors=0 与中间 IPA 81,383,620 / `a69bd46a…` 已被本次最终产物替换）。IPA = `dist/PokiMuse-0.2.3-alpha.ipa`，81,381,907 B，SHA-256 `ed1fd42730d6de35bd4b73245b5036e8c2f304067b93cfc8c63f7477754a6920`；`verify-ipa.sh` → IPA_VERIFY_OK（CFBundleShortVersionString=0.2.3-alpha、CFBundleVersion=4、CFBundleIdentifier=io.github.stitchcc626.pokimuse、MinimumOSVersion=18.0、arm64、signature=none）。
2. **Git**：commit `595448c7803e5c69c98358f579684d09ad5296fa`，tag `v0.2.3-alpha` 同 commit；GitHub/Gitee 的 `refs/heads/pokimuse` 与 `refs/tags/v0.2.3-alpha` 均为 `595448c`。
3. **Release**：GitHub release id 489448397（tag v0.2.3-alpha，prerelease=true），资产 `BUILD-INFO.json`（528 B，asset id 907708692）与 `PokiMuse-0.2.3-alpha.ipa`（81,381,907 B，asset id 907706655）；Gitee release id 1481612（tag v0.2.3-alpha，prerelease=true）同名资产；两端 IPA HEAD 200。
4. **Live 更新链路**（同一 WSL 编译最终源码后运行）：`verify-updates-live` → SOURCE=gitee、COUNT=3、LATEST_TAG=v0.2.3-alpha、VERSION=0.2.3-alpha、PRERELEASE=true、IPA_URL_ALLOWED=true、BUILD_INFO build=4 size=81381907 sha=ed1fd427…6920；INSTALLED=0.2.2-alpha(3) → RELATION=updateAvailable、SUMMARY=发现新版本、HAS_UPDATE=true；AFTER_INSTALL=0.2.3-alpha(4) → RELATION=upToDate、SUMMARY=已是最新版本；`UPDATE_LIVE_OK`(exit0)。`verify-updates-model-live` → SOURCE=gitee、LATEST=v0.2.3-alpha、BUILD_INFOS=[0.2.3-alpha build 4]、ERRORS=0；0.2.2-alpha(3) → updateAvailable/HAS_UPDATE=true（`MODEL_UPDATE_OK`）；0.2.3-alpha(4) → upToDate/HAS_UPDATE=false（`MODEL_STATE_OK`）。

### 12.3 最终结论
- **P0 = 0，P1 = 0。** 静态代码/项目审计通过：需求 1（Muse 严格仅 iSH 沙箱、Poki 仅自动化、Auto 逐条路由与 @ 标签）、需求 2（移除安装与签名入口/页面/路由/提示/Setup，保留 SelfSigner 内部运行时）、需求 3（移除本地模型提供商，迁移与 History 内部保留）、需求 4（OpenCode Go 语音接入；实际为听写+Go 文本+iOS 朗读回退，非 Realtime 端点）均有源码、测试与构建/产物/在线更新证据支撑；F-1/F-2/F-3 与上轮 P2-A/B/C 已闭环。
- **最终判定：通过（附验证边界）**。验证边界：无 iOS Simulator/真机，XCTest/PokiUITests 未实跑（`VoiceModeGateTests`、`VoiceGoSelectionTests`、`MuseConnectorIsolationTests`、`ModeRoutingTests`、`MuseSandboxToolsTests`、`ModelUsesTests` 仅 parse 并随 App build 编译，未执行）；iSH、语音、UI 未实机点按。因此结论是“静态审计 + 构建/产物/Release/在线更新验证通过，运行时行为测试未执行”。

### 12.4 残余 P2 记录项（非阻断，后续跟进）
1. 共享 `ModeController.active` 的 Auto 并发/运行中切换竞态：loop 与实时 `museActive` 可能短暂不一致，表现为工具被 refuse 或任务中断（fail-closed，不影响隔离边界）；建议把本轮模式固化到 PreparedSend/loop。
2. `VoiceView` 在 Go Voice 选择下仍沿用 Standard Voice 的 “Talk back and forth in real time” 通用卡片文案；实际为听写+文本+朗读，`VoiceModel.route` 的准确文案未见 UI 使用；建议按 Go pick 调整文案。
3. `Localizable.xcstrings` 仍保留旧签名/本地模型相关死 key（本轮已删 31 个且 0 引用，但 catalog 仍有旧签名/本地模型文案；需与 `SelfSigner.localizedErrorText` 动态错误文案白名单核对后再清）。
4. `AppModelTests` 两个兼容测试 `testExpiryWarningOnlyInTheLastTwoDays` / `testSigningPageOffersTheWayToTheUpdate` 名称与注释仍称 Signing page（仅测保留的 `ExpiryWarning`/`UpdateStep` 兼容类型）；建议更名或标注兼容测试。
5. 交付文档占位符：提交的 `docs/releases/0.2.3-alpha.md:38` 仍为 “独立代码/项目审计：PENDING_AUDIT。”，`docs/merge/IMPLEMENTATION-0.2.3-alpha.md:65` 仍为 `PENDING_AUDIT_VERDICT`；本审计只写本报告，请 lead 在后续文档提交中回填最终结论（P0=0/P1=0，本报告第 12 节）。
6. 测试与实机覆盖限制：XCTest/PokiUITests 未运行、iSH/语音/UI 未实机；建议后续在 Simulator/真机补跑上述测试并记录。

- **归档**：本报告为 0.2.3-alpha build 4（commit `595448c`）最终独立审计记录；task-20/task-23 关闭。




