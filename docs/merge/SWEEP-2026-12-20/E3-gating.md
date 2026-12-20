# e3-gating 审查报告

- 仓库：D:/workspaces/deepseekworkspace/pokimuse（分支 pokimuse，基线 HEAD cefe12c，0.3.2-alpha）
- 范围：native/ios-app/Poki/Modes（ModeController、ModeRouting、MuseSandboxTools、MuseSandboxRuntime、状态条/执行链/时间线）、Chat/Harness、Chat/ChatModel 的模式门控与工具装配、Chat/PiLoop 的工具合并
- 方法：只读静态审查（read/grep/glob 与 git 只读命令）。未运行 xcodebuild/XCTest，未在真机或模拟器验证；行号基于当前 HEAD 工作区。

## 结论摘要

| 级别 | 数量 |
| --- | --- |
| P0 | 0 |
| P1 | 4 |
| P2 | 5 |

模式隔离的主干在静态上成立：`Harness.toolSpecs(museOnly:)` 只返回沙箱工具（Harness.swift:446），`performCall` 在 `museActive` 时拒绝其余工具（ChatModel.swift:2077-2080），connector 在 Muse 下不提及、不准备、不声明（ChatModel.swift:52-66），Muse 指令不含手机工具（Harness.swift:382-386）。但边界仍不完整：Split View 规划绕开 performCall 直接操作手机（E3-F1）；Stop 通过共享会话取消无关任务（E3-F2）；Auto 关键词包含产品名本身（E3-F3）；语音门控按 preference 而非 active（E3-F8）。此外共享 `active` 与单例 runtime 存在竞态和时间线簿记缺陷（E3-F4/F6/F7）。

## 发现清单

### E3-F1 Muse 模式下 Split View 规划会直接操作手机
- 严重级别：P1
- 位置：native/ios-app/Poki/Chat/ChatModel.swift:962-963, 1047-1071, 1078-1104, 1403-1436；native/ios-app/Poki/Chat/ChatView.swift:266-270, 2346-2356；native/ios-app/Poki/App/AppModel.swift:431-433, 2939-2966
- 证据：
  - `namedApps` 只判断 `chooseWorkspace && kind == .poki && app.canPlanSplitView`，没有 `!museActive`（ChatModel.swift:962-963）。
  - 组合器每次发送都走带附件的 `send`：`chat.send(text, attachments: attachments, replyingTo: reply)`（ChatView.swift:266-270；submit 在 2346-2356），该重载固定 `chooseWorkspace: true`（ChatModel.swift:695）。
  - pi 分支在 `runModel` 之前无条件执行分屏规划：`if !prepared.inSplitView, prepared.namedApps.count >= 2 { ... chooseSplitView(...) }`（ChatModel.swift:1047-1051），选到 `.split` 后调用 `openSplitViewPair`（1078-1080）。
  - `openSplitViewPair` 直接调用 `app.runTool("do"/"look", ...)`（ChatModel.swift:1433-1435、1456），而 `AppModel.runTool` 最终走 `core.callTool`（AppModel.swift:2939-2966），完全不经过 `ChatModel.performCall` 的 `museActive` 分支（ChatModel.swift:2036-2080）。
  - 同一路径还会 `app.prepareForTask()` 与 `app.chatTaskBegan(splitViewSession:)`（ChatModel.swift:1565-1566），并写入 `usesSplitView = true`、`splitViewSession`、`expectedSplitViewApps`（1055-1059）。
