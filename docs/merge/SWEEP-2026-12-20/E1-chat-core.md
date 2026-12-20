# e1-chat-core 审查报告

- 仓库：D:/workspaces/deepseekworkspace/pokimuse（分支 pokimuse，基线 HEAD cefe12c，版本 0.3.2-alpha）
- 范围：native/ios-app/Poki/Chat（ChatModel、PiLoop、ModelKeys、ModelUses、ModelCatalog、OpenCodeGo/Catalog/Routing、AuxiliaryDecider、QuickRequest、Harness 的模型/提示词部分）、Settings 下的 QuickFixes 与 AccountDecisions、Context 目录
- 方式：只读审查（read/grep/glob 与只读 git 命令），未修改任何源码、测试或配置；唯一写入是本报告

## 结论摘要

共 16 条发现：**P0 0 条，P1 2 条，P2 14 条**。另有 8 条可优化点与 5 条跨范围线索。

- 最需要先处理：E1-F1（自定义 Provider 被删除后，另一服务的 Key 可能被发往旧地址）与 E1-F2（模型失败原文未脱敏就写入聊天并持久化）。
- 四类模型选择（Chat / Voice / Decisions / Senses）的主写入路径 ModelPicks.pick 彼此隔离，未发现互相改写；不一致出现在派生读取（ModelKeys.model(for:)）与若干全局单例/副作用上。
- 决策失败回退（AuxiliaryDecider / ChatOnlyDecider）的合并逻辑正确，问题在超时预算与取消语义（E1-F6）。
- 上下文压缩主流程（存档失败则保留原历史）是安全的，问题在压缩后的估算口径与自动压缩触发时机（E1-F13、E1-F14、E1-F15）。

## 发现清单

### E1-F1 已删除的自定义 Provider 会让另一 Provider 的 Key 发往旧地址
- 严重级别：P1
- 位置：native/ios-app/Poki/Chat/ModelKeys.swift:713-721（地址来自 native/ios-app/Poki/Chat/PiLoop.swift:448、553）
- 证据：

```swift
// ModelKeys.swift:718-720
if provider == .custom {
    let custom = piProvider.flatMap { CustomProviders.provider(piProvider: $0) } ?? CustomProviders.current
    return custom.flatMap { CustomProviders.key($0.id) } ?? "none"
}
```

  PiLoop 的 HTTP 客户端用 model.baseUrl 作为目的地址（PiLoop.swift:448 `CustomEndpointClient(for: model, sessionID:)`，553 `options.httpClient = endpoint`），而 getApiKey（PiLoop.swift:610）取 Key 时，piProvider 解析失败会回退到 CustomProviders.current。两者各自解析，没有一致性校验。
- 根因：地址与凭据分别解析；解析失败的回退分支默认“当前 Provider 就是同一个”。
- 影响面：任务运行期间在 Settings › Models 删除或重建自定义 Provider，或沿用旧 loop 的 Model 时，下一次请求会把 B 服务的 Bearer 发到 A 的 baseUrl。A 若是已废弃或转手的域名，凭据就离开了预期的服务；OpenCode Go Provider 被删除时同理（发往 opencode.ai）。只有存在另一个自定义 Provider 时才会带上别的 Key，否则发的是占位值。
- 修复方案：piProvider 解析失败时返回 nil（让请求以“无 Key”失败），不要回退到 CustomProviders.current；或让 ModelCredential 同时拿到 baseUrl 并校验 Provider 归属。
- 验证方式：单测：建立 A、B 两个 CustomProvider，用 A 的 Model（baseUrl=A）取 Key，删除 A 后再取，断言结果不是 B 的 Key。

### E1-F2 模型失败的原文未脱敏就进入聊天与已保存会话
- 严重级别：P1
- 位置：native/ios-app/Poki/Chat/PiLoop.swift:777-786（文本在 869-896 组装）
- 证据：

```swift
// PiLoop.swift:782（日志已脱敏）
AppLog.shared.add("model", seen.summary(key: key) + ", failed: " + CustomEndpointClient.redacted(message, key: key))
// PiLoop.swift:786（返回给聊天的是原文）
return .failed(seen?.transportIssue?.words ?? Self.words(message, provider: provider))
```

  words 在 895 行把 message 原样拼进本地化字符串。
