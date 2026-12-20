# e10-perf 审查报告

## 结论摘要

- 范围：全仓性能热点（启动路径、聊天与列表、Muse 时间线与终端流式输出、文件浏览与索引、上下文压缩、WebView 与静态资源、大文件读取与 base64、SQLite、正则与字符串、主线程阻塞）。只读审查，基线 HEAD `cefe12c`（分支 `pokimuse`，0.3.2-alpha）。
- 共 11 条发现：**P1 × 1，P2 × 10**；另有 10 条可优化点与 4 条跨范围线索。未发现 P0。
- 最重要的 5 条：
  1. **E10-F1（P1）** 文件页在主线程全量 prune/discover 索引，且每一行、每次渲染都重新枚举 session 目录并逐个规范化路径。
  2. **E10-F2（P2）** Muse 思考/命令输出的流式追加是 O(n²) 字符串拷贝，且每个 delta 都让整条时间线的视图重算。
  3. **E10-F3（P2）** 回答气泡每次求值都重跑断词与纯文本提取；长 token 逐字符构造 AttributedString。
  4. **E10-F6（P2）** 启动时 AppLog 首次访问在主线程同步读取整个日志文件（可达 2 MB）并逐行解析。
  5. **E10-F11（P2）** 备份页在主 actor 上遍历、读取、SHA-256 哈希全部沙箱文件并整包 JSON 编码。
- 总体判断：多数热点不是单次开销大，而是"在每次渲染 / 每条流式数据上重复"，修复方式基本是缓存、增量更新、合批与移出主线程。

## 发现清单

### E10-F1 会话文件页在主线程全量扫描索引，并对每个条目重复枚举/规范化沙箱根目录

- 严重级别：P1
- 位置：
  - `native/ios-app/Poki/Sandbox/SessionFilesView.swift:49,137,248-257`
  - `native/ios-app/Poki/Sandbox/SessionFileRegistry.swift:184-226,204,320,404-406,473-489,513-524,554-632,599-601,684-709,719-733,735-740`
  - `native/ios-app/Poki/Sandbox/SandboxPath.swift:166-197`
- 证据：
  - 打开文件页即在主线程做全量 IO（`onAppear`）：
    `SessionFilesView.swift:49` `.onAppear { reload(discover: true) }`
    `SessionFilesView.swift:248-257`：
    ```swift
    private func reload(discover: Bool) {
        if discover {
            registry.pruneMissing()
            let windows = sessionStore.sessions.map {
                SessionFileWindow(id: $0.id, started: $0.started, updated: $0.updated)
            }
            registry.discover(sessions: windows)
        }
        groups = registry.allSessions()
    }
    ```
  - `pruneMissing()` 对索引中每个条目调用一次 `inspect`（索引上限 5000 条）：`SessionFileRegistry.swift:473-489`。
  - `discover()` 遍历 Documents、PokiMuse Files 和所有 `LinuxSessions/*/workspace`，对每个候选文件再 `inspect`：`SessionFileRegistry.swift:554-632`（599-601）。
  - `inspect` 对**每个文件**都重新计算 `roots(for: source)`；`.muse` 的 roots 每次都会重新枚举 LinuxSessions 目录并对每个 workspace 做一次 canonicalURL：
    `SessionFileRegistry.swift:692` `for root in roots(for: source) {`
    `SessionFileRegistry.swift:719-733`：
    ```swift
    private func museRoots() -> [ConfinedRoot] {
        var roots = canonicalRoots(workspaceRoots)
        if let sessionsRoot = sessionWorkspacesRoot {
            let children = (try? fm.contentsOfDirectory(at: sessionsRoot, includingPropertiesForKeys: nil, options: [])) ?? []
            for child in children {
                ...
                guard let canonical = try? PathConfinement.canonicalURL(for: standardized, fileManager: fm) else { continue }
    ```
  - `canonicalURL` 本身逐组件调用一次 `destinationOfSymbolicLink`（每层一次 syscall），并逐组件拼接字符串（O(depth²)）：`SandboxPath.swift:176-197`。
  - 列表每一行在构造时也调用一次 `safeURL` → `inspect`：`SessionFilesView.swift:137` `fileRow(entry, url: registry.safeURL(for: entry))`，`SessionFileRegistry.swift:404-406`。
  - `record()` 在锁内对每个路径做一次线性查找 `entries.firstIndex`，即 O(paths × entries)：`SessionFileRegistry.swift:204,320,429`。
  - 每次变更都重新编码并原子写整个 `index.json`（最多 5000 条）：`SessionFileRegistry.swift:513-524`。
