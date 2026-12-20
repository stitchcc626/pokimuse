# e5-voice 审查报告

审查范围：`native/ios-app/Poki/Voice`、`History`、`Chat/ModelUses` 中语音/感知选择、`App/PokiApp` 语音入口。基线 HEAD `cefe12c`，只读审查。

## 结论摘要

- P0：0
- P1：1（E5-F2）
- P2：7（E5-F1、E5-F3 – E5-F8）
- 已核对无问题的关键点：Muse 固定模式下 `PhoneVoiceModeGate` 在入口、`VoiceModel.start`、`FastVoiceActions.run/prewarm/performDirectAction/invokeTool`、`AppModel.runVoicePhoneTool/runFastVoicePhoneTool`、`clearTap` 与 `openLink` 多处同时生效，手机工具不会执行（`VoiceModeGateTests` 也覆盖）；`ScreenHistorySource.check` 在 PokiCore `screenHistoryCall` 中确实被调用并处理 share/ask/refuse（`native/ios/PokiCore/Sources/PokiCore/ScreenHistory.swift:492-526`）；语音诊断日志不进 DebugBundle（测试已断言）。

## 发现清单

### E5-F1 Fast Voice 设置显示 Chat 的 Execution Model，实际却可能运行 Go Voice 模型
- 严重级别：P2
- 位置：`native/ios-app/Poki/Voice/VoiceView.swift:45-48`、`:86-88`、`:110-112`；`native/ios-app/Poki/Voice/FastVoiceActions.swift:911-921`；`native/ios-app/Poki/Voice/VoiceModel.swift:6013-6020`
- 证据：
  - Fast Voice 分支只显示一个 `.chat` 用途的模型行：`if fastVoiceEnabled { FastVoiceTranscriptionSettingsSection(...); VoiceRowDivider(); modelButton(.chat) }`（VoiceView.swift:45-48），而 `modelButton(.chat)` 的名称来自 `ModelKeys`（`executionModel`，:110-112），点开选择器写入的也是 Chat 的全局模型（`ModelPicks.pick(..., for: .chat)` → `ModelKeys.choose`，ModelUses.swift:434-436）。
  - 但 Fast Voice 实际解析模型时先看 Voice 自己的 Go 选择：
    ```swift
    static func resolveFastModel(in storage: PokiStorage = .live) -> FastVoiceModelSelection? {
        if let go = ModelUseGoStore.pick(.voice, in: storage),
           let custom = CustomProviders.provider(go.provider, storage: storage),
           CustomProviders.key(go.provider, storage: storage) != nil, ... {
            return FastVoiceModelSelection(provider: .custom, model: goModel, ...)
        }
        guard ModelKeys.hasUsableKey(in: storage) else { return nil }
    ```
    （FastVoiceActions.swift:911-921）。生产构造未传 `resolveModel` 覆盖：`FastVoiceActions(storage: storage, tool: toolRunner, openLink: openLinkHandler, phoneActionsAllowed: phoneActionsAllowed, ...)`（VoiceModel.swift:6014-6020），所以 `runStreamingLoopBody` 的 `resolveModelOverride?() ?? Self.resolveFastModel(in: storage)`（FastVoiceActions.swift:1386）就是 Go 优先。
- 根因：Go Voice 选择被接进 `resolveFastModel`/`canDictate`，但 Fast Voice 设置页仍按旧设计把“执行模型”等同于 Chat 模型，既没有展示也没有编辑 Voice 的 Go 选择。
- 影响面：已设置 Go Voice 的用户切到 Fast Voice 后，界面显示模型 A，实际手机操作/回答跑模型 B；用户在该页改“Execution Model”会改动全局 Chat 模型，而不是 Fast Voice 用的模型。`modelSupportsImages()`（FastVoiceActions.swift:782-784）同样按 Go 模型判断，look 参数也会与界面显示不一致。
- 修复方案：Fast Voice 分支显示 `resolveFastModel()` 的有效模型（Go 优先）并复用 `.voice` 选择器，或明确让 Fast Voice 永远只用 Chat 模型（去掉 `resolveFastModel` 的 Go 分支），两者取其一，保持 UI 与执行一致。
- 验证方式：设置一个带 key 的 Go provider 并在 Models › Voice 选一个 Go 模型，打开 Settings › Voice 切到 Fast Voice：行内名称应与 `FastVoiceActions.resolveFastModel()?.model.id` 相等；再跑一轮 Fast Voice，日志中的 provider/model 应与显示的模型一致。可加单测断言两者相等。