- 根因：脱敏只加在日志分支，返回值没有走同一处理。
- 影响面：ChatModel.ended（ChatModel.swift:1763-1765）把 .failed(words) 写成 .note(.problem)，entries 的 didSet 立即 persist() 进 SessionStore；错误正文若回显 Authorization 或 Key（部分网关、代理会），它会显示在聊天气泡并长期保存在会话文件里。外部 agent 的 handoff 会话与 Voice 回合走同一路径。
- 修复方案：在 run 返回前用 LocalModelErrorDiagnosticLog.scrubErrorText(message, apiKey: key)（或 CustomEndpointClient.redacted）处理；direct 引擎 ChatModel.run 的 catch（ChatModel.swift:1895-1899）同样处理。
- 验证方式：用回显 Bearer 的 stub HTTP 客户端跑一次失败请求，断言聊天条目与 SavedSession JSON 中都不含 Key。

### E1-F3 恢复的会话上下文在之后每一轮都重复注入
- 严重级别：P2
- 位置：native/ios-app/Poki/Chat/ChatModel.swift:433-435、616、1198-1202（direct 路径 974-978）
- 证据：restoredSession 只在 582（新会话）与 616（恢复另一会话）赋值，没有任何一次发送后清空；restoredContext 每次构建 prompt 都经 ChatTurnCarryover.instructionSections(restoredContext:) 拼进 instructions。
- 根因：恢复上下文被当作长期状态，而它只为“重启后的第一条消息”准备。
- 影响面：恢复会话后，每一轮都要重复发送 SessionStore.modelContext（最多约 16k 字符转录 + 8k 工具结果，压缩后也有摘要），浪费 token、增加延迟；第二条消息起 loop 里已有真实消息，旧摘录却仍声明“Earlier messages were replaced by the summary below”，与当前状态矛盾，可能让模型重复旧步骤。
- 修复方案：在首次 executePreparedSend（或首次成功 modelLoop）后清空 restoredSession；压缩/恢复存档时同步清理。
- 验证方式：恢复会话后连发两条消息，断言第二条请求的 instructions 不含 “Restored conversation” 段。

### E1-F4 全部模型取消勾选后，聊天仍用未勾选的模型运行，选择器却显示 No Model
- 严重级别：P2
- 位置：native/ios-app/Poki/Chat/ModelKeys.swift:511-515；native/ios-app/Poki/Chat/ModelCatalog.swift:28-32、72-84
- 证据：

```swift
// ModelKeys.swift:511-515
let available = ModelCatalog.available(provider, storage: storage)
let saved = storage.defaults.string(forKey: "chat.model.\(provider.rawValue)")
return saved.flatMap { id in available.contains { $0.id == id } ? id : nil } ?? available.first?.id ?? provider.models(in: storage).first?.id ?? ""
```

  ModelCatalog.set（72-84）在取消最后一个勾选时 available 为空，因此不会改写已选模型；之后 model(for:) 落到 provider.models.first（内置列表第一个），即使它已被取消勾选。ModelPicks.closedLabel（ModelUses.swift:490-502）找不到匹配项，UI 显示 “No Model”。
- 根因：兜底链在 available 为空时回退到未过滤的内置模型。
- 影响面：owner 取消某 Provider 全部模型后，界面显示未选择，实际仍会发起请求并消耗额度；ModelUsePicker 的 Picker selection 不在 tags 中，SwiftUI 还会打印 invalid selection 警告。
- 修复方案：available 为空时返回空串，并由 hasUsableKey/prepareSend 明确提示“没有可用模型”；或禁止取消最后一个勾选。
- 验证方式：单测：保存一个 Provider 的 Key，取消其全部模型，断言 ModelKeys.model(for:) 为空且 ModelPicks.current(.chat) == .off。

### E1-F5 chat-debug 记录的是当前选择，而不是实际运行的模型
- 严重级别：P2
- 位置：native/ios-app/Poki/Chat/ChatModel.swift:1673-1688（具体在 1683-1685）
- 证据：ChatDebugLog.entry(model: "\(engine), \(ModelKeys.selectedProvider.rawValue)/\(ModelKeys.selectedModel)", ...)；调用方手里有 PreparedSend.provider/model，logEnd 的签名不接收它们。
- 根因：日志读取全局当前选择，而不是本次任务的快照。
- 影响面：任务中途切换模型、Voice 用 Go 模型、或任务结束后再切换时，chat-debug.json（Advanced 的分享按钮）把任务归到错误的 Provider/模型，误导维护者排查。
- 修复方案：把 prepared.provider/prepared.model 传入 logEnd 并记录。
- 验证方式：跑一个任务，任务中切换模型，断言 chat-debug 条目记录的是启动时的模型。