- 根因：模式边界只做在工具声明（museOnly）和 performCall 上；分屏规划是 ChatModel 内部一条独立的手机通道，既不查 `museActive`，也不经过 performCall。
- 影响面：在支持 Split View 的设备（`PKInProcess.canUseDuoSplitView()`，Duo）且自动化已开启时，Muse 模式（固定 Muse 或 Auto 路由到 Muse）下只要消息出现 2 个已知应用名，就会先做一次分屏规划模型调用；若判为 SPLIT，会真实启动并读取两个应用、操作手机。随后本轮因 `usesSplitView` 生效，Muse 工具在 performCall 的 split-view 分支被拒（ChatModel.swift:2031-2033），任务必然半途失败。直接违反 ModeModels.swift:45-49 与 Harness.swift:382-386 的“Muse 绝不打开或操作 iPhone 应用”。
- 修复方案：把本轮模式固化进 `PreparedSend`（见 E3-F4）；在 `namedApps` 与分屏块前加 `!museActive`（推荐直接在最外层跳过）；`performCall` 中把 Muse 判定放到 split-view 分支之前；在 `AppModel.runTool` 或 LiveCore 增加单一模式闸口。
- 验证方式：抽出纯谓词（如 `shouldPlanSplitView(museActive:chooseWorkspace:kind:canPlanSplitView:namedApps:)`）加单元测试：Muse + 两个应用名不规划，Poki 规划。Duo 真机手测：Muse 下发送“open Photos and Notes side by side”，断言不启动应用、不出现 Split View 等待提示。

### E3-F2 Stop 会取消共享 muse-mode 会话并终结无关的运行卡片
- 严重级别：P1
- 位置：native/ios-app/Poki/Chat/ChatModel.swift:1817-1830；native/ios-app/Poki/Linux/LinuxSandbox.swift:604-606, 675-687, 714-727；native/ios-app/Poki/Modes/MuseLinuxSandboxView.swift:302-333；native/ios-app/Poki/Modes/MuseSandboxRuntime.swift:206-211, 235-243
- 证据：
  - `stop()` 无条件执行 `Task { await LinuxSandbox.shared.cancel(session: MuseSandboxTools.workspaceSession) }` 与 `MuseSandboxRuntime.shared.resetForStop()`（ChatModel.swift:1824-1826），且 `stop` 对所有运行中的聊天任务生效，包括从未用过沙箱的 Poki 任务（1821 只有 `guard running`）。
  - `cancel(session:)` 会杀掉该会话所有在途命令的进程组（LinuxSandbox.swift:718-727），并递增 `cancelEpoch`，让该会话里尚未 spawn 的命令在 prepare 之后直接放弃（604-606）。
  - 任务取消时，`executeAttempt` 的 onCancel 也会对同一 session 调 `cancel(session:)`（LinuxSandbox.swift:675-687），所以即使删掉 ChatModel 那行，根因仍在。
  - 终端手动命令使用的正是同一个 session：`MuseLinuxSandboxView(sessionID: MuseSandboxTools.workspaceSession)`（MuseModeView.swift:13），`LinuxSandbox.shared.run(session: sessionID, ..., timeout: 180)`（MuseLinuxSandboxView.swift:312-315）。
  - `resetForStop()` 把所有 `endedAt == nil` 的时间线项都盖章结束（MuseSandboxRuntime.swift:240-242），包括手动命令卡；之后手动命令自己的 `finishCommand(token:)` 因 `endedAt != nil` 直接返回（206-211），时长/状态永久错误。
  - 多个 ChatModel（Duo companion、AskPoki、后台、handoff）共享同一 `workspaceSession`（MuseSandboxTools.swift:18），一个对话的 Stop 会杀另一个对话的沙箱命令。
- 根因：Muse 终端、所有聊天对话共用一个 Linux 会话和一份 runtime；取消 API 按 session 粒度（`cancel(session:)`）而不是按命令/任务归属。
- 影响面：用户在终端里跑的长命令（构建、apk add、写文件）会被任意一次聊天 Stop 或任务取消 SIGKILL，在途写入可能丢失；时间线卡片在 Stop 时被冻结为错误时长/成功状态；终端的 `manualRunning` 要等被杀进程返回才复位。
- 修复方案：按 command id/owner 取消（LinuxSandbox 已按 commandID 记录 inflight），或让每个 ChatModel 与终端使用独立 session；`resetForStop` 只终结本轮 turnToken 的卡片；从未跑过 Muse 工具的任务不触碰沙箱。
- 验证方式：LinuxSandbox 层并发测试：同一 session 两个 run，取消其中一个的 owner，断言另一个正常完成；runtime 测试：startThinking + startManualCommand + resetForStop，断言手动卡未被终结。