- 根因：索引层把"每个文件"当作独立操作，没有缓存根目录集合与规范化结果；API 是同步的，视图直接在 `onAppear` / body 里调用。
- 影响面：文件页首次打开与下拉刷新、预览/删除、每次 Muse 工具写文件后的 `recordMuseWorkspaceChanges`（后台线程）、以及 `SessionFilesView` 每行渲染。设会话数 S、索引条目 N、文件数 M、路径深度 D，一次打开文件页的规范化成本约 O((N + M) × S × D) 次 syscall；1000 个文件、100 个会话、深度 8 即百万级 syscall，全部压在 main 上，可造成明显卡顿甚至看门狗风险。
- 修复方案：
  1. 在 `SessionFileRegistry` 内缓存 `[ConfinedRoot]`（按根目录 mtime 失效），一次操作只算一次，`inspect` 接受已算好的 roots。
  2. `record` / `recordMuseWorkspaceChanges` 用 `[String: Int]`（`sessionID|path` → index）代替每次线性查找。
  3. 视图层把 `pruneMissing` / `discover` 放到 detached 任务，完成后回主线程更新 `groups`；`fileRow` 的 `safeURL` 在 reload 时批量算好并放进展示模型，而不是每行每帧重算。
  4. `saveLocked` 改为防抖/增量写盘（合并 500ms 内的多次变更）。
- 验证方式：
  - 单测：临时目录造 100 个 session workspace + 1000 个文件，measure `discover` 与 `record` 的耗时；给 `canonicalURL` 注入计数器，当前应为 O(files × sessions)，修复后应为 O(sessions + files)。
  - 真机：Instruments › Time Profiler + File Activity 打开文件页，看 main thread 上 `destinationOfSymbolicLink` / `canonicalURL` 的采样占比。

### E10-F2 Muse 思考/命令输出流式追加为 O(n²)，且每个 delta 都触发整条时间线重算与重绘

- 严重级别：P2
- 位置：
  - `native/ios-app/Poki/Modes/MuseSandboxRuntime.swift:113-121,264-280,305-313,394-397`
  - `native/ios-app/Poki/Modes/MuseSandboxStatusBar.swift:339-350`
  - `native/ios-app/Poki/Modes/MuseSandboxExecutionChainView.swift:28-52,139`
  - `native/ios-app/Poki/Modes/MuseSandboxTimelineView.swift:247-252`
  - `native/ios-app/Poki/Chat/PiLoop.swift:719-723`
  - `native/ios-app/Poki/Modes/MuseSandboxTools.swift:303-314`
- 证据：
  - 每个思考 delta 都把已累积的整段文本复制一遍：`MuseSandboxRuntime.swift:270`
    ```swift
    timeline[last].thinkingText = Self.bounded(timeline[last].thinkingText + delta, limit: Self.maxThinkingCharacters)
    ```
  - `bounded` 先对整串做 `raw.count`（字形计数，O(n)）：`MuseSandboxRuntime.swift:394-397`。
  - 命令输出同理：`MuseSandboxRuntime.swift:311-312`
    ```swift
    let merged = timeline[index].output.isEmpty ? clean : timeline[index].output + "\n" + clean
    timeline[index].output = Self.bounded(merged, limit: Self.maxOutputCharacters)
    ```
  - 卡片头部每帧重新数字形：`MuseSandboxTimelineView.swift:248` `Text(verbatim: item.countLabel)`；`count` 就是 `thinkingText.count`（`MuseSandboxRuntime.swift:113`）。
  - `groups` 在 body 里通过多个 computed property 反复重算（每个 O(timeline)）：`MuseSandboxExecutionChainView.swift:28-52,139`。
  - 每个思考 delta 都从 PiLoop 跳到 MainActor：`PiLoop.swift:719-723`。
  - 每行输出都从 shell 回调跳到 MainActor：`MuseSandboxTools.swift:303-314`。