### E1-F6 AuxiliaryDecider 可能超出调用方超时，并在取消时吞掉 CancellationError
- 严重级别：P2
- 位置：native/ios-app/Poki/Chat/AuxiliaryDecider.swift:124-126、141-149
- 证据：

```swift
// 124-126
let elapsed = Double(DispatchTime.now().uptimeNanoseconds - began) / 1e9
let chatTimeout = max(timeout - elapsed, chat.patience ?? 0, DecisionBudget.chatPatience, 20)
// 141-149
} catch {
    if let primaryError { throw primaryError }
    if !primaryRan { throw error is DeciderError ? error : DeciderError.safe(error, timeout: chatTimeout) }
    return primaryAnswers
}
```

- 根因：max(..., 20) 让辅助模型的预算与调用方给的 timeout 无关；catch 把所有错误（包括取消）都当成“辅助失败”。
- 影响面：调用方按 timeout 安排的审批/决策步骤可能多等约 20 秒；任务被取消时，若 primary 已有答案，decide 会正常返回旧答案而不是抛取消，上层会继续用过期结论。
- 修复方案：chatTimeout 上限取 timeout - elapsed（不低于一个最小可运行值）；把 catch is CancellationError { throw CancellationError() } 放在最前。
- 验证方式：单测：chat 抛 CancellationError，断言 decide 抛取消而不是返回 primaryAnswers；timeout: 3 时断言传给 chat 的 timeout 不超过 3。

### E1-F7 Go 决策模型请求没有走 opencode.ai 的禁重定向通道
- 严重级别：P2
- 位置：native/ios-app/Poki/Settings/AccountDecisions.swift:156-168
- 证据：var options = SimpleStreamOptions(); options.apiKey = key; ... let reply = try await completeSimple(model: model, context: context, options: options)，没有设置 options.httpClient；对比 native/ios-app/Poki/Chat/OpenCodeGo.swift:92-129（OpenCodeGo.request/send + NoRedirectDelegate）与 native/ios-app/Poki/Chat/OpenCodeGoRouting.swift:145-149（endpointClient）。
- 根因：决策路径从零构造 options，没有复用聊天路径的传输层策略。
- 影响面：Go 的 prompt 决策模型（chat 类型做决策）请求若遇到 3xx，Bearer 可能跟随重定向离开 opencode.ai；同时也没有自定义客户端的 SSE 修复。System One 决策模型走 openCodeGoDecisionSend，不受影响。
- 修复方案：为 Go 模型设置与聊天相同的 CustomEndpointClient(inner: DefaultProviderHTTPClient(followRedirects: false), primary: model.baseUrl, ...)。
- 验证方式：用返回 302 到另一 host 的 stub 传输跑一次决策，断言请求未被跟随且 Key 未发出。

### E1-F8 未添加自定义 Provider 时，每次 CustomProviders.all 都读一次 Keychain
- 严重级别：P2
- 位置：native/ios-app/Poki/Chat/CustomProviders.swift:103-105、267-281
- 证据：migrateIfNeeded 的守卫在 stored == nil 时放行，随后 279 行 let key = try Keychain.read(legacyAccount, storage: storage) 每次执行；只要还没有任何自定义 Provider（storeKey 为空），每次 all(in:) 都会做一次 SecItemCopyMatching。
- 根因：迁移判断依赖 Keychain，而不是先看旧 defaults 是否存在。
- 影响面：CustomProviders.all 被 ModelProvider.models、CustomProviders.current、ModelKeys.key(.custom) 以及多个设置/聊天路径频繁调用，都在主线程；无自定义 Provider 的用户每次都要付一次 Keychain 查询。
- 修复方案：先检查 chat.customURL/chat.customModel/selectedKey 是否存在，都没有时直接返回；或用一次性迁移标记。
- 验证方式：在无自定义 Provider 的存储上调用两次 all，用测试替身统计 Keychain 读取次数为 0。

### E1-F9 prompt skill 的 description 与 name 未转义就拼进 skill_instructions 包裹
- 严重级别：P2
- 位置：native/ios-app/Poki/Chat/Harness/PromptSkills.swift:284、306-317
- 证据：284 行构造

```swift
let block = "<skill_instructions name=\"\(attribute(skill.name))\" origin=\"\(origin)\" priority=\"low\">\n# \(skill.name)\n\(skill.description)\n\n\(body)\n</skill_instructions>"
```

  body 经过 neutralize，description 与 `# \(skill.name)` 没有；neutralize 只替换 skill_instructions 标签。