### E3-F3 Auto 路由把含 "poki"/"var" 的普通消息判成沙箱
- 严重级别：P1
- 位置：native/ios-app/Poki/Modes/ModeModels.swift:128-138（`requestsSandbox`），121-124（resolve 顺序）
- 证据：
  - `requestsSandbox` 的关键词表包含“沙箱、终端、命令、指令、文件、档案、脚本、编译、目录”等，正则还包含 `linux|shell|python|git|workspace|var|poki`：`(?i)(?<![a-z0-9_])(?:linux|shell|python|git|workspace|var|poki)(?![a-z0-9_])`（ModeModels.swift:131-134）。
  - Auto 在 QuickRequest 之后、active 回退之前调用它（ModeModels.swift:118-124），因此正文里只要出现独立单词 `poki`（产品名）或 `var` 就路由到 Muse。
  - 现有测试 ModeRoutingTests.swift:96-119 把“poki 沙箱”“ls /var/log”等列为 Muse 关键词，但没有覆盖“poki 打开设置”“what is var”这类反例。
- 根因：为了匹配 `/var/poki/...` 路径而加入的词 `var`、`poki` 被当成了任意上下文的关键词；`poki` 还是产品名，语义与路由方向相反。
- 影响面：仅 Auto（默认偏好是 poki，ModeController.swift:52）。Auto 下“poki 帮我打开微信”“what is var in Swift”“把文件发给张三”“整理目录”等都会进入 Muse；Muse 不声明 do/look/open_app，模型只能说明无法打开应用，用户丢掉这一轮。任务进行中的追问/回答只要含“文件、目录、命令、脚本”也会被切到 Muse。
- 修复方案：删除 `poki` 与裸 `var`，改为显式匹配 `/var/poki` 路径（或只在正文含 `/var/` 时启用）；收窄“文件/目录/命令”等歧义词，或要求与“沙箱/终端/Linux”共现；补反例测试。
- 验证方式：`ModeRouting.resolve(preference: .auto, active: .poki, text: "poki 打开设置").mode == .poki`；`text: "what is var"` 同样为 `.poki`；`"在沙箱里 ls"` 仍为 `.muse`。

### E3-F4 “本轮模式”未固化，共享 active 在运行中被改写或切换
- 严重级别：P2
- 位置：native/ios-app/Poki/Chat/ChatModel.swift:403, 849-852, 1104-1106, 1143, 1176-1206, 1508-1515, 1880-1888, 2036-2080；native/ios-app/Poki/Modes/ModeController.swift:144-160, 173-179, 286-296；native/ios-app/Poki/Modes/ModeQuickSwitch.swift:22-38；native/ios-app/Poki/Chat/HomeView.swift:362-374；native/ios-app/Poki/Modes/PokimuseModeCenterView.swift:14
- 证据：
  - `museActive` 是实时计算属性 `app.modes.active == .muse`（ChatModel.swift:403）。
  - `prepareSend` 先路由并在 Auto 时改写全局 active（ChatModel.swift:849-852），但 `PreparedSend` 不携带模式（732-752）。
  - 执行阶段再次读取 museActive 决定 instructions、connector、时间线和模型 loop（ChatModel.swift:1176-1206、1508-1515）。
  - direct 引擎每一轮都按实时 museActive 重新声明工具（ChatModel.swift:1880-1888）并执行任何已声明工具（1913-1918）；performCall 也按实时值门控（2036-2080）。
  - `ModeController.select` 与 `applyActive` 可随时改 active（ModeController.swift:144-160、173-179）；异步 Auto 决策返回时 `finishAutoDecision` 直接 `active = decision.mode`（286-296），不会让更新的单轮路由失效。
  - 模式菜单在任务运行时仍可用：ModeQuickSwitch 的按钮没有 running 判断（ModeQuickSwitch.swift:26-27；ChatView.swift:1792），Home 菜单（HomeView.swift:362-374）与模式中心（PokimuseModeCenterView.swift:14）同理。
- 具体序列：
  1. Auto、active=muse、Auto 决策在途（start()、select(.auto) 或重试）。用户发送“打开微信”：路由到 poki 并 applyActive(.poki)。决策随后返回 muse，`finishAutoDecision` 把 active 改回 muse；`runModel` 于是用 Muse 指令/Muse 工具执行一条本应走 Poki 的消息。反向（路由到 Muse 却按 Poki 执行）同样可能。
  2. 一轮执行中用户点选模式，active 翻转：同一轮的 performCall 中途改变门控（Muse 工具被拒，或 direct 引擎在 Muse 轮次里重新声明并执行手机工具）。