### E5-F2 选择 Off 或 Go Voice 不会关闭已保存的 Mac 语音桥：Talk 仍启动实时桥接会话
- 严重级别：P1
- 位置：`native/ios-app/Poki/Voice/VoiceDirect.swift:196-210`；`native/ios-app/Poki/Voice/VoiceModel.swift:1385-1401`、`:1588-1596`、`:1291-1307`；`native/ios-app/Poki/Voice/VoiceView.swift:114-128`；`native/ios-app/Poki/Chat/ModelUses.swift:446-459`
- 证据：
  - 选择 Off / Go 时只关闭 live 账号与路由，不碰 Mac 桥：`disableAllLive` 关闭 custom `liveVoice`、OpenAI/Gemini 开关并写 `routePreference = .off`（VoiceDirect.swift:198-209），`VoiceBridge` 的保存值没有清理（`ModelPicks.pick(.voice, .off/.go)` 只调 `disableAllLive` + `ModelUseGoStore.clear/set`，ModelUses.swift:446-459）。
  - `VoiceModel.start` 只在 key 与 bridge 都为空时才走听写回退：`if !subscription, key == nil, bridge == nil, !rehearsing { ... await startDictation(...) }`（VoiceModel.swift:1588-1596）；bridge 非空时继续走 `configuration()` 的 `guard let bridge else { throw ... }; return try await bridge.token(preferLive: microphone)`（:1619-1622）。
  - `canTalk` / `canTalkLive` 也把 `bridge != nil` 计为可用（VoiceModel.swift:1291-1307），并且不检查 `routePreference == .off`；只有 `usesChatGPTSubscription` 检查了 `.off`（:1310-1322）。
  - 界面自相矛盾：`VoiceView.liveModel` 先显示 Go 模型、最后才显示 bridge（VoiceView.swift:114-128），而 `VoiceModel.route` 先显示 bridge、之后才是 Go（VoiceModel.swift:1394-1400）。
- 根因：`.off` 与 Go Voice 的语义是“关闭 live、改走听写”，但这套语义只覆盖了直连账号和 ChatGPT 订阅，没有覆盖 Mac 语音桥这个 live 入口。
- 影响面：已配置 Mac 语音桥的用户，即使明确选了 Voice Off 或 Go 模型，点 Talk 仍会建立实时桥接会话并把麦克风音频送出去；Go 模型的听写+朗读永远走不到。对 Off 而言这是用户明确关闭后仍发生的外发音频（隐私/授权问题）；对 Go 而言是所选模型被静默忽略。
- 修复方案：在 `start()` 的听写判断与 `canTalk*` 中把 bridge 也纳入 `routePreference == .off` / Go pick 的优先级判断（例如有可用 Go pick 时先走听写，或 `.off` 时把 bridge 视为不可用）；同时统一 `route` 与 `liveModel` 的显示顺序，并考虑在选 Off/Go 时提示或清除已保存的 bridge。
- 验证方式：Settings › Advanced 保存一个 bridge 地址，再在 Models › Voice 选 Off（或 Go 模型），点 Talk；日志应出现 `dictation to the chat` 而不是 `connection opening`/`token(preferLive:)`。当前代码可复现为桥接连接。

### E5-F3 Senses 的 “Chat Model” 选项与说明已失真：无 Go pick 时静默使用本机模型
- 严重级别：P2
- 位置：`native/ios-app/Poki/History/SensesViews.swift:13-20`、`:26-30`；`native/ios-app/Poki/History/SensesModel.swift:26-38`、`:44-49`、`:74-92`
- 证据：设置页仍写着 `Picker("Insights Model") { ... Text("Chat Model").tag(SensesInsightModel.chat) }`（SensesViews.swift:13-20），footer 在 `.chat` 时写 “Your chat model writes interests and pill ideas from your summaries and screen titles”（:28-30）。但 `SensesModel.ask` 现在只用 Senses 自己的 Go pick：`if mode == .chat, let go = goPick(in: storage) { ... PiLoop(provider: .custom, model: model ...) }`，否则 `return await BacktapeWriter.ask(...)`（SensesModel.swift:74-92）；`available(in:)` 在没有 Go pick 时返回 `BacktapeWriter.available`（:44-49）。
- 根因：0.2.0 把 Senses 从“跟随 Chat 模型”改为“自己的 Go pick”，但枚举值 `chat`、UI 标签和说明文案没有跟着改。
- 影响面：用户选 “Chat Model” 时以为在用在线 Chat 模型：没有 Go pick 时实际仍在本机跑；有 Go pick 时用的是 Senses 专用 Go 模型，改变它不影响 Chat。设置页的隐私说明也据此不准确（用户无法从文案判断数据是否会离开手机）。
- 修复方案：把标签改为 “Online Insights (OpenCode Go)” 之类，显示当前 Go 模型名；无 Go pick 时明确写“仍在本机”；footer 按 `SensesModel.goPick(in:)` 分支生成。
- 验证方式：`SensesUseSection` 在 `.chat` 且无 Go pick / 有 Go pick 两种状态下截图；单测断言 `SensesModel.ask` 在这两种状态分别调用 `BacktapeWriter` 与 Go `PiLoop`。