- 根因：只对正文做了包裹标签防护。
- 影响面：已安装的 instruction skill（来自 Muse 沙箱或插件）可在 description 中写入 </skill_instructions> 提前闭合包裹，伪造后续低优先级段落的结构。skill 本身由 owner 安装，影响限于提示词结构混淆。
- 修复方案：对 description 与 name 同样 neutralize/attribute。
- 验证方式：单测：description 含 </skill_instructions>，断言输出中该子串已被替换。

### E1-F10 工具调用被窗口淘汰时，同一条 assistant 消息的文字也被丢掉
- 严重级别：P2
- 位置：native/ios-app/Poki/Chat/PiLoop.swift:328-336
- 证据：

```swift
case .assistant(var assistant):
    if let removed = evictedCalls[index] {
        let content = assistant.content.enumerated().filter { !removed.contains($0.offset) }.map(\.element)
        if !content.contains(where: { if case .toolCall = $0 { return true }; return false }) { return nil }
        assistant.content = content
    }
```

- 根因：判断条件是“还剩不剩 toolCall”，而不是“还剩不剩内容”。
- 影响面：较早的 assistant 回合若同时含文字/thinking 与唯一一个工具调用，其工具结果被淘汰时整条消息（含文字）被删除，模型失去该回合的结论文字。只在长会话的窗口裁剪路径出现。
- 修复方案：仅当 content 为空时才返回 nil，否则保留剩余文字并把被淘汰的 toolCall 一并移除。
- 验证方式：单测：构造 8 条以上工具结果，其中一条 assistant 含 text + 唯一 toolCall，断言输出仍含 text。

### E1-F11 Harness.historyInstructions 忽略 allowed，授权给外部 agent 的 screen_history 没有说明
- 严重级别：P2
- 位置：native/ios-app/Poki/Chat/Harness/Harness.swift:467-472；使用处 native/ios-app/Poki/Chat/PiLoop.swift:541-548、637-641
- 证据：

```swift
nonisolated static func historyInstructions(_ text: String, allowed: Bool) -> String {
    _ = allowed
    return text.replacingOccurrences(of: PokiCore.screenHistoryInstructions, with: "")
}
```

  而 PiLoop 的 streamFn 与 prepareRequest 对 screen_history 工具的保留条件是 HistoryCapture.agentQueryAllowed（PiLoop.swift:532、546、625、852）。
- 根因：为 Poki 自己的聊天（只经 personal_context）写的策略被放在所有 loop 共用的位置，allowed 参数成了死参数。
- 影响面：kind == .handoff 的外部 agent 任务在允许 screen_history 时拿到工具，却没有它的使用说明，容易误用或空转；Chat 本身的行为符合注释。
- 修复方案：allowed 为 true 时保留 PokiCore.screenHistoryInstructions，或让 Chat 在调用处显式传入 chat 专用策略。
- 验证方式：单测：historyInstructions(text, allowed: true) 含说明，allowed: false 不含。

### E1-F12 诊断日志只做凭据清洗，Provider 错误正文（最多 4KB）仍会落盘
- 严重级别：P2
- 位置：native/ios-app/Poki/Chat/LocalModelErrorDiagnosticLog.swift:4-12（声明的保证）、39-66（清洗）、242-256（捕获）
- 证据：非 2xx 响应体前 4096 字节被累积并在 250-257 行以 rawErrorText: bodyText 记录；scrubErrorText 只替换 API Key、URL 查询参数与 Authorization/x-api-key/cookie 回显。
- 根因：清洗规则针对凭据，而错误正文还可能包含被 Provider 回显的提示词、用户文本或屏幕内容。
- 影响面：文件在应用私有目录并排除备份，但文档声称 never capturing user messages, screen content, chat context，这一保证依赖 Provider 不回显内容，并没有代码层保证。
- 修复方案：只保留状态码与错误类别，或对正文做更全面的敏感内容过滤；至少更新文档说明。
- 验证方式：用回显 prompt 的 stub 响应跑一次失败请求，检查 JSONL 内容。