- 根因：模式是全局可变状态，且“本轮模式”没有被捕获进 PreparedSend/PiLoop；各处按实时值读取。
- 影响面：单轮的工具集与指令不一致、任务半途失败；direct 引擎（`-chatEngine direct`）可从 Muse 扩大到完整手机工具目录；Auto 决策可静默覆盖 @ 标签路由。
- 修复方案：在 `prepareSend` 捕获 `let turnMode = modeRoute.mode` 并存入 `PreparedSend` 与 `PiLoop`（如 `mode` 属性），所有单轮门控只用它；`applyActive` 递增 autoGeneration 或 `finishAutoDecision` 发现路由已更新则放弃；模式切换时停止或重建运行中的任务。
- 验证方式：ModeController 单测，延迟的 `modelAsk`：select(.auto) → applyActive(.muse) → 决策返回 poki，断言 active 仍为 muse（期望行为）。ChatModel 层断言 prepared 之后 active 改变不影响本轮已声明的工具。

### E3-F5 纯路由标签生成空正文后，模型被告知“已发送图片”
- 严重级别：P2
- 位置：native/ios-app/Poki/Chat/ChatModel.swift:10-14, 1203；native/ios-app/Poki/Modes/ModeModels.swift:87-100；native/ios-app/PokiTests/ModeRoutingTests.swift:229-236
- 证据：`ChatTurnText.loopPrompt(for: prepared.message, picturesOnly: Self.picturesOnly)` 在正文为空时返回 `(The owner sent the attached pictures without a message.)`（ChatModel.swift:1203、12-14）。而纯路由标签（`@沙箱执行`、`@poki执行`）经 `ModeRouting.parse` 后正文恰好为空（ModeModels.swift:90-99），发送本身因原始文本非空而通过（ChatModel.swift:763）。现有测试把这一行为写成了断言（ModeRoutingTests.swift:235-236）。
- 根因：空正文只被当成“只有图片”的情况，没有区分“标签被剥离”与“真的没有文字也没有图片”。
- 影响面：Muse、Auto 以及固定模式下带反向标签的消息；模型会以为收到了图片，可能描述图片、追问图片或误解任务。
- 修复方案：给 `loopPrompt` 增加 `hasImages`；无图片时用中性提示（如“The owner sent only a mode tag; ask what they want”），或固定模式下保留原标签文本并说明标签被忽略。
- 验证方式：单测 `ChatTurnText.loopPrompt(for: "", picturesOnly: ..., hasImages: false)` 不等于图片句；有图片时仍返回图片句。

### E3-F6 MuseSandboxRuntime 单例无会话归属，跨对话 activity/timeline 串台
- 严重级别：P2
- 位置：native/ios-app/Poki/Modes/MuseSandboxRuntime.swift:124-145, 173-211；native/ios-app/Poki/Chat/ChatModel.swift:1206-1245, 2042-2054；native/ios-app/Poki/Modes/MuseSandboxStatusBar.swift:172, 339-350
- 证据：
  - runtime 只有一个 `activity` 槽（MuseSandboxRuntime.swift:139-141），每次 `startActivity` 无条件覆盖（174-190）。
  - `finishActivity` 只用 token 防止“旧任务清掉新任务”（194-202），但旧任务的标题早已被挤掉；`timeline` 也是全局一份（145）。
  - ChatModel.performCall 使用 `.shared`（ChatModel.swift:2042-2045），状态条在每个 Muse 对话里渲染同一份 timeline（MuseSandboxStatusBar.swift:172、211-213、343-350）。
- 根因：Muse 运行时是进程级单例，没有按对话/运行 ID 分区；UI 与工具状态共享。
- 影响面：两个并发 Muse 运行（Duo companion、AskPoki、handoff、后台任务）或聊天+终端同时使用时，会看到彼此的工具标题、耗时和命令卡；显示内容取决于谁最后开始/结束。`MuseSandboxStatusPresenter.summary` 优先 runtime.activity（MuseSandboxStatusBar.swift:34-43），ChatModel 自己的 `museToolTitle` 被遮蔽。
- 修复方案：按 `runSession`/对话 ID 分区 activity 与 timeline（字典），或每个 ChatModel 持有一个 runtime 实例；状态条只读本对话的切片。
- 验证方式：runtime 单测，两个 startActivity token，结束第一个后断言第二个仍是 activity；两个 ChatModel 的 timeline 不互相包含。