- 根因：把"追加文本"实现成不可变字符串的整串拼接，并在同一 `@Observable` 对象上高频变更，导致视图全量失效；视图层又把 O(n) 的分组/计数放在 body 里而不是缓存。
- 影响面：Muse 模式下每次深度思考与长命令输出（聊天内联面板 `MuseSandboxStatusBar` + 终端 `MuseLinuxSandboxView`）。以 20k 字符上限、5 字符 delta 计，单段思考约 4000 次更新，累计约 4000 × 10k = 4×10^7 字符拷贝与同等数量字形计数，外加 4000 次整条时间线视图求值。
- 修复方案：
  1. `thinkingText` / `output` 改为原地追加（`reserveCapacity` + `append` 或用可变缓冲），只在 UI 读取时截断；`bounded` 用缓存的长度或 `utf8.count`，不要每次 `count`。
  2. 计数在写入时增量维护（`+= delta.count`），卡片直接读缓存值。
  3. delta 合批：每 16-50ms 合并一次（或按行），避免每个 token 都触发 Observation 失效。
  4. `groups` 在 items 变化时缓存（可复用 ChatView 的 `TranscriptLayoutCache` 思路），`onChange(of: groupTokens)` 的比较也放进缓存。
- 验证方式：
  - 单测：构造 20k 字符思考文本，按 5 字符 delta 调 `appendThinking`，测总耗时并在 1k/5k/10k/20k 上画曲线；当前应近似二次曲线。
  - Instruments：Time Profiler 观察 `appendThinking` 与 `MuseSandboxExecutionChainView.body`。

### E10-F3 回答文本每次求值都重跑断词与纯文本提取，长 token 逐字符构造 AttributedString

- 严重级别：P2
- 位置：`native/ios-app/Poki/Chat/MessageBubble.swift:604-672,743-753,756-802,804-822,872-880`
- 证据：
  - `WrappedAnswerText.body` 每次求值都调用 `breakable` 与 `plain`：`MessageBubble.swift:747-751`
    ```swift
    Text(AnswerTextBreaker.breakable(content))
        ...
        .accessibilityLabel(Text(verbatim: AnswerTextBreaker.plain(content)))
    ```
  - `breakable(AttributedString)` 逐 run 重建字符串；token 超过阈值时逐字符新建 `AttributedString` 并 `mergeAttributes`：`MessageBubble.swift:804-822`（814-818）。
  - `isBreakableRunCharacter` → `isCJK` 对每个字符遍历 unicodeScalars：`MessageBubble.swift:760-774`。
  - 代码块每帧两次 `components(separatedBy:)`：`MessageBubble.swift:609-610,872-880`。
- 根因：纯函数没有缓存且被放在 body 里；`AttributedString` 的逐字符重建成本高。
- 影响面：所有含长 URL/路径/base64/代码的助手回答与含中文的普通回答；每次聊天重绘（新消息、滚动状态、输入、键盘）都会重跑。
- 修复方案：按 `AttributedString`（或源字符串 + 版本）缓存 `breakable` / `plain` 结果，或在 `AnswerBlocks` 生成 Block 时一次性预处理；`isCJK` 改用 `Unicode.Scalar.Properties` 或预计算区间；代码块行数在 `AnswerBlocks` 阶段算一次并随 Block 带出。
- 验证方式：单测 measure 10k 字符回答上的 `breakable` 耗时；SwiftUI Instruments 的 View Body 计数。

### E10-F4 回答缓存以全文为 key 持有大型 AttributedString，单条无大小上限

- 严重级别：P2
- 位置：`native/ios-app/Poki/Chat/MessageBubble.swift:126-143,362-386`
- 证据：`AnswerMarkdown.cache[source] = result`、`AnswerBlocks.cache[source] = result`；只有到 300 条才淘汰最旧的 50 条；单条值是一整个回答的 AttributedString（已剥离 presentationIntent，但仍带字体/颜色属性）或 `[Block]`：`MessageBubble.swift:129-143,371-386`。
- 根因：以完整源文本为 key，既不共享也不限制单条大小；长回答、工具结果、多个近似文本会各占一条。
- 影响面：长会话、长回答、反复重开的会话；300 × 平均 20 KB 源文本即可达数百 MB 级别的潜在峰值（AttributedString 通常比源文本大数倍）。实际峰值取决于使用情况。
- 修复方案：加 LRU + 总字节预算（例如 8 MB），或只缓存最近可见的 N 条；以文本 hash + 长度作为 key，或对超过阈值的文本不缓存。
- 验证方式：单测循环渲染不同长度回答，统计缓存总字符数；Instruments › Allocations 观察峰值。