### E1-F13 自动压缩阈值按 contextWindow 而非可用窗口计算，小窗口在默认 80% 时已无回复余量
- 严重级别：P2
- 位置：native/ios-app/Poki/Context/TokenUsage.swift:216-261（fraction 242-244、shouldAutoCompact 258-261）
- 证据：fraction(used:) = used / contextWindow，outputReserve = min(16_384, max(1_024, window / 4))。以 32K 窗口计：reserve = 8192，默认阈值 0.80 时 used = 26_214，remaining = 32768 - 26214 - 8192 < 0。
- 根因：阈值与预留空间使用不同分母。
- 影响面：未知窗口（保守 32K）或小窗口模型在自动压缩触发时，留给回复与 reasoning 的空间已被占满，请求容易被截断；大窗口（>= 64K）影响较小。
- 修复方案：shouldAutoCompact 改为与 usableWindow 比较，或阈值取 min(ratio, usableWindow / contextWindow)。
- 验证方式：单测：window 32768、used 26214 时 remaining(used:) == 0，断言新阈值在 used = usableWindow * 0.8 时触发。

### E1-F14 会话存储未就绪时发送，自动压缩被 running 挡住
- 严重级别：P2
- 位置：native/ios-app/Poki/Chat/ChatModel.swift:775-806、993、1285-1293
- 证据：775-781 行先把 running 置为 true，随后在 Task 内 799 行调用 prepareSend；autoCompactContextIfNeeded（1285-1287）与 compactContext（1300-1301）都以 !running 为前提，于是该路径静默跳过压缩。正常路径是先 prepareSend（810）再 running = true（813）。
- 根因：两条发送路径的顺序不同，压缩依赖 running 的时序。
- 影响面：启动后、SessionStore 尚未就绪时的第一条消息不会自动压缩，长会话在此时发送可能带入超长上下文。
- 修复方案：用独立标志（如 taskUnderWay）而不是 running 判断，或在设置 running 之前完成准备。
- 验证方式：单测：模拟 store 未就绪，断言 autoCompactContextIfNeeded 仍被调用。

### E1-F15 压缩后的 Token 估算丢掉 system prompt
- 严重级别：P2
- 位置：native/ios-app/Poki/Chat/ChatModel.swift:1337-1338；native/ios-app/Poki/Context/ContextCompaction.swift:209-212
- 证据：

```swift
let reduced = ContextCompactor.messagesAfterCompaction(summary: compacted.summary, kept: compacted.keptMessages)
tokenUsage.updateContext(tokens: TokenEstimator.contextTokens(messages: reduced), limit: contextBudget.contextWindow)
// messagesAfterCompaction:
let nonSystem = kept.filter { $0.role != .system }
return [ContextMessage(role: .user, text: summary)] + nonSystem
```

- 根因：估算口径用于展示摘要，却同时用于上下文占用。
- 影响面：压缩后上下文条显示的数值偏低（system prompt 与工具说明不小），可能推迟下一次压缩；不涉及数据丢失。
- 修复方案：估算时保留 system 消息（[summary] + kept 原样），或为 system 前缀单独加一项。
- 验证方式：单测：含 system 消息的 kept 列表，比较压缩前后的估算差值。

### E1-F16 models.listed.custom.<id> 有两个来源不同的写者
- 严重级别：P2
- 位置：native/ios-app/Poki/Chat/ModelCatalog.swift:363-397（391-392）；native/ios-app/Poki/Chat/OpenCodeGoCatalog.swift:301-341（331-333）；触发点 native/ios-app/Poki/App/PokiApp.swift:844
- 证据：ModelCatalog.refresh(custom:) 从 <address>/models 取列表并写 models.listed.custom.<uuid>；OpenCodeGoModels.refresh 从 Go 网关的 /inference/go/v1/models 取列表并写同一个键（chat 过滤后）。启动时 ModelCatalog.refreshStale() 会对刚添加的 Go Provider 调用前者（其 models.listedAt.custom.<uuid> 为空即视为过期）。
- 根因：同一个缓存键由两条模型来源写入，没有优先级或命名空间区分。
- 影响面：Chat 模型菜单里的 Go 模型列表取决于最后写入者；ModelTickList 的 listEmpty 判断也随之漂移。路由本身读 opencodeGo.models.<uuid>，不受影响。
- 修复方案：Go Provider 的列表只由 OpenCodeGoModels 维护；lists()/refresh(custom:) 跳过 OpenCodeGo.isGo 的 Provider。
- 验证方式：添加 Go Provider 后启动，断言 models.listed.custom.<uuid> 来自 Go 网关（只含 chat 类型）。

## 可优化点（非 bug）