### E3-F7 思考卡片可能永远“运行中”；清空终端会中途禁用思考并制造重复分组
- 严重级别：P2
- 位置：native/ios-app/Poki/Modes/MuseSandboxRuntime.swift:215-226, 249-259, 264-280, 328-336；native/ios-app/Poki/Modes/MuseSandboxExecutionChain.swift:31-55；native/ios-app/Poki/Modes/MuseSandboxExecutionChainView.swift:139-142；native/ios-app/Poki/Modes/MuseLinuxSandboxView.swift:302-333
- 证据：
  - `startThinking` 只在“最后一个时间线项恰是运行中的思考卡”时才结束它（MuseSandboxRuntime.swift:251-255）；`endThinking` 同样只看最后一项（285-289）；`appendThinking` 只在最后一项是同 token 的运行卡时合并（266-271）。
  - 命令卡可以插在思考卡开始与结束之间：终端手动命令 `startManualCommand` 写同一份 timeline（MuseSandboxRuntime.swift:215-226；MuseLinuxSandboxView 在聊天继续运行时也可执行），或另一个对话的工具卡。之后 `endThinking(token)` 不再命中，思考卡永久 `isRunning`；执行链分组因此一直显示转圈（MuseSandboxExecutionChain.swift:25）。
  - `clearTerminal(includingTimeline: true)` 在运行中途把 `thinkingRunToken`/`currentTurnToken` 置 nil（MuseSandboxRuntime.swift:329-336）：此后本轮所有 thinking delta 被 token guard 丢弃（264），后续命令卡各自用自己的 token 当 turnToken（180-188），分组被拆碎。
  - `MuseSandboxChainGrouper.groups` 只合并相邻的同 turnToken 项（MuseSandboxExecutionChain.swift:35-54）。被手动命令（startManualCommand 不传 currentTurnToken）插开后，同一轮变成两个不相邻但 id 相同的 group；`ForEach(groups)`（MuseSandboxExecutionChainView.swift:139-142）出现重复 ID（SwiftUI 未定义行为），展开状态按 turnToken 存储又会让两组联动（MuseSandboxExecutionChain.swift:310-321）。
- 根因：时间线簿记依赖“最后一项”而不是按 token 查找；运行 token 被清空操作重置；分组身份只靠 turnToken。
- 影响面：永久运行的假状态、错误时长、展开状态错乱、SwiftUI 身份警告；多对话/终端并发时更常见。
- 修复方案：按 token 在 timeline 中查找运行中的卡（而不是只看最后一项）；运行中不要重置 token（或先结束本轮）；分组用全局 turnToken（按首次出现排序）或给 group id 加出现序号；手动命令携带当前 turnToken 或独立 scope。
- 验证方式：单测 (a) startThinking → startManualCommand → endThinking，断言没有 running 的 thinking 项；(b) groups([X,X,Y,X]) 无重复 id 或正确合并。