### E5-F4 Go provider 下 Voice/Senses 的模型勾选行是假开关
- 严重级别：P2
- 位置：`native/ios-app/Poki/Chat/ModelUses.swift:662-669`、`:706-710`
- 证据：行数据把所有 Go chat 模型都标成 `on: true`（`Row(id: ..., name: ..., fast: ..., on: true)`，:666-668）；点击处理对这些行直接返回：`if goCustom != nil, use == .voice || use == .senses { return }`（:710）。
- 根因：Voice/Senses 的 Go 选择放在 Models 页的 picker，而 provider 详情页仍沿用 Chat 的“勾选列表”组件。
- 影响面：用户看到全勾选，点任意一行无任何反馈；容易误以为已切换/取消模型。
- 修复方案：Go 的 Voice/Senses 行改为不可交互的说明行（或直接跳转到对应 use 的 picker），不要显示可点的勾选图标。
- 验证方式：在 Go provider 详情页 Voice/Senses 段点击任一行，断言 `ModelUseGoStore.pick` 不变；改后行不应带选中态。

### E5-F5 Muse 模式下 VoicePage 把用户引向模型设置，且就绪文案把模式问题说成模型问题
- 严重级别：P2
- 位置：`native/ios-app/Poki/Chat/VoicePage.swift:49`、`:78-82`、`:126`；对照 `native/ios-app/Poki/App/PokiApp.swift:642-644`；`native/ios-app/Poki/Voice/VoiceDirect.swift:21-29`
- 证据：Muse 固定模式下 `VoiceModel.canTalk` 因模式门返回 false（VoiceModel.swift:1291-1292），但 VoicePage 的按住手势是 `if voice.canTalk { ... } else { openModel() }`（VoicePage.swift:126），就绪文案是 `if !voice.canTalk, VoiceDirect.apiKey == nil { return "Set up Poki’s model first..." }`（:78-82）；同一页面点击文案也 `openModel()`（:49）。而 `PhoneVoiceModeGate.blockedNotice` 已经提供了准确的模式提示（VoiceDirect.swift:24-28），PokiApp 的入口正是这么处理的（`if let notice = voice.phoneVoiceBlockedNotice { voice.modeBlockedNotice = notice; return }`，PokiApp.swift:642-644）。
- 根因：VoicePage 没有接入新的模式门提示，仍把 `canTalk == false` 一律当成“缺少模型”。Muse 下若已配置 OpenAI/Gemini key，`readyLine` 甚至会显示正常的示例句，完全不提示模式被禁。
- 影响面：Muse 用户按住说话按钮被带去 Settings › Models，可能误改模型；也不知道真正原因是当前模式。
- 修复方案：VoicePage 与 ChatView/PokiApp 一样先读 `voice.phoneVoiceBlockedNotice`，显示提示而不是打开模型设置；`readyLine` 增加模式分支。
- 验证方式：切到 Muse Sandbox，打开 VoicePage，按住按钮：应出现模式提示；当前会打开 Models。