### E10-F5 每次会话条目变更都在主线程做 O(n) 深比较与数组共享/复制

- 严重级别：P2
- 位置：`native/ios-app/Poki/Chat/ChatModel.swift:371-376,632-635`；`native/ios-app/Poki/Sessions/SessionStore.swift:777,826-852,1144-1166`
- 证据：
  - `entries` 的 `didSet` 每次都 `persist()`：`ChatModel.swift:371-375`。
  - `save(chat:)` 里两次全量比较：`SessionStore.swift:830-831` `savedChatRevisions[...] == chat.entriesRevision` 与 `session.entries != chat.entries`，`SessionStore.swift:850` `guard session != saved else { return }`。
  - 同一处 `session.entries = chat.entries` 与 ChatModel 共享缓冲区，下一次 ChatModel 变更会触发整个数组的 COW 复制：`SessionStore.swift:833`。
  - `put()` 每次线性查找：`SessionStore.swift:1154` `sessions.firstIndex(where: { $0.id == session.id })`。
- 根因：用"每次变更全量比较 + 保存"代替脏标记/增量更新。
- 影响面：长会话（几百条 entry）中每个 plan step、note、问题、工具步骤都会触发；与 Muse 流式叠加时更明显。
- 修复方案：`save(chat:)` 只比较 `entriesRevision`（`savedChatRevisions` 已存在），不再深比较 `entries`；`put` 用 id→index 字典；避免把 `chat.entries` 直接共享给 `SavedSession` 后又被 ChatModel 修改（例如只在真正需要写盘时做一次快照）。
- 验证方式：单测 measure 1000 条 entry 的 `save` 调用 100 次耗时。

### E10-F6 启动时 AppLog 首次访问同步读取整个日志文件并逐行解析

- 严重级别：P2
- 位置：`native/ios-app/Poki/App/AppModel.swift:289`；`native/ios-app/Poki/Runtime/AppLog.swift:19-24`；`native/ios-app/Poki/LogsUI/LogCenter.swift:48-84,155-175,257-274`
- 证据：
  - `AppModel` 的存储属性 `let log = AppLog.shared` 在 init 时求值：`AppModel.swift:289`。
  - `AppLog.init` 同步调用 `store.recentLines(limit:)`：`AppLog.swift:19-24`。
  - `LogCenter.recentLines` 用 `queue.sync` 读整个 `poki-log.txt`（默认上限 2 MB），split 出全部行再取最后 600 行：`LogCenter.swift:155-175`。
  - `LogCenter.init` 还在主线程做目录枚举与 reconcile：`LogCenter.swift:48,65-84,257-274`。
- 根因：把"读日志尾部"实现成读全文件；并在 main 上 `queue.sync`。
- 影响面：每次冷启动（`PokiApp.swift:65` `let model = AppModel()` 在启动关键路径上）。2 MB 文件约 2-4 万行，产生完整 String + 行数组分配。
- 修复方案：从文件尾部按块读取直到凑够 600 行；`LogCenter` 的初始化与 reconcile 移到后台队列；`AppLog` 的初始行可以异步填充。
- 验证方式：放一个 2 MB 的 `poki-log.txt`，对比 `StartupLog` 的 `first_frame_ms`（`App/StartupLog.swift:60-71`）前后差异；或单测 measure `recentLines`。

### E10-F7 上下文归档在主 actor 上同步编码、写盘、读盘

- 严重级别：P2
- 位置：`native/ios-app/Poki/Chat/ChatModel.swift:1307-1339,1349-1368`；`native/ios-app/Poki/Context/ContextArchiveStore.swift:47-60,85-93`
- 证据：`compactContext` / `restoreContextArchive` 都在 `@MainActor class ChatModel` 上；`ContextArchiveStore.save` 在调用线程上 `JSONEncoder` 编码整个 archive 后 `data.write(to:)`；`load` 用 `Data(contentsOf:)` + decode。archive 含有压缩前的完整 transcript（数百 KB 到 MB 级）：`ContextArchiveStore.swift:47-60`。
- 根因：归档 IO 与编码没有移出主 actor。
- 影响面：手动压缩、自动压缩（`prepareSend` 前）、恢复归档时的一次性卡顿；压缩本身 `ContextCompactor.summary` 也在主线程跑完整 transcript。
- 修复方案：编码/写盘/读盘放到 detached 任务，完成后回主线程更新 `contextArchives` / `contextCompaction`；`encoder` / `decoder` 做成 static 常量。
- 验证方式：构造 1 MB archive，measure save/load 在主线程上的耗时。