### E3-F8 语音门控按 preference，Auto 且 active=Muse 时仍可操作手机
- 严重级别：P2（产品口径待确认）
- 位置：native/ios-app/Poki/Voice/VoiceDirect.swift:17-29；native/ios-app/Poki/App/AppModel.swift:454-496, 551, 562；native/ios-app/Poki/Voice/VoiceModel.swift:1090；native/ios-app/PokiTests/VoiceModeGateTests.swift:15-18
- 证据：`PhoneVoiceModeGate.blocks(_ mode:)` 只阻挡 `.muse`（VoiceDirect.swift:22），生产调用全部传 `modes.preference`（AppModel.swift:491、495、551、562），不是 `active`。Auto 下 preference 恒为 `.auto`，即使某条消息已路由到 Muse、`active == .muse`（状态条显示 Muse、聊天工具目录为 Muse-only），语音仍通过 `core.tool`/`core.fastVoiceTool` 执行手机动作。VoiceDirect.swift:19-20 的注释与 VoiceModeGateTests.swift:17 的断言把这一点固化为有意设计；AUDIT-MODE-CLEANUP 的 P2-A 也明确把门控从 active 改成了 preference。
- 根因：语音不是一条“消息”，没有走 ModeRouting；产品选择让 Auto 始终保留手机语音，但 UI 与文案仍宣称 Muse 严格隔离。
- 影响面：Auto + Muse-active 时，用户可语音打开应用/操作手机，与 ModeModels.swift:45-54 “绝不打开或操作 iPhone 应用”“两种模式严格互斥”的对外表述冲突；从固定 Muse 切到 Auto 会立刻恢复语音能力。
- 修复方案：先定产品规则。若严格互斥：按 `active`（或 `preference == .muse || active == .muse`）门控并更新提示文案；若 Auto 故意允许语音：在 UI 和文档中说明，并避免把 active=Muse 的界面描述成“严格 Muse 隔离”。
- 验证方式：单测：ModeController 选 auto 后 `applyActive(.muse)`，断言 `phoneVoiceTool` 被拒绝（当前被允许）。

### E3-F9 skill 安装的目录分支未解析最终 SKILL.md 的符号链接（文件根边界）
- 严重级别：P2
- 位置：native/ios-app/Poki/Modes/MuseSandboxTools.swift:565-609（重点 596-606、610-619）
- 证据：`workspaceSource` 先把 `resolved`（目录或文件本身）与工作区根做 `resolvingSymlinksInPath` 比较（582-588）。非目录分支的 `resolved` 就是最终文件；目录分支却执行 `fileURL = resolved.appendingPathComponent("SKILL.md")`（601），随后 `attributesOfItem` 与 `Data(contentsOf:)`（611-615）会跟随该 SKILL.md 自身的符号链接，不再做根检查。
- 根因：边界检查对象与真正读取的对象在目录分支不一致。
- 影响面：`skill_install` 文档承诺“path 必须留在 /var/poki/workspace”，但沙箱进程可以先放一个 `dir/SKILL.md -> /var/poki/app/...` 的符号链接，把应用容器里的文件读进共享技能库，并在后续会话注入提示。沙箱本身已有广泛读权限，所以这是契约/边界缺口而非提权，但它把宿主任意文本变成了持久指令。
- 修复方案：对最终 `fileURL` 再次 `resolvingSymlinksInPath` 并复查工作区前缀；以 `O_NOFOLLOW` 打开。
- 验证方式：单测在 workspace 内建目录与指向 workspace 外的 SKILL.md 符号链接，断言 skill_install 拒绝。


## 可优化点（非 bug）

- O1 已退役的 Muse Web 预览仍在打包：MuseWebView.swift 在生产代码中没有引用（grep `MuseWebView` 只命中自身；MuseScheme/MuseAssetResponder 也只被它和测试使用），但 Modes/MuseStatic 共 46 个文件、2,515,927 字节仍在 App 包内（project-base.yml:37-38 整目录作为 sources），PokiTests/PokimuseModesTests.swift:305-335 还在断言它们可解析。`ModeController.remoteWebURL`/`bridgeConfigJSON` 现在也只有测试在用（ModeController.swift:79-127）。删除 MuseWebView、MuseAssets、MuseStatic 及对应测试可省约 2.5MB 并去掉死代码。
- O2 执行链展开状态无上限增长：每次模型运行都会生成新 turnToken，“全部展开”为每组写一条 UserDefaults（MuseSandboxExecutionChain.swift:317-334），字典永不清理；`isExpanded` 每查一个 token 都重新解码整个字典（290-313，经 expandedTokens 337-339 在每次渲染中逐 token 调用）。建议按当前 session/timeline 清理旧 token，并缓存解码结果。
- O3 执行链不跟随流式输出滚动：onChange 只看 `items.last?.id`（MuseSandboxExecutionChainView.swift:90-93；MuseSandboxTimelineView.swift:162-165），而输出是追加到已有 item 的文本，id 不变；长命令运行时即使 autoScroll 为 true 也不再滚到底。可改为观察最后一项的 output 长度或行数。
- O4 4MB 的 guest 文件写入被塞进单条 shell 命令：`maxTextFileBytes` 为 4MB（MuseSandboxTools.swift:36、363-365），`writeGuestTextFile` 把整段内容的 base64（约 5.3MB）拼进一次 `/bin/sh -c`（716-724）。Linux 的 ARG_MAX 通常约 2MB，较大的 guest 路径写入可能以 E2BIG 失败，而同样内容写 host bucket 正常。建议分块经 stdin 或临时文件传输；需实机确认。
- O5 终端没有停止按钮：手动命令最多跑 180 秒（MuseLinuxSandboxView.swift:312-315），期间没有取消入口；唯一的取消来自聊天 Stop，而它还会连坐（E3-F2）。建议给终端按 command id 提供 Stop。
- O6 file_read 头部元数据瑕疵：tail 截断时把末尾空行也算作一行，头部可能比实际多报一行（MuseSandboxTools.swift:964-981）；offset 超过文件总行数时会打印 “showing lines N+1-N of N”。仅影响显示。
- O7 模式选择器显示 preference 而非 active：Auto 下 ModeQuickSwitch/HomeModePicker 只高亮“自动”，具体走哪套工具只能在 active 为 Muse 时从状态条推断（ModeQuickSwitch.swift:54-57；HomeModePicker.swift:31）。建议 Auto 下显示 active。
- O8 被忽略的标签无提示：`ModeRoute.explicit` 已经算出来了（ModeModels.swift:104-126），但生产代码从未使用；固定模式里写反向标签会被静默剥掉。可用一行提示告知“该标签在当前模式被忽略”。