### E5-F6 Fast Voice 私有诊断日志长期保留原始 STT 文本，且没有用户清理入口
- 严重级别：P2（隐私/数据最小化）
- 位置：`native/ios-app/Poki/Voice/FastVoicePrivateTurnDiagnosticLog.swift:149-196`、`:286-315`；写入调用点 `native/ios-app/Poki/Voice/VoiceModel.swift:6304-6320`；脱敏范围 `native/ios/PokiCore/Sources/PokiCore/FastVoiceSafetyGuard.swift:485-513`
- 证据：每轮 final 都会无条件调用 `FastVoicePrivateTurnDiagnosticLog.record(... sttFinalRaw: rawTranscript ...)`（VoiceModel.swift:6306-6320）。`record` 只在 `sanitizeTurnDiagnostic` 判定包含支付/认证/凭证模式时整条替换为 `[redacted]`，否则原样保存 `sttFinalRaw` 与 partials（FastVoicePrivateTurnDiagnosticLog.swift:172-194；FastVoiceSafetyGuard.swift:485-513 的判定只覆盖金额、转账话术、密钥/邮箱/电话等）。文件按条数截断（100 轮 / 400 步，:18-19），没有按时间过期，也没有设置页或 DebugBundle 之外的读取/清除入口（全仓只有该文件、VoiceModel 与测试引用文件名）。
- 根因：诊断日志以“本地文件保护”为唯一边界，但保留的是用户原始口述内容，脱敏只针对金融/凭证模式。
- 影响面：用户说过的普通私密内容（人名、地址、健康、聊天内容）会以明文 JSONL 留在磁盘上，最多 100 轮，直到被覆盖或卸载；用户无法查看或清除。保护级别为 `completeFileProtectionUntilFirstUserAuthentication` 且排除备份（:307-314），所以不是外泄到云端，但属于超期保留。另：受保护写失败时会退化为无保护写（`try? payload.write(to: url, options: .atomic)`，:308-310），与注释的保证不完全一致。
- 修复方案：默认关闭或缩短保留（例如只在 Debug/诊断开关下写入、或按天过期）；提供清除入口；把普通口述文本也纳入默认脱敏或只存长度/hash；失败时不写无保护文件。
- 验证方式：跑一轮普通 Fast Voice（非支付语句），检查 `fast-voice-private-turns.jsonl` 是否包含原始句子；当前会包含。改后应只剩摘要或过期清空。

### E5-F7 History 清理在循环中反复整库 VACUUM（可达 40 次）
- 严重级别：P2（性能/耗电/存储磨损）
- 位置：`native/ios-app/Poki/History/HistoryStore.swift:211-226`
- 证据：
    ```swift
    while self.bytesNow() > limit, rounds < 40 {
        ... 每次最多处理 3000 行 ...
        self.run("VACUUM")
        rounds += 1
    }
    ```
  每轮都重写整个数据库文件；默认上限 200MB，设置可为 2GB。
- 根因：把 VACUUM 当成每轮循环的一部分，而不是循环结束后做一次（或不做，依赖页复用）。
- 影响面：超过存储上限时，清理会在 utility 队列上长时间占用 I/O 与电量；2GB 库可能非常慢，并阻塞同队列的读取/写入。
- 修复方案：循环内不 VACUUM；先批量删除/清空到目标以下，循环结束后 VACUUM 一次（或用 `PRAGMA auto_vacuum`/incremental_vacuum）。同时可以用 `PRAGMA page_count * page_size` 代替每次 stat 文件。
- 验证方式：构造一个超过上限的测试库，记录 `prune` 耗时与 VACUUM 次数；当前次数等于 rounds。

### E5-F8 Senses 在主线程同步写盘与全量过滤（UI 卡顿风险）
- 严重级别：P2（性能）
- 位置：`native/ios-app/Poki/History/SensesMemories.swift:113-118`（调用点 `:171`、`:192`、`:212`、`:225`、`:251`）；`native/ios-app/Poki/History/SensesContext.swift:76-77`
- 证据：`SensesMemories` 是 `@MainActor`，`store()` 在主线程做 `JSONEncoder().encode` + `data.write(to:options:[.atomic,...])`（:113-118）；`forget`（滑动删除）、`historyCleared`、`learnTopics` 都会调用。`SensesContext.draft` 同样在主 actor 上把整段时间的所有 `HistoryEntry` 取回后再 `filter { capture.keeps($0.app) && ... }`（SensesContext.swift:76-77）。
- 根因：这些辅助状态没有像 `HistoryStore` 那样放到串行后台队列。
- 影响面：历史条目多或存储慢（低电量、保护级别）时，打开 Memory/Senses、清空历史、学习兴趣会出现卡顿；数据量小，单次影响有限，但都在交互路径上。
- 修复方案：`store()` 用后台串行队列或 `Task.detached` 写盘（读-改-写要串行）；`draft` 的过滤放到 `HistoryStore` 查询侧（SQL `WHERE`）或后台处理后回主 actor。
- 验证方式：用 Instruments Time Profiler 或简单计时打印测量 `store()` 与 `draft` 过滤耗时；构造大历史库复现。