### E10-F8 每次视图求值都重新估算整段 transcript 的 token 数

- 严重级别：P2
- 位置：`native/ios-app/Poki/Chat/ChatModel.swift:1258-1262`；`native/ios-app/Poki/Chat/ChatView.swift:211-216`；`native/ios-app/Poki/Context/ContextBridge.swift:8-28`；`native/ios-app/Poki/Context/TokenUsage.swift:99-101`
- 证据：`contextUsedTokens` 在 `lastContextTokens == 0` 时调用 `estimatedContextTokens(loop.messages)`，它把每条 `AgentMessage` 转成 `ContextMessage`（拼接字符串）再逐 scalar 计数；`ChatView` 在 body 里通过 `ContextUsageText.menuTitle(usedTokens: chat.contextUsedTokens, ...)` 读取。
- 根因：把 O(transcript) 的估算放在 computed property 里，而它被 body 直接读取。
- 影响面：新会话首条消息发出到第一次 usage 回报之间、恢复了没有 `contextUsage` 的会话、压缩后；期间每次 body 求值（滚动、输入、键盘）都 O(transcript)。
- 修复方案：缓存估算值（按 `loop.messages.count` / 最后 id 失效），或在 view 之外计算并发布。
- 验证方式：在 `estimatedContextTokens` 打 signpost，滚动与输入时统计调用次数与总耗时。

### E10-F9 Muse 静态资源处理器每次请求都整文件读入，Range 请求也整读再切片，且 reload 禁用缓存

- 严重级别：P2
- 位置：`native/ios-app/Poki/Modes/MuseAssets.swift:136,146-155,218-245`；`native/ios-app/Poki/Modes/MuseWebView.swift:101,109`
- 证据：
  - `MuseAssets.swift:136` `guard let fileURL = store.fileURL(for: target), let full = try? Data(contentsOf: fileURL) else { ... }`
  - Range 分支在整文件读入后切片：`MuseAssets.swift:146-155` `body = full.subdata(in: range)`。
  - scheme handler 没有任何缓存：`MuseAssets.swift:218-245`。
  - WebView 每次 reload 都用 `.reloadIgnoringLocalCacheData`：`MuseWebView.swift:101,109`。
- 根因：静态资源按请求重读，未利用 WebKit 缓存，也未按 Range 做流式读取。
- 影响面：Muse Web UI 约 2.5 MB（`index-*.js` 795 KB，三个 dragon mp4 共约 1 MB）；每次打开或刷新 WebView 都全量重读；视频 Range 请求每个都读整个文件。
- 修复方案：按 URL 缓存 `Data`（或 mmap），Range 用 `FileHandle` 只读区间；对非 `index.html` 资源允许默认缓存（去掉 reloadIgnoringLocalCacheData 或只对入口禁用）。
- 验证方式：在 scheme handler 里计时并统计读取字节数；打开一次 WebView 观察总读取量。

### E10-F10 Linux 命令执行器的逐行收集无上限，长输出命令内存峰值不受控

- 严重级别：P2
- 位置：`native/ios-app/Poki/Linux/LinuxShellExecutor.swift:151-165,232-234`
- 证据：
  ```swift
  let lineLock = NSLock()
  var collectedLines: [String] = []
  ...
  lineCallback: { line, _ in
      lineLock.lock()
      collectedLines.append(line)
      lineLock.unlock()
      onLine?(line)
  }
  ```
  （`LinuxShellExecutor.swift:151-165`）
  只在超时分支才 joined（`232-234`）。最终结果另有 `outputLimit` 截断（`LinuxSandbox.swift:580-587,694-701`），但行缓冲不受它约束。
- 根因：为"超时也能报告已产生的输出"保留了全部行，没有上限。
- 影响面：`yes`、`find /`、编译输出、死循环打印等命令在超时（最长 180-300s）前的内存峰值可达数百 MB，可能被 iOS 杀掉（这是本范围里最接近 P0 的风险来源）。
- 修复方案：只保留环形缓冲（例如最后 N 行或最多 64 KB），与 `outputLimit` 一致。
- 验证方式：`shell_execute` 跑 `seq 1 5000000`，Instruments › Allocations 观察峰值。