## 跨范围线索（交给全局审计）

- C1 手机工具缺少单一闸口：`AppModel.runTool`（AppModel.swift:2939-2966）没有任何模式判断，任何调用方（语音、MacForward、AskPoki、外部 agent、E3-F1 的 Split View 路径）都能在 Muse active 时操作手机。建议在 AppModel.runTool 或 LiveCore 做统一模式闸口，而不是依赖各调用方自觉。归属：App/gating。
- C2 工作区文件归属：SessionFileRegistry.museWorkspaceSnapshot/recordMuseWorkspaceChanges（SessionFileRegistry.swift:270-334；ChatModel.swift:2055-2070）按“调用前后的差异”把共享 muse-mode 工作区的文件记到当前对话，并把同一路径从其他对话移除。并发 Muse 运行时，A 写的文件可能被记为 B 的（不会重复归属，但归属可能错）。归属：Sandbox/session files。
- C3 沙箱到宿主的指令持久化：Muse 工具 skill_install/plugin_install/plugin_enable（MuseSandboxTools.swift:414-559）无需 owner 确认即可写共享 SkillStore/PluginCenter，而插件与技能提示随后会注入 Muse 和 Poki 的 instructions（Harness.swift:353、360；PromptSkills.swift:277、300）。需产品确认：沙箱来源的插件是否允许影响 Poki 自动化。归属：Plugins/Harness。
- C4 应用容器桶：file_read/write/edit 可读写整个 `/var/poki/app` 容器（MuseSandboxTools.swift:23-28），包括偏好、会话库、技能/插件文件（只对 rootfs/LinuxSessions 做了守卫）。指令里已声明，但这是很宽的自修改面，建议明确决策。归属：Sandbox/files。
- C5 语音门控：E3-F8 的证据在 VoiceDirect/VoiceModel/FastVoiceActions，不在我的文件范围；语音范围负责人应确认 Auto+Muse-active 是否有意允许语音。
- C6 DevicePrivilege 线程安全：MuseSandboxTools 在非 main 上下文读取 `DevicePrivilege.shared.snapshot`（specs/allowedFileRoots/各 handler），若快照不是线程安全的则是数据竞争。归属：DevicePrivilege。
- C7 运行中仍可切模式：ChatView.swift:1792 没有在 running 时禁用 ModeQuickSwitch，这是 E3-F4 的触发条件；UI 侧可考虑禁用或提示“下一条消息生效”。归属：Chat UI。
- C8 会话级取消 API：LinuxSandbox.cancel(session:) 被 ChatModel.stop 与取消处理器共用（LinuxSandbox.swift:685-687、718-727）；提供按 command id 取消的 API 可从根本上消除 E3-F2。归属：Sandbox。