## 可优化点（非 bug）

- `native/ios-app/Poki/Voice/FastVoiceAudio.swift:350`：每个音频回调都 `Task { @MainActor in deliver(data) }`，16kHz/1024 帧约每秒 60 个 Task 加一次 Data 拷贝。可批量合并或用一个受锁的缓冲区 + 单次主 actor 唤醒。
- `native/ios-app/Poki/Voice/FastVoicePrivateTurnDiagnosticLog.swift:286-315`：每条记录都在主 actor 上读整个文件、追加、原子重写；一轮语音会产生多条（turn + 多个 action target）。可改为追加式文件句柄或后台串行写。
- `native/ios-app/Poki/History/SensesMemories.swift:169`：`saved.topicsAt = now` 在 `notes.count < 4` 时也写入并 `store()`，导致“总结不足”也要等 12 小时才再试。可在真正学习成功后再更新时间。
- `native/ios-app/Poki/Voice/VoiceView.swift:39-41`：Standard Voice 卡片仍固定写 “Talk back and forth in real time”，Go Voice 实际是听写+朗读；此前审计已提过，仍在。
- `native/ios-app/Poki/Voice/VoiceDirect.swift:617-825`：StrictOnDeviceSpeechSession 在 partial 文本稳定超过 `partialStabilityTimeout`（默认 1.8s）后，即使仍有语音能量也会 `finish()`；现有测试 `testStrictOnDeviceSessionAutoFinishesUnderAmbientAndSustainedNoiseAfterPartialStabilizes` 把这一行为当成预期，所以不算 bug，但长时间连续说话且识别器不更新 partial 时可能被截断，值得评估。

## 跨范围线索（交给全局审计）

- **Auto + active Muse 仍允许手机语音**：门控按 `ModeController.preference` 判断，`Auto` 即便当前路由是 Muse 也放行（`PhoneVoiceModeGate.blocks` 只挡 `.muse`，VoiceDirect.swift:21-22；`ModeController.active` 由 Auto 路由更新，ModeController.swift:175-177；测试明确断言 `VoiceModeGateTests.swift:21-32`）。如果“Muse 绝不运行手机工具”的要求应覆盖当前 active 路由，这需要全局裁决；反过来若这是有意为之，建议在文档里写清楚。
- **`HistoryCapture.isEnabled` / `SensesContext.offeredNow` 直接读 `UserDefaults.standard`**，而不是注入的 `PokiStorage`（HistoryCapture.swift:92、SensesContext.swift:36-38）。生产环境一致，但多容器/测试隔离时可能读到别的实例的设置。
- **Keychain 主线程读取**：`FastVoiceTranscriptionStore.apiKey`（FastVoiceTranscriptionProvider.swift:164-172）与 `FastVoiceSettings.apiKey`（FastVoiceSettings.swift:27-34）都在主 actor 同步读 Keychain；仓库其他位置（HistoryLock、AppModel deferLoad）特意把 Keychain XPC 移出主线程，建议统一。
- **`TalkActivity.Mailbox`** 用 `Unmanaged.passUnretained(self)` 注册 CFNotification 观察者（TalkActivity.swift:226-241），deinit 才移除；通知与析构跨线程时存在悬垂指针窗口（上游代码）。
- **`VoiceModel` 默认 `phoneActionsAllowed` 读取 `ModeController.shared`**（VoiceModel.swift:1090），而 AppModel 传的是自己的 `modes.preference`（AppModel.swift:562）；生产没问题，但测试或第二实例（隔离 storage）默认值会读全局单例，建议默认闭包也按实例注入。
- **`FastVoiceTranscriber` 旧路径**：`init(apiKey:)` 只支持 Soniox/System，`start()` 对 `.bailian/.custom` 抛 `invalidEndpoint`（FastVoiceTranscriber.swift:711-718）；目前 `makeConfigured` 用 delegated session 覆盖了这两种，但 `fastVoiceTranscriberFactory` 注入点若只给 apiKey，Bailian 会失败。属于接口脆弱点。
- **`HistoryStore.agentSource` 每个条目都在 `MainActor.run` 里做 `BacktapeApps.service`、`AppIconStore.name`、`LSApplicationProxy` 查询**（HistoryStore.swift:396-416），大数据量下有主线程开销；与 E5-F8 同类。