### E10-F11 备份页在主 actor 上遍历、读取并哈希全部沙箱文件，再整包 JSON 编码

- 严重级别：P2
- 位置：`native/ios-app/Poki/Backup/PokiMuseBackupService.swift:66,81-107`；`native/ios-app/Poki/Backup/BackupSandbox.swift:73-110`；`native/ios-app/Poki/Backup/PokimuseBackupView.swift:121,184-189`
- 证据：
  - `PokiMuseBackupService.swift:66` `@MainActor final class PokiMuseBackupService`。
  - `makePayload` 在主 actor 上调 `BackupSandbox.scan`：`PokiMuseBackupService.swift:81-94`；scan 对每个文件 `Data(contentsOf:)` 并算 SHA-256（最多 500 个文件、单文件最多 64 MB）：`BackupSandbox.swift:73-110`（95-104）。
  - 备份页 `.onAppear { refresh() }` 立即调用 `currentSummary()`：`PokimuseBackupView.swift:121,184-189`。
- 根因：文件遍历、哈希与 JSON 编码都在主 actor 上执行。
- 影响面：打开设置里的备份页即卡住；导出时还包括最多 8 MB base64 内容的整包编码（`BackupSandbox.swift:30,103-106`）。
- 修复方案：scan/hash/encode 移到后台任务，主线程只做 UI 状态更新；摘要按需/防抖刷新。
- 验证方式：Documents 放 200 个文件，计时从进入备份页到首帧可交互。

## 可优化点（非 bug）

1. `ChatView` 的 `TranscriptLayout` 与 `ShownEntriesCache` 在每次 entries 变化时全量重建（`ChatView.swift:740-779,784-813`）；可做增量布局，只处理新增/变化的尾部。
2. `HomePage` 在对话中也常驻视图树（`ChatView.swift:189-199`），每次状态变化都被求值；可评估用更轻的占位或延迟重建减少每帧开销。
3. `MuseSandboxChainExpansionStore` 每个 group 都重新读一遍 UserDefaults 字典（`MuseSandboxExecutionChain.swift:310-314,337-339`）；一次 body 是 O(groups × dictionary)。
4. `SandboxTerminalModel.lines` 无上限（`SandboxTerminalView.swift:21,44-60`）；长会话终端可无限增长。
5. `FilePreview` 对图片用 32 MB 上限整读再解码（`FilePreview.swift:14,47-50`）；解码后的位图峰值远大于 32 MB，可先降采样。
6. `BackupSandbox.scan` 为 size/sha 读取每个文件的全部内容（`BackupSandbox.swift:95`），即使不包含内容。
7. `ModeModels.requestsSandbox` 每次调用都编译一次正则（`ModeModels.swift:134-137`）；静态化即可。
8. `AnswerMarkdown.stableInline` 每次 `Array(source)` 复制整行（`MessageBubble.swift:249`）；可直接遍历字符序列。
9. `PiLoop` 每次 prompt 都对图片做 base64（`PiLoop.swift:758`）；同一图片多次发送可缓存。
10. `ContextArchiveStore` 每次 save/load 都新建 JSONEncoder/Decoder（`ContextArchiveStore.swift:85-93`）。

## 跨范围线索（交给全局审计）

1. **Voice**：实时语音期间每帧截图 JPEG → base64（`Voice/VoiceScreen.swift:34-62`，`Voice/VoiceModel.swift:4525,4551-4552`）；不在我的范围，但与 base64 和主线程有关，建议负责 voice 的专家复核。
2. **运行时/并发**：`InProcessWDA` 用 `DispatchQueue.main.sync` 读写剪贴板（`Runtime/InProcessWDA.swift:303,316`）；若路由回调可能在 main 上执行就会死锁。
3. **持久化/IO**：`SettingsVault.watch` 在每次 UserDefaults 变更后 1 秒做一次 Keychain 读 + 写（`App/SettingsVault.swift:94-112`），而 `SessionStore.clients` 每次客户端事件都写 UserDefaults（`Sessions/SessionStore.swift:486-495`）；高频事件下 Keychain IO 频繁。
4. **启动/列表**：`SessionStore.startBackgroundLoad` 每批 20/50 个文件解码后都 `sessions.sort`（`Sessions/SessionStore.swift:570-667`）；属于启动路径的次要项，可改为全部加载后一次排序。