1. **Harness.instructions 的重复表达式**（native/ios-app/Poki/Chat/Harness/Harness.swift:147-157）：153 行先构造并丢弃了一次字符串，154-156 行又构造一次。删掉 153 行即可。
2. **ModelKeys.saved 的自增不是原子操作**（native/ios-app/Poki/Chat/ModelKeys.swift:621-638）：saved += 1 是读-改-写，多线程同时变更可能丢失一次递增，SnapshotCache 的键因此可能重复，出现陈旧命中。建议用一个带锁的 bump()。
3. **OpenCodeGo 刷新会把已取消勾选的模型重新勾上**（native/ios-app/Poki/Chat/OpenCodeGoCatalog.swift:343-357）：mergeEnabled 把网关列出的所有 chat 模型并入 models.enabled.custom。注释说这是有意的，但与“owner 可以取消勾选”相冲突；建议只并集新出现的 id。
4. **DecisionOffers 用 UserDefaults.standard 而非传入的 storage**（native/ios-app/Poki/Chat/ModelUses.swift:195-215）：隔离存储（测试、扩展）下读写的是另一份数据，与同文件其他函数不一致。
5. **备份重试前没有消费 5xx 响应体**（native/ios-app/Poki/Chat/CustomEndpointClient.swift:220-227）：502/503/504 时直接 continue，answer.body 流未被读取或取消，可能占住底层连接。建议在重试前丢弃或取消该流。
6. **getter 里写 defaults / 删 Keychain**：ModelCatalog.enabled（native/ios-app/Poki/Chat/ModelCatalog.swift:36-50）在读取时持久化；QuickFixes.choice（native/ios-app/Poki/Settings/QuickFixes.swift:44-52）在读取时写 defaults 并删除 Keychain 项。建议把迁移/修复放到显式的一次性入口。
7. **ModelCredential 的默认服务参数绕过了 storage**（native/ios-app/Poki/Chat/PiLoop.swift:610；native/ios-app/Poki/Chat/ModelKeys.swift:713-727）：getApiKey 没有传 storage.keychainService/codexService/codexHome，生产环境两者恰好相同，测试或自定义 Keychain 服务时会读错账号。
8. **ChatGPT Provider 的 Voice tick 列表（若被打开）会展示 OpenAI 的实时语音模型**（native/ios-app/Poki/Chat/ModelUses.swift:698-704 与 670-673）：voiceAccount 对 .account(.chatgpt) 返回 .openai。当前入口只对 OpenAI/Gemini 提供 Voice，所以不可达；建议在 rows 里显式排除，避免将来入口变化时误写。

## 跨范围线索（交给全局审计）

1. **Voice：ChatGPT 语音选择与实时账户不一致**（Voice 范围）：ModelPicks.pick(.voice, .chatgptVoice)（native/ios-app/Poki/Chat/ModelUses.swift:442-445）只设置 VoiceDirect.routePreference = .chatgpt，没有关闭已开启的 OpenAI live voice；ModelAccounts.chatGPTVoiceStatus（native/ios-app/Poki/Chat/ModelSettingsView.swift:126-142）据此显示 ChatGPT，而 VoiceDirect.account（native/ios-app/Poki/Voice/VoiceDirect.swift:107-114）仍返回 OpenAI。需要 Voice 专家确认实际会话走哪条路径。
2. **Sessions：恢复上下文重复注入的另一半在 SessionStore**（Sessions 范围）：SavedSession.modelContext（native/ios-app/Poki/Sessions/SessionStore.swift:102-158）每次被读取都重建整段文本，配合 E1-F3 的每轮注入会放大成本。
3. **Sessions/持久化：entries 的 didSet 每次都同步保存**（native/ios-app/Poki/Chat/ChatModel.swift:371-376、632-635）：长任务里每次工具调用都会写一次会话并 flush，可能与 E1-F2 的敏感文本一起被频繁落盘，值得评估节流。
4. **History/Senses：personal_context 的隐私边界**（Senses 范围）：ChatModel.personalContext（native/ios-app/Poki/Chat/ChatModel.swift:2779-2818）在 share == false 时等待 owner 120 秒，超时后按 expired 处理；与 SensesContext.draft 的判定逻辑需要 Senses 专家复核。
5. **Muse 沙箱：PiLoop 与 Harness 同时服务于 Chat 与 Muse**（Muse 范围）：E1-F10、E1-F11 的共享代码同样影响 Muse / Split View 路径，修复时需回归这些模式。