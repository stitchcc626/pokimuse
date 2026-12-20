# 独立审计报告：PokiMuse 0.3.0-alpha（UI 密度 / 浮层避让 / 执行链路 / 会话文件 / 沙箱技能插件 / 图标）

- 审计日期：2026-12-20
- 审计角色：独立代码/项目审计智能体（只读；唯一写入即本文件）
- 审计范围：`D:\workspaces\deepseekworkspace\pokimuse` 工作区当前未提交改动（`git status --porcelain` 共 38 项：27 个已修改跟踪文件 + 11 个未跟踪新文件），基线 HEAD `164c7bc`，对照任务卡 G1–G12。
- 方法：逐文件阅读 diff 与新增源文件/测试；静态人工核对类型、重载、可见性、actor 隔离、SwiftUI 状态与线程；核对资源生成与忽略规则；比对版本/文档/本地化。未运行编译、XCTest、PokiUITests 或真机。

## 1. 结论（初轮；已由第 6 节复核更新）

**初轮：P0 = 1，P1 = 3，P2 = 12。当前不可发布。**  
**复核（第 6 节）：P0 = 0；P1 = 1（新增 P1-4，主线程全量工作区快照）；P2 未关闭 12 项（其中 3 项部分修复）。暂不建议发布，待 P1-4 处置与 WSL 构建/XCTest 证据。**  
**终审（第 7 节）：P0 = 0，P1 = 0；P1-4、P2-13 与 P2-3/P2-9 残留均已关闭；P2 未关闭 9 项（P2-1、2、4、6、7、8、10、11、12，均为已知限制/文档待回填）。静态审计结论：可发布（附未验证项）。**

- P0-1 是确定性的 Swift 编译错误（`PluginMuseInstall.describe` 是 `@MainActor` 隔离，`MuseSandboxTools.runPluginInstall` 在非隔离上下文同步调用且没有 `await`）。CI/本机构建会直接失败；本机 `dist/` 目前仍只有 0.2.4-alpha 产物、无 `build/pokimuse-xcodebuild.log`，本轮尚无任何构建通过证据。
- P1-1 后台线程发送 `SessionFileRegistry.didChangeNotification`，`SessionFilesView.onReceive` 直接在回调里改 `@State`/读 `@MainActor` 的 `SessionStore`，构成主线程违规与数据竞争。
- P1-2 G8 核心语义缺陷：所有会话共用 `muse-mode` 工作区，`recordMuseWorkspace` 把整个工作区的**全部**文件都记到当前会话名下，且索引键为 `sessionID|path`，导致同一文件在多个会话下重复出现、跨会话归属错误。
- P1-3 0.2.4 红线风险：`SessionFileRegistry` 把位于 iSH fakefs 宿主存储内的 legacy `LinuxRootfs/data/var/poki/workspace` 也列为 `.muse` 可索引根，Files 页的删除走宿主 `FileManager.removeItem`，绕开 libfakefs 的 `meta.db` 元数据与 `LinuxFakefsMetadata.removePath`；“workspace fakefs 数据保护”路径存在被重新打开的风险（若该 legacy 根已完全不被 guest 使用则可降为 P2，但代码与注释都把它当作有效根）。
- 其余 G 项总体实现到位、测试与文案大体同步；G6 的“正文可视高度提升 30%~50%”与所有 UI/真机行为均未验证；G10 的 0.3.0 Release/实现文档尚不存在，3 处 User-Agent 仍为 `0.2.4-alpha`。

## 2. 逐项需求核对表

| 需求 | 状态 | 主要文件/行为 | 说明 |
| --- | --- | --- | --- |
| G1 顶部浮层避让 | 静态实现，待真机 | `Chat/ChatView.swift:136-139, 175-176, 200-211, 834-840, 898-901, 933-944, 986` | `topContentInset` 在 iOS 26 固定 96、旧系统 12；`onScrollPhaseChange` 回调 `phase != .idle` 驱动 `isScrolling`，顶部栏 opacity/命中/无障碍同步隐藏，`.onDisappear` 复位；`SessionsView` 复用 `ChatTranscript` 使用默认值不受影响。风险：96 是硬编码常量而非按实际栏高测量；iOS 26 的 `safeAreaBar` 与额外 96pt 是否双重留白需真机确认。 |
| G2 执行链路分组折叠 | 已实现（静态），有 P2 | `Modes/MuseSandboxExecutionChain.swift`、`MuseSandboxExecutionChainView.swift`、`MuseSandboxRuntime.swift`、`MuseSandboxStatusBar.swift`、`MuseSandboxTimelineView.swift` | `turnToken` 在 `startThinking` 时每轮重置，thinking/command 卡片共享；分组行“深度思考 N · 工具 M ▸”，展开后单行明细（名称、耗时、绿/红/灰状态点），点击再看完整文本；按 `sessionID|turnToken` 持久化展开状态；全部展开/全部收起。见 P2-1/P2-2。 |
| G3 上下文用量条按需展开 | 已实现（静态） | `Context/PokimuseContextView.swift:5-13, 22-54, 57-82, 111-120`；`Chat/ChatViewDensity.swift` | 纯规则 `ContextUsageVisibility.showsExpanded`：详细视图恒展开，精简视图为细进度条+图标，`fraction >= 0.60` 自动展开，点击手动展开；未超出时手动展开不可再收回（可接受）。 |
| G4 沙箱卡仅执行中显示 | 已实现（静态），有 P2 | `Modes/MuseSandboxStatusBar.swift:99-142, 193-314`；`PokiUITests/MuseSandboxLiveUITests.swift` | 空闲折叠为单行“Muse 沙箱 ▴”；点击展开完整卡（就绪/路径/终端胶囊）；再点主区打开终端；运行中恒为完整卡并隐藏收起按钮；新活动到来与模式切换会复位 `idleExpanded`。见 P2-2。 |
| G5 视图开关 | 已实现（静态） | `Chat/ChatViewDensity.swift`；`Chat/HomeView.swift:296-300, 348-368` | key `poki.chat.viewDensity`，默认 `.detailed`，两菜单项“详细视图/精简视图”，`@AppStorage` 全局共享到用量条与沙箱条。入口在“快捷操作”二级菜单内（非顶层可见按钮），发现性一般但功能满足。 |
| G6 指标 | 部分验证 | 同上 | 折叠后每组一行结构与高度缩小、精简视图空闲隐藏链表面板均已实现；**没有**“正文可视高度提升 30%~50%”的实测/截图证据；聊天内联链路只取最近 60 条（完整历史在终端），细节在终端不丢。30%~50% 指标标记未验证。 |
| G7 沙盒全权限 + 技能/插件自建安装 | 实现，未运行验证；插件安装工具被 P0-1 阻断 | `Modes/MuseSandboxTools.swift:61-75, 142-192, 412-745`；`Chat/Harness/PromptSkills.swift`；`Plugins/PluginMuseInstall.swift`；`Harness/Harness.swift:300-306, 353-379` | 基础 10 工具、elevated 14 工具；file_read/write/edit 对任意绝对 guest 路径走 shell（`..` 拒绝，`/var/poki/system` 仅 elevated 直通）；skill_install/list/remove、plugin_install/list/enable；技能/插件文本以 low-priority 注入 Poki 与 Muse（每会话上限 24,000 字符，标签中和）。全 root、apk 安装、后台进程仅见于提示词声明，未实测。 |
| G8 新增“文件”Tab | 部分实现，有 P1 | `App/PokimuseTabBar.swift`、`App/PokiApp.swift:306-319`、`Sandbox/SessionFileRegistry.swift`、`Sandbox/SessionFilesView.swift` | 4 Tab 顺序 Chat/Files/Senses/Settings；`SessionFileEntry/Group` 索引持久化（原子写、容错、锁）；预览/分享/删除/搜索/分组/空态；敏感名过滤（镜像 `AppFileStore.isSafeEntryName`）、路径规范化、符号链接拒绝、来源根限定、时间窗归属。见 P1-1/P1-2/P1-3、P2-6/P2-11。 |
| G9 多智能体并发 + 独立审计 | 审计满足；并发未见记录 | 本报告 | 本审计即独立审计。其他智能体分工与并发记录未在本工作区留痕，无法核实。 |
| G10 收尾 0.3.0-alpha / build 6、IPA、推送、Release、文档 | 部分完成 | `native/ios-app/VERSION:1`、`project-base.yml:25-26`、`tools/pokimuse-build/build-ipa.sh:73` | 三处版本号均为 `0.3.0-alpha` / build `6`（`POKIMUSE_BUILD_NUMBER:-6`）。**未完成**：`docs/releases/0.3.0-alpha.md`、`docs/merge/IMPLEMENTATION-0.3.0-alpha.md` 均不存在；3 处 User-Agent 仍写 0.2.4-alpha；`dist/` 无 0.3.0 产物；推送/Release 未发生。 |
| G12 应用图标替换 | 已实现（资源已核验），文档有 P2 | `tools/pokimuse-build/pokimuse-icon-1024.png`、`make-assets-linux.py:17-52`、`make-assets-fallback.py` | 源图 1024×1024、24bpp RGB；`make-assets-linux.py` 已删除旧 PM 绘制逻辑，改为读取源图居中裁剪/缩放到 1024，并同步生成 `PokiIcon`（192）与 `PokiWidgets/AppIcon`；`make-assets-fallback.py` 直接复制源图。当前工作区已生成的 `Poki/Assets.xcassets/AppIcon.appiconset/icon-1024.png`、`PokiIcon.imageset/icon@3x.png`、`PokiWidgets/.../icon-1024.png` 时间戳 2026-12-20 07:40，App 图标与源图 SHA-256 完全一致（`D4EF8AAD…C1C2D7`），且这些 xcassets 被 `.gitignore` 忽略。见 P2-4/P2-5。 |

## 3. 发现列表

### P0-1（阻塞）非隔离异步上下文中同步调用 `@MainActor` 的 `PluginMuseInstall.describe` — 编译失败
- 级别：P0（编译失败 / 发布阻塞）
- 位置：`native/ios-app/Poki/Modes/MuseSandboxTools.swift:515`；`native/ios-app/Poki/Plugins/PluginMuseInstall.swift:7-8, 35-51`
- 问题：`PluginMuseInstall` 整个被声明为 `@MainActor enum`（第 7-8 行），其静态方法 `describe(_ outcome:)` 也是 MainActor 隔离；`MuseSandboxTools` 是普通 `enum`（`MuseSandboxTools.swift:12`），`private static func runPluginInstall(...) async -> PokiCore.ToolAnswer`（第 499 行）为非隔离上下文。第 512-514 行用 `await MainActor.run { try PluginMuseInstall.install(...) }` 正确跳回主 Actor，但第 515 行 `return success(PluginMuseInstall.describe(outcome))` 又在非隔离上下文同步调用 MainActor 隔离方法且缺少 `await`。
- 证据：Swift 并发隔离规则下，非隔离 async 函数调用 MainActor 隔离的同步方法必须 `await` 或再经 `MainActor.run`；此处无 `await`，必然报 “call to main actor-isolated static method 'describe' in a synchronous nonisolated context / expression is 'async' but is not marked with 'await'”。测试 `SkillPluginInstallTests.swift:191,205` 在 `@MainActor` 类里调用不受影响，所以该错误只在 App 目标编译时暴露（新文件随 `Poki` 目录自动纳入工程）。
- 建议修复：`describe` 只做字符串拼接、不触达 UI；把 `PluginMuseInstall` 的纯格式化方法改为 `nonisolated static func describe(...)`（或单独放进非隔离的 formatter），或在调用点改为 `return success(await MainActor.run { PluginMuseInstall.describe(outcome) })`。修复后重新跑完整 `make-assets` + `xcodegen` + Release 构建。

### P1-1（严重）后台线程发通知，Files 页在通知回调里直接改 `@State` 并读取 `@MainActor` 的 `SessionStore`
- 级别：P1（运行时主线程违规 / 数据竞争，可能偶发崩溃或列表错乱）
- 位置：`native/ios-app/Poki/Chat/ChatModel.swift:2062-2066`；`native/ios-app/Poki/Sandbox/SessionFileRegistry.swift:454-456`；`native/ios-app/Poki/Sandbox/SessionFilesView.swift:50, 233-242`
- 问题：`ChatModel` 在 `Task.detached(priority: .utility)` 里调用 `SessionFileRegistry.shared.recordMuseWorkspace(...)`；该函数最终在 `record()` 末尾调用 `notifyChange()`，即 `NotificationCenter.default.post(name:object:)` 在后台线程执行。`SessionFilesView` 的 `.onReceive(changePublisher) { _ in reload(discover: false) }` 没有切回主线程；`reload` 里 `groups = registry.allSessions()` 是修改 SwiftUI `@State`，并读取 `sessionStore.ordered/session()`（`SessionStore` 是 `@MainActor @Observable`，`Sessions/SessionStore.swift:376-378`）。Combine 的 `NotificationCenter.Publisher` 在发通知的线程投递，闭包在 MainActor 上下文形成但运行时被后台线程调用，属于主线程违规（Main Thread Checker 可捕获；Release 下为未定义行为）。
- 证据：`notifyChange` 全项目只有一个实现（`SessionFileRegistry.swift:454-456`），`record`/`discover`/`remove`/`deleteFile`/`pruneMissing` 都在解锁后直接调用它，没有任何主线程跳转；`ChatModel.swift:2064` 是显式 `Task.detached`。
- 建议修复：（任一或全部）a) `SessionFileRegistry.notifyChange()` 改为 `DispatchQueue.main.async { NotificationCenter.default.post(...) }`，b) `SessionFilesView` 用 `.receive(on: DispatchQueue.main)`/`Task { @MainActor in reload(discover: false) }`，c) `record` 本身保持后台但通知与 `@State` 更新归主线程。另建议 `SessionFilesView` 的 `reload(discover:)` 增加 `@MainActor` 明确性。

### P1-2（严重）共享工作区整树归属当前会话：同一文件会在多个会话下重复出现，G8“按会话区分”失效
- 级别：P1（G8 核心功能错误）
- 位置：`native/ios-app/Poki/Chat/ChatModel.swift:2055, 2062-2066`；`native/ios-app/Poki/Modes/MuseSandboxTools.swift:18`；`native/ios-app/Poki/Sandbox/SessionFileRegistry.swift:206, 253-260, 347`
- 问题：Muse 工具所有调用都使用共享会话名 `MuseSandboxTools.workspaceSession = "muse-mode"`（`ChatModel.swift:2055` 传给 `perform`，`PokiFsRouter` 映射到 `LinuxSessions/muse-mode/workspace`）。每次 `file_write` / `file_edit` / `shell_execute` 完成后，`ChatModel` 在后台调用 `SessionFileRegistry.shared.recordMuseWorkspace(sessionID: conversationID)`，而该函数（`SessionFileRegistry.swift:253-260`）枚举**整个** `LinuxSessions/muse-mode/workspace` 的常规文件并以调用方 `conversationID` 逐个 `record`。索引去重键是 `(sessionID, path)`（`record` 第 206 行、`deleteFile` 第 347 行），因此：会话 A 之后任意会话 B 只要跑过 shell 写操作，工作区里 A 留下的文件、手动终端产生的文件、以前所有会话的文件都会以会话 B 的名义再次入索引；Files 页会在多个会话分组下重复显示同一文件，旧会话也能看到后续会话生成的文件。注释“idempotent and safe”只对同一会话成立。测试 `SessionFilesTests.swift:385-391` 只覆盖了单个会话，未覆盖第二会话。
- 证据：`workspaceSession` 是常量（`MuseSandboxTools.swift:18`）；`recordMuseWorkspace` 无时间窗/无 turn 过滤、无“仅本轮变化文件”限制；`SessionFileEntry.id = sessionID + "|" + path`（`SessionFileRegistry.swift:27`）。
- 建议修复：从根上让 Muse 工具按会话隔离工作区（`PokiFsRouter` 的 session bucket 已支持 `<conversationID>/workspace`，把 `ChatModel` 传给 `MuseSandboxTools.perform` 的 session 改为 `museActive ? sessionID : workspaceSession`，并同步终端/状态条的共享策略）；或至少把 `recordMuseWorkspace` 改成“本轮前后快照 diff + 仅记录 mtime 变化/新增的文件”，并对同路径索引做全局唯一归属（已有条目不被其他会话重新认领）。补一条双会话测试：会话 A 写 a.txt 后，会话 B 执行 `shell_execute` 不得把 a.txt 记到 B 名下。

### P1-3（严重，条件性）Files 页宿主侧删除覆盖 legacy rootfs workspace（iSH fakefs 宿主存储），绕过 0.2.4 fakefs 元数据保护
- 级别：P1（红线“workspace fakefs 数据保护”风险；若确认该 legacy 路径已不被 guest 使用可降为 P2，但当前代码显式将其作为有效可删除根）
- 位置：`native/ios-app/Poki/Sandbox/SessionFileRegistry.swift:146-153, 342-371, 489-492, 630-644`；`native/ios-app/Poki/Sandbox/SessionFilesView.swift:184-198, 253-262`
- 问题：`SessionFileRegistry.convenience init()` 把 `Poki/LinuxRootfs/data/var/poki/workspace` 放进 `workspaceRoots`（注释称 legacy rootfs path）；`museRoots()` 无条件把 `workspaceRoots` 与 `LinuxSessions/<dir>/workspace` 都当作 `.muse` 根；`discover()` 对 `workspaceRoots` 递归收录文件，因此 Files 页会列出并允许删除位于 `LinuxRootfs/data/...` 内的文件。`deleteFile` 的删除是宿主 `FileManager.removeItem(at: info.url)`（第 352 行）。该路径正是 0.2.4 修复的 iSH libfakefs 宿主 `data/` 目录（`docs/merge/IMPLEMENTATION-0.2.4-alpha.md:8-19`：`paths/stats` 元数据与 `data/` 目录必须一致，宿主侧移动整树是此前数据丢失的根因，`LinuxFakefsMetadata.removePath` 才负责同步删 paths/stats）。直接在宿主删 fakefs 内文件会留下悬空 path/孤儿 stat，与 guest 视图和启动 repair 的假设冲突，可能重演 workspace 数据不一致/丢失。
- 证据：`SessionFileRegistry` 默认初始化把 legacy rootfs workspace 放入 `workspaceRoots`；`discover` 第 494-498 行遍历 `workspaceRoots`；`museRoots()` 第 631 行 `canonicalRoots(workspaceRoots)`；`deleteFile` 第 352 行宿主删除。本轮新增的 Files 页把这条删除路径暴露给了 UI（原有关闭的只是 AppFileStore 的文件浏览器，不含 rootfs）。
- 建议修复：从可索引/可删除根中剔除 `LinuxRootfs/data/...` 这类 fakefs 内部路径，仅保留 `LinuxSessions/<session>/workspace`（外部宿主目录，不是 fakefs 元数据管理树）与 visible roots；若必须展示 legacy 文件，用 guest shell（经 iSH/`LinuxFakefsMetadata.removePath`）删除，或仅只读展示。补测试断言 `LinuxRootfs` 下的路径不会被 `record/discover` 接受或 `deleteFile` 删除。

### P2-1 执行链路展开状态只增不减：无清理/裁剪，且每次 `isExpanded` 都重读整个字典
- 级别：P2（长期内存/启动性能）
- 位置：`native/ios-app/Poki/Modes/MuseSandboxExecutionChain.swift:220-296`
- 问题：`entriesKey` 的字典以 `sessionID|turnToken` 为键永久累积（每个模型轮次每展开/收起一次就多一条；每条会话“全部展开/收起”还会写整个字典 + sessionDefaults）。文件中只有 `reset()` 会整体删除，且没有任何生产代码调用；没有按会话删除（会话被删除时不会清理），`expandedTokens` 对每个 token 调用 `isExpanded`，而 `isExpanded` 每次 `loadEntries()` + `loadSessionDefaults()` 各解一次 `UserDefaults` 字典，主线程上 O(n²) 解码。
- 建议：提供 `prune(sessionID:)` / `prune(keeping:)` 并在会话删除或视图 onAppear 时限制最大条目（如 500）与裁剪最旧；`expandedTokens` 一次性加载两个字典后循环；会话默认值只在 `setAll` 时读取。

### P2-2 全屏终端与聊天内联链路使用不同的会话键：展开记忆不一致且终端内跨会话共享
- 级别：P2（体验/持久化语义）
- 位置：`native/ios-app/Poki/Modes/MuseLinuxSandboxView.swift:8, 62-68`；`native/ios-app/Poki/Modes/MuseModeView.swift:13`；`native/ios-app/Poki/Chat/ChatView.swift:244`
- 问题：聊天里 `MuseSandboxStatusBar(activityTitle:sessionID: chat.sessionID)` 以真实会话 ID 记忆展开状态；全屏终端 `MuseLinuxSandboxView(sessionID: MuseSandboxTools.workspaceSession = "muse-mode")` 的 `MuseSandboxExecutionChainView` 永远用 `"muse-mode"`，所以同一轮执行链路在聊天里展开后，进终端又全部折叠；终端里的展开状态会被所有会话共享，且与聊天的键互不相通。而且因为 `muse-mode` 是共享工作区名，若聊天键恰好是 `muse-mode` 也会冲突（当前会话 ID 为 UUID 不会）。
- 建议：把当前会话 ID 通过环境值/参数传给 `MuseModeView`/`MuseLinuxSandboxView`（终端打开源已有 ChatView 上下文），共享同一 `sessionID`；若终端确实想全局记忆，至少与聊天共享同一 session 键并在文档中说明。

### P2-3 新增文案本地化不完整：硬编码中文/英文、`SessionFilesView` 确认框未走 `ModeCopy`；未改 xcstrings（符合要求）
- 级别：P2（i18n 质量）
- 位置：`native/ios-app/Poki/Modes/MuseSandboxExecutionChainView.swift:291`（`Text(verbatim: detail.isEmpty ? "（无输出）" : detail)` 对所有语言显示中文）；`native/ios-app/Poki/Context/PokimuseContextView.swift:81`（`accessibilityLabel("Context usage … percent, …")` 硬编码英文）；`native/ios-app/Poki/Sandbox/SessionFilesView.swift:55-66, 181, 185, 190, 194`（`"Delete \"…\"?"`、`"Delete?"`、`"This file will be removed."`、`Share`/`Delete` 标签直接走 LocalizedStringKey，未用 `ModeCopy`；其中 “This file will be removed.” 与带文件名的标题不在现有 `Localizable.xcstrings` 中，中文用户会看到英文）。
- 证据：`git status` 确认 `Shared/Localizable.xcstrings` 未改动（符合“不应改 xcstrings”）；其余新增文案均用了 `ModeCopy.text(en:zhHans:zhHant:)` 且中文质量整体可接受（如“深度思考 3 · 工具 1”“执行链路”“全部展开/全部收起”“收起”）。
- 建议：将上述字符串统一改成 `ModeCopy.text`（或 `Text(verbatim:)` 包裹），空输出用 `ModeCopy`（如“无输出/No output/無輸出”）；确认框标题/按钮/说明改 `Text(verbatim: ModeCopy.text(...))`，分享/删除用与现有页面一致的 `AppLocalization.text(...)` key。

### P2-4 版本/提示词/文档存在过时描述
- 级别：P2
- 位置与证据：
  - `native/ios-app/Poki/Updates/PokimuseUpdateDownloader.swift:454,487` 与 `PokimuseUpdateService.swift:135` 的 `User-Agent` 仍为 `PokiMuse-Updates/0.2.4-alpha (iOS)`（前轮为随版本更新，本轮漏改）。
  - `native/ios-app/Poki/Chat/Harness/Harness.swift:315` 中 `if museSandbox { parts.append(MuseSandboxTools.instructions) }` 在 `museSandbox` 早退分支 `museSandboxInstructions`（第 293 行）之后是死代码（历史遗留，不影响功能但易误读）；更实质的是 `native/ios-app/Poki/Modes/ModeModels.swift:218` 自动模式选择提示仍写“only shell_execute, file_read, file_write and file_edit work inside /var/poki/workspace”，与现在 10/14 工具、全 guest 路径权限矛盾。
  - `MuseSandboxTools.swift:110, 122, 133` 的 `file_read/file_write/file_edit` 工具描述仍称只能访问沙盒根并把其他路径推给 `shell_execute`，与新的任意 guest 路径行为矛盾（模型看到的 schema 说明会误导）。
  - `tools/pokimuse-build/README.md:80` 仍写“新图标由脚本重新绘制，pokimuse-icon-1024.png 是已生成的捆绑副本”；`docs/merge/BRANDING.md:5` 仍写“图标与启动图：由 make-assets-linux.py 原创新绘（渐变底、PM 字母标）”——现已改为用户提供图源，来源/授权表述需更新（品牌合规）。
  - G10：`docs/releases/0.3.0-alpha.md`、`docs/merge/IMPLEMENTATION-0.3.0-alpha.md` 不存在；`dist/` 最新仍是 `PokiMuse-0.2.4-alpha.ipa`。
- 建议：同步 3 处 UA；更新工具 schema 描述与自动模式提示；“旧 four tools”文案一并清理；更新 README/BRANDING；补齐 0.3.0 release/implementation 文档并记录未验证项。

### P2-5 构建脚本仅在图标文件缺失时才生成资源：换新源图后复用旧构建树会静默沿用旧图标
- 级别：P2（构建可复现性）
- 位置：`tools/pokimuse-build/build-ipa.sh:30-37`
- 问题：`if [ ! -f native/ios-app/Poki/Assets.xcassets/AppIcon.appiconset/icon-1024.png ]; then … fi`。`Assets.xcassets` 被 `native/ios-app/.gitignore:1,3` 忽略，生成的 `icon-1024.png` 会长期留在工作树；本轮 `pokimuse-icon-1024.png` 已更换，只要旧生成物还在，脚本不会重生成，IPA 会继续带旧 PM 图标。当前工作区 07:40 已手动重新生成且 `AppIcon`/`PokiIcon`/`PokiWidgets` 三处均与源图一致（本次已验证），但这只是人工步骤，并非脚本保证；其它机器/后续换图同样有风险。
- 建议：无条件运行 `make-assets-linux.py`（或至少比较源图与生成图的 SHA-256/mtime，不一致则重新生成），并在构建日志打印图标哈希；文档写明资源生成步骤。

### P2-6 Files 页在主线程同步做全量发现，且注册表对每个文件重复枚举根目录
- 级别：P2（性能/卡顿）
- 位置：`native/ios-app/Poki/Sandbox/SessionFilesView.swift:49, 114, 233-242`；`native/ios-app/Poki/Sandbox/SessionFileRegistry.swift:419-423, 454-456, 465-543, 595-644`
- 问题：`SessionFilesView.onAppear`、下拉刷新均同步调用 `registry.pruneMissing()` + `registry.discover(sessions:)` + `allSessions()`；`discover` 递归遍历 `LinuxSessions` 下每个 workspace、legacy workspace、Documents、PokiMuse Files 的全部常规文件，每个候选还给 `inspect` 调用，而 `inspect` 里的 `roots(for: .muse)` → `museRoots()` 每次都会 `contentsOfDirectory(LinuxSessions)` + 对每个子目录 `canonicalURL`（解析符号链接）。文件多时是 O(文件数 × 会话目录数) 的磁盘元数据调用，直接阻塞主线程；`recordMuseWorkspace` 在每次写/编辑/执行后也在后台做整树扫描（见 P1-2）。
- 建议：首次加载和刷新放到后台 actor/队列，完成后再切主线程赋值；`discover` 每次构建一次 roots 快照（不变式内缓存）；`recordMuseWorkspace` 改为按本轮写路径或快照 diff 增量记录。

### P2-7 guest 路径 file_write 把整段 base64 放进单条 shell 命令参数，大文件有长度/ARG_MAX 风险
- 级别：P2（功能健壮性，未实测）
- 位置：`native/ios-app/Poki/Modes/MuseSandboxTools.swift:705-728`
- 问题：`writeGuestTextFile` 把 `content` 做 base64 后拼入 `printf '%s' '<b64>' | base64 -d > 'path'` 交给 `LinuxSandbox.shared.run`；`content` 上限 4 MB（`maxTextFileBytes = 4*1024*1024`，第 36 行），base64 后约 5.3 MB 作为 argv 传给 guest shell。iSH/内核/`/bin/sh -c` 的 argv/环境长度可能存在上限，大文件写入 guest 路径（如 `/etc`、`/root`、`/usr`）可能直接失败；同时整段内容进入命令字符串与可能的内存拷贝。
- 建议：改为经 stdin 或先写宿主临时文件再在 guest 内 base64 -d，或限制 guest 路径 file_write 的大小并给出明确错误；加一条中等大小（如 1–4 MB）guest 写入测试（若工具链可跑）。

### P2-8 安装 prompt skill 数量多时可能挤掉用户既有 recorded skill
- 级别：P2（数据保留）
- 位置：`native/ios/PokiCore/Sources/PokiCore/Routines.swift:772, 944-947`；`native/ios-app/Poki/Chat/Harness/PromptSkills.swift:234-248`
- 问题：`SkillStore.save` 在超过 `maxSkills = 200` 时调用 `trim(&f.skills, to: 200, keeping: \.isLocked)`；`trim` 从数组头部（最旧插入顺序）删除第一个未锁定项，不区分 recorded 与 prompt 技能。Muse 代理可在沙盒循环多次 `skill_install` 不同名字，超过上限时最早保存的 recorded app skill（若未锁定）会被静默移除；`PromptSkillLibrary.install` 没有提示技能单独配额或对已满情况拒绝。
- 建议：`PromptSkillLibrary.install` 在超过 prompt 技能上限（如 50）或 `store.skills.count >= maxSkills` 且新名称会触发 trim 时拒绝并报错；或让 trim 优先淘汰 prompt 类型技能。

### P2-9 测试断言文案残留“four sandbox tools”，且缺少对 P1-1/P1-2 的回归覆盖；UI 测试文件无结尾换行
- 级别：P2（测试维护性）
- 位置：`native/ios-app/PokiTests/MuseSandboxToolsTests.swift:33, 107`；`native/ios-app/PokiTests/SessionFilesTests.swift`；`native/ios-app/PokiUITests/MuseSandboxLiveUITests.swift:61`；`native/ios-app/PokiTests/ChatViewDensityTests.swift` 等
- 问题：`XCTAssertTrue(Self.museNames.isSubset(of: Set(enabled)), "Muse mode must declare all four sandbox tools")` 与第 107 行“declares only its four sandbox tools”未随 10/14 工具更新（仅文案，不影响通过）。新增 4 个测试文件（`MuseSandboxExecutionChainTests`、`SessionFilesTests`、`ChatViewDensityTests`、`SkillPluginInstallTests`）覆盖了纯逻辑与持久化，但未覆盖：多会话共享工作区的归属（P1-2）、后台线程通知触发 UI 重载（P1-1）、legacy rootfs 路径的拒绝（P1-3）、guest 路径读写（因需真实 iSH）。`MuseSandboxLiveUITests.swift` 末尾缺换行（工具/CI 可能告警）。
- 建议：更新文案；补上述回归测试（至少 P1-2 可在测试 registry 中模拟双会话；P1-1 可用后台队列调用 record 后断言通知在主线程/观察者 @MainActor）；补文件末尾换行。

### P2-10 PromptSkillParser 的 front matter 边界与插件启用失败的半状态提示
- 级别：P2（低优先级健壮性）
- 位置：`native/ios-app/Poki/Chat/Harness/PromptSkills.swift:158-194, 128-153`；`native/ios-app/Poki/Plugins/PluginMuseInstall.swift:16-25`
- 问题：`frontMatter(in:)` 以“首个 trim 后等于 `---`/`...` 的行”作为结束，不跟踪缩进/块标量上下文；若 YAML 元数据里的 `|`/`>` 块标量中出现缩进的 `---` 行会被提前截断，导致解析失败或正文被吞。`validate` 只对 `body` 检查 `\0`，description 未查控制字符（name 已禁控制符）。`PluginMuseInstall.install` 先 `importData` 成功（已写盘并置 disabled）再 `setEnabled(true)`，若后者抛错，工具返回失败但插件已安装为 disabled——错误信息未说明半状态，模型可能重复安装。
- 建议：front matter 解析按 YAML 缩进规则或仅在行首无缩进时接受结束分隔符；description 拒绝 NUL/控制符；`install` 把 enable 失败包装成“已安装但保持停用”的明确结果或回滚删除。

### P2-11 `attachment` 来源未接入；只有 3 个工具名触发文件登记，终端/其它工具写入依赖时间窗发现
- 级别：P2（功能完整性）
- 位置：`native/ios-app/Poki/Sandbox/SessionFileRegistry.swift:12-16`；`native/ios-app/Poki/Chat/ChatModel.swift:2062`
- 问题：`SessionFileSource.attachment` 只在枚举/展示/测试出现，全项目没有任何 `record(... source: .attachment)` 调用；G8 说“Muse 沙箱与 Poki 产生的文件”，附件未纳入不会破坏要求，但该分支是死代码。`ChatModel` 只在 `file_write/file_edit/shell_execute` 后调用 `recordMuseWorkspace`，手动终端命令和未来工具在 workspace 产出文件只能等 Files 页 `discover` 的时间窗归属（可能归错会话或落入 unassigned）。
- 建议：要么给 attachment 补记录入口（聊天附件落地时），要么删除/注释该 case；终端命令完成后也触发增量登记（与 P1-2 的按会话隔离一起做），或在 UI 上明确“未归属”文件来自终端。

### P2-12 Muse 安装的技能/插件会注入 Poki 模式提示：符合 G7，但需保留风险说明
- 级别：P2（设计风险提示，非缺陷）
- 位置：`native/ios-app/Poki/Chat/Harness/Harness.swift:300-306, 353-379`；`native/ios-app/Poki/Chat/Harness/PromptSkills.swift:265-303`
- 问题：G7 要求沙盒内自建/安装的技能插件在 APP 中可用，因此 `taskInstructions`（Poki 自动化）与 `museSandboxInstructions` 都会调用 `PromptSkillLibrary.section(store:.shared, activePluginSkills: PluginCenter.shared.activeSkills())`，把最长 24,000 字符的已安装技能正文与启用插件提示注入系统级任务提示。`section` 头部声明 low-priority、每块包 `<skill_instructions … priority="low">`，`neutralize` 只转义 `</skill_instructions` / `<skill_instructions`（大小写不敏感），`PluginCenter` 另有 `lowPriorityNotice` 与属性转义；但：a) Muse（沙盒侧）安装的技能会无额外确认地影响后续 Poki 手机操作任务提示（跨模式影响是需求本意，但用户需知道）；b) 标签中和只防 wrapper 逃逸，语义级提示注入仍依赖模型遵循 low-priority 声明；c) 24k 字符预算 + 每轮 Poki 任务都注入，增加上下文占用（与 G6“压到 1 行”的上下文目标有张力）。
- 建议：在设置/插件页显示“由 Muse 安装、将影响 Poki 任务”的来源与时间，并在技能安装时给用户可见确认；可考虑把技能正文预算降到按需检索（先注入名称+描述，匹配时再加载正文）；保持现有 low-priority 与标签中和，并把该风险写入 Release/Implementation 文档。

## 4. 已验证项（本轮实际核对到的证据）

1. **改动范围**：`git status --porcelain` 与任务描述一致：27 个已修改文件 + 11 个未跟踪新文件；新文件位于 `Poki/Chat`、`Poki/Modes`、`Poki/Plugins`、`Poki/Sandbox`、`PokiTests`，均在 XcodeGen `sources: - path: Poki` / `sources: [PokiTests]` 的目录扫描范围内（`project-base.yml:37-38, 187`），无需改 project yml。未发现重复类型名（ChatViewDensity、ContextUsageVisibility、SessionFile*、PromptSkill*、MuseSandboxChain*、PluginMuseInstall、MuseFileRoute 各仅一处声明）。
2. **版本一致性**：`native/ios-app/VERSION` = `0.3.0-alpha`；`project-base.yml:25-26` = `0.3.0-alpha` / `6`；`build-ipa.sh:73` 默认 `${POKIMUSE_BUILD_NUMBER:-6}`；三处一致。旧版本残留仅在 3 处更新 UA 与旧文档（见 P2-4）。
3. **图标**：源图 `tools/pokimuse-build/pokimuse-icon-1024.png` 实测 1024×1024、Format24bppRgb；`Get-FileHash` SHA-256 = `D4EF8AAD0EE9631B99D557EF305A6FCFCB3D638A099A2886986B3966C8C1C2D7`。工作区已生成的 `native/ios-app/Poki/Assets.xcassets/AppIcon.appiconset/icon-1024.png` 哈希与之完全相同（141,471 B），`PokiIcon.imageset/icon@3x.png`（15,598 B）与 `PokiWidgets/Assets.xcassets/AppIcon.appiconset/icon-1024.png`（141,471 B）同时间戳 2026-12-20 07:40；三处 xcassets 被 `.gitignore` 忽略（`git check-ignore` 命中 `native/ios-app/.gitignore:1`）。`make-assets-linux.py:17-52` 已无旧 PM 绘制（仅保留 Bear 占位字形的 `P`）；`make-assets-fallback.py` 直接复制源图；`native/ios-app/scripts/make-assets.sh` 是上游 macOS 脚本，不参与 pokimuse 构建。
4. **本地化与红线的未触碰项**：`Shared/Localizable.xcstrings` 无改动（符合要求）；diff 中无任何 token/密钥/凭据；`Updates/`（强制哈希）、`Advanced/`、`Entitlements` 相关文件、`Linux/LinuxFakefsMetadata.swift`、OpenCode Go 固定主机配置均未被本轮改动（仅版本号文件被改）。
5. **工具数与测试同步**：`MuseSandboxTools.baseSpecs` 10 个（shell/file×3/skill×3/plugin×3），`elevatedSpecs` 4 个，`specs` = 14（elevated）/10（basic）；`baseToolNames`/`handle`/`perform` 路由与 `Harness.toolSpecs(museOnly: true)` 一致；`DevicePrivilegeTests.swift:250-292, 327-333`、`MuseConnectorIsolationTests.swift:12-15, 53`、`MuseSandboxToolsTests.swift:8-12, 106-125`、`SandboxCapabilityAccessTests.swift:112-139`、`MuseSandboxTimelineTests.swift:352-361`、`MuseSandboxStatusBarTests.swift:183-209`、`PokimuseTabBarTests.swift:9-21`、`MuseSandboxLiveUITests.swift:25-59` 的断言均随新实现调整过（除 P2-9 的文案残留）。
6. **成员/重载/可见性静态核对**（不计 P0-1）：`turnToken` 字段与 `init(token:turnToken:…)` 默认值、测试里省略 `turnToken` 的构造可行；`MuseSandboxExecutionGroup(turnToken:items:)`、`MuseSandboxChainPresenter` 新方法、`MuseSandboxStatusPresenter` 四个 `static` 判定、`ContextUsageVisibility`、`ChatViewDensity` 及 `@AppStorage` 在 `ChatTopBar`/`ContextUsageStrip`/`MuseSandboxStatusBar` 中的用法、`ModeCopy.text(en:zhHans:zhHant:)` 签名、`Tint.blueText/blueSoft/green/red`、`SkillStore.setLocked(_:_:)`、`Skill` 新字段默认 `nil`（合成的 `Codable` 用 `decodeIfPresent` 向后兼容）、`PluginCenter.importData/setEnabled/plugin(id:)/plugins/enabledPlugins/loadIssues/activeSkills()/promptSection(for:)`、`PluginLimits.archiveBytes`、`PluginPackageError.notInstalled`、`PluginImportResult.Outcome` 均存在且标签匹配；`ChatTranscript` 新增带默认值的成员在 `ChatView` 与 `SessionsView` 调用处的实参顺序合法；`PokiApp.secondaryTab` 对 `PokimuseTab.files` 的 switch 已补全（其余 switch 在 `PokimuseTabBar.swift` 均含 `.files`）。
7. **ChatView 回归面**：`SessionsView.swift:532-536` 复用 `ChatTranscript` 不传新参数，沿用默认 `topContentInset: 12` 与空 `onScrollingChange`；`ChatView` 的 `.onDisappear` 复位 `isScrolling`；滚动回调只在 `tracksScroll` 为真时触发；`ChatTopBar` 被隐藏时 `.allowsHitTesting(false)` 与 `.accessibilityHidden(true)` 同步。
8. **SessionFileRegistry 安全规则（静态）**：`inspect` 先 `standardizedFileURL`、拒绝 `..`/NUL、要求常规文件（symlink 被拒）、`PathConfinement.canonicalURL` 规范化后再对 raw 与 canonical 双向 `isContained` 根，并对根下每一级组件执行 `AppFileStore.isSafeEntryName`（敏感名/扩展/目录片段），与 `AppFileStore.canViewCanonical` 规则一致；`deleteFile` 以存储条目（非调用方传入 source）重新 `inspect` 后才删；`preview` 走同一 `inspect` 后经 `FilePreviewReader` 有界读取；`saveLocked` 原子写 + `completeFileProtectionUntilFirstUserAuthentication`；`loadEntries` 对损坏 JSON 返回空。测试 `SessionFilesTests` 覆盖了 forged 索引、symlink、sensitivity、time window、prune、roundtrip。
9. **沙盒工具路径安全（静态）**：install 源只允许 `/var/poki/workspace` 内（`..` 拒绝 + `resolvingSymlinksInPath` 后前缀判定 + 井号内文件大小上限），`hostURL(forGuest:)` 映射；`shellQuote` 单引号转义，guest 读写的 path/parent/base64 均经 `shellQuote` 或纯 base64 字符集；`plugin_enable` 的 id 经 `PluginCenter.setEnabled` → `PluginManifest.validatedID`；`PluginCenter.importData` 始终写 `enabled = false`，`PluginMuseInstall.install` 仅在显式 `enable` 时再 `setEnabled(true)`（测试 `SkillPluginInstallTests.swift:168-208` 覆盖默认停用、显式启用、持久化、拒绝非法 manifest 不改目录）。elevated 下 14 工具与 `DevicePrivilegeTests` 一致。
10. **未执行项如实记录**：本环境无 iOS 工具链，本次未运行 `swiftc`、`xcodebuild`、XCTest、PokiUITests；P0-1 为基于 Swift 语言/并发规则的静态判定，建议修复后以实际构建日志复核。

## 5. 未验证 / 限制

1. **编译与测试**：未实际编译 App、未运行 `PokiTests` / `PokiUITests`。除 P0-1 外，其余类型/可用性判断为人工静态核对，不能替代构建；建议修 P0 后全量重建并对 `MuseSandboxExecutionChainTests`、`SessionFilesTests`、`ChatViewDensityTests`、`SkillPluginInstallTests`、`MuseSandboxToolsTests`、`DevicePrivilegeTests`、`PokiUITests` 实跑。
2. **UI/指标**：未在 iOS 26 与 <26 真机/模拟器测量 `ChatTopBar` 实际高度与 `topContentInset = 96` 是否匹配、是否产生额外顶部空白、滚动时隐藏/停稳淡入的时序、精简视图正文可视高度是否达到 30%~50%、空闲沙箱条点击命中与 VoiceOver；`MuseSandboxLiveUITests` 的新空闲流程未执行。
3. **iSH 运行时**：未实测 guest root 全权限、`apk add`、后台进程、guest 任意路径 file_read/write/edit（含 busybox `cat --`/`mkdir --`、base64 -d 可用性）、4 MB base64 argv 上限、客户端/终端文件产出与 Files 页联动；`/var/poki/system` 仅 elevated 直通的校验仅有单测静态覆盖。
4. **P1-1 的运行时影响**虽由线程模型确定，但未通过 Main Thread Checker 实跑确认；P1-3 的“legacy root 是否仍被 guest 使用”需结合真实 iSH 挂载/路由配置确认，当前依据源码注释与默认根列表判定为有效可删根。
5. **G10 收尾**：0.3.0-alpha 的 IPA 尚未生成（`dist/` 仅到 0.2.4-alpha）、无构建日志、无 GitHub/Gitee 推送与 Release 证据、无 0.3.0 Release/Implementation 文档；本报告无法验证“IPA 构建、推送、发布两端 Release、文档”任何一步。
6. **范围限制**：未审计本轮未改动文件的历史实现（更新中心强制哈希、workspace fakefs 修复、默认 entitlements、OpenCode Go 固定主机、模式隔离的既有测试等）；仅确认本轮 diff 未触碰这些文件/配置，除 P1-3 所暴露的删除路径与 P2-12 的跨模式注入设计外，未发现新的红线破坏。


## 6. 复核（2026-12-20 第二轮，静态）

审计对象：主控在第一轮报告后的修复改动（工作区 `git status` 显示新增修改：`docs/merge/BRANDING.md`、`native/ios-app/Poki/Modes/ModeModels.swift`、`native/ios-app/Poki/Updates/PokimuseUpdateDownloader.swift`、`native/ios-app/Poki/Updates/PokimuseUpdateService.swift`、`tools/pokimuse-build/README.md`，以及 `Harness.swift`、`MuseSandboxTools.swift`、`ChatModel.swift`、`SessionFileRegistry.swift`、`SessionFilesView.swift`、`SessionFilesTests.swift`、`MuseSandboxToolsTests.swift`、`build-ipa.sh` 的二次修改）。仅静态复核，未编译、未运行测试。

### 6.1 复核结论

- **P0 = 0**：P0-1 已关闭。
- **P1 = 1（新增 P1-4）**：P1-1、P1-2、P1-3 均已关闭；但 P1-2 的修复把“工具调用前的整工作区快照”放到了 `ChatModel`（`@MainActor`）主线程上，每次 `file_write`/`file_edit`/`shell_execute` 前同步递归扫描整个工作区并在每个文件上重算根目录，形成新的主线程阻塞/卡顿风险（见 P1-4）。
- **P2 未关闭 12 项**：P2-1、P2-2、P2-6、P2-7、P2-8、P2-10、P2-11、P2-12 保持未修；P2-3、P2-4、P2-9 部分修复；新增 P2-13（单归属重写的两步锁非原子）；P2-5 已关闭。按初轮编号列示见 6.3。
- **可发布性**：静态层面已无编译阻断，三项 P1 数据/线程问题已消除；但因 P1-4 的性能/主线程风险及本轮仍无任何构建、测试、IPA 证据，**暂不建议发布**。若主控将 P1-4 降级为 P2，则发布前剩余为构建与实机未验证项。

### 6.2 逐项复核（修复项）

| 原发现 | 复核结果 | 证据（当前代码） | 备注 |
| --- | --- | --- | --- |
| P0-1 `describe` 缺 await | **已关闭** | `native/ios-app/Poki/Modes/MuseSandboxTools.swift:515-516`：`let summary = await MainActor.run { PluginMuseInstall.describe(outcome) }; return success(summary)` | `describe` 仍为 `@MainActor`，调用点已正确跳回；`String` 为 Sendable，类型推断为 `String`，无编译问题。 |
| P1-1 后台通知驱动 UI | **已关闭** | `native/ios-app/Poki/Sandbox/SessionFileRegistry.swift:502-511`：主线程直接 post，后台线程 `DispatchQueue.main.async { [weak self] ... }`；`native/ios-app/Poki/Sandbox/SessionFilesView.swift:50`：`.onReceive(changePublisher.receive(on: DispatchQueue.main))` | 两处双保险，UI 更新归主线程。`DispatchQueue.main.async` 闭包捕获非 Sendable `self` 在 Swift 5 模式下仅告警；项目 `SWIFT_VERSION 5.0`，不阻断。 |
| P1-2 共享工作区跨会话错归属 | **已关闭（行为符合单归属）** | `SessionFileRegistry.swift:260-308`：`WorkspaceFileStamp`、`museWorkspaceSnapshot()`、`recordMuseWorkspaceChanges(sessionID:since:workspaceSession:at:)` 只登记新增或 size/modified 变化的文件，并先移除同一 path 在其它会话的条目；`ChatModel.swift:2055-2067` 在工具 perform 前取快照、之后 `Task.detached` 调用变更登记；`SessionFilesTests.swift:400-425` 双会话回归 | 旧 `recordMuseWorkspace`/`recordMuseGuestPaths` 仍保留（测试与潜在调用方），仅 `ChatModel` 不再使用。语义注意：同一共享文件被会话 B 修改后，所有权从 A 移走（A 的列表不再显示），这是单归属的产品决策，建议写入 Release 说明。另见 P2-13、P1-4。 |
| P1-3 legacy rootfs 根被宿主删除 | **已关闭** | `SessionFileRegistry.swift:132-159`：`convenience init()` 的 `workspaceRoots` 改为空数组（注释说明 fakefs 宿主树不再可索引/可删除），仅保留 `LinuxSessions/<session>/workspace`；`museRoots()` 仅由该默认值与会话目录构成 | 测试构造器仍可显式传入 legacy 根做覆盖测试，生产路径已不可达；旧索引若曾含 legacy 路径，`pruneMissing` 因 `inspect` 不再认可该根而自动剔除。方法注释（第 111、163 行“shared legacy rootfs path”）仍提 legacy，仅文档性残留。 |
| P2-3 本地化 | **部分关闭** | `MuseSandboxExecutionChainView.swift:292` 已改 `ModeCopy.text(en:"No output", zhHans:"无输出", zhHant:"無輸出")`；`PokimuseContextView.swift:81-85、133-137` 无障碍标签改 `ModeCopy`；`SessionFilesView.swift:54-82` 标题/说明改 `ModeCopy`（`deleteDialogTitle`、`This file will be removed.`） | 仍存：旧平铺视图 `MuseSandboxTimelineView.swift:52、247` 的 `"（无输出）"` 未本地化（该视图已无调用方，仅编译保留）；`SessionFilesView` 的 `Share`/`Delete`/`Cancel` 仍用 `LocalizedStringKey` 字面量（依赖现有 catalog key，如需可一并统一）。 |
| P2-4 过时描述/版本 | **部分关闭** | 3 处 UA 已改 `PokiMuse-Updates/0.3.0-alpha (iOS)`（`PokimuseUpdateDownloader.swift:454、487`、`PokimuseUpdateService.swift:135`，全仓 grep `0.2.4-alpha` 无命中）；`MuseSandboxTools.swift:110、122、133` file_read/write/edit 描述已改为任意绝对 guest 路径；`ModeModels.swift:218` 自动模式提示已改为全 guest 文件系统/技能插件；`Harness.swift` 删除 museSandbox 死代码；`tools/pokimuse-build/README.md:80`、`docs/merge/BRANDING.md:5` 已更新为用户提供源图 | **仍缺**：`docs/releases/0.3.0-alpha.md` 与 `docs/merge/IMPLEMENTATION-0.3.0-alpha.md` 在本次复核时仍不存在（主控称正在写）。另 `MuseSandboxTools.swift:833` 的兜底错误串仍写“file tools only access … Use shell_execute for other Linux paths”（只会在 host 路由异常时出现，属残留文案）。 |
| P2-5 资源只在缺失时生成 | **已关闭** | `tools/pokimuse-build/build-ipa.sh:30-38`：去掉 `if [ ! -f ... ]`，每次构建均运行 `make-assets-linux.py`（无 Pillow 则 fallback），并 `sha256sum` 源图与生成 AppIcon | 当前源图与生成 App 图标哈希一致（见 6.4）。 |
| P2-9 测试残留文案/覆盖 | **部分关闭** | `MuseSandboxToolsTests.swift:33、107` 两处 “four sandbox tools” 已改；`SessionFilesTests.swift:400-425` 已加双会话回归 | 仍无 P1-1 的主线程通知回归测试；`MuseSandboxLiveUITests.swift` 仍无末尾换行。 |

### 6.3 未修复项确认（保留，并标注是否建议升级）

| 编号 | 状态 | 复核结论 | 是否建议升级 |
| --- | --- | --- | --- |
| P2-1 展开状态只增不清理 | 未修（`MuseSandboxExecutionChain.swift:261-296` 无 prune） | 仍需按会话清理/上限与一次性加载字典；长期 UserDefaults 增长与主线程 O(n²) 解码仍在。 | 否（P2） |
| P2-2 终端与聊天 session key 不一致 | 未修（`MuseLinuxSandboxView.swift:8` 仍为 `workspaceSession`） | 聊天与终端展开记忆不一致、终端内跨会话共享仍在。 | 否（P2，体验） |
| P2-6 Files discover 性能 | 未修（`SessionFilesView.swift:250-254` 仍主线程 `pruneMissing`+`discover`） | 并且 P1-2 修复新增了主线程 `museWorkspaceSnapshot`（P1-4），使热路径更重；两者应一起处理。 | 与 P1-4 合并处理 |
| P2-7 guest 写入 base64 argv 上限 | 未修（`MuseSandboxTools.swift:716-723` 仍整段 base64 入 argv） | 4MB 上限仍在，大文件 guest 写入风险未实测。 | 否（P2，未实测） |
| P2-8 prompt skill 超过 200 可能挤掉 recorded skill | 未修（`Routines.swift:772、944-947`） | `PromptSkillLibrary.install` 仍无配额/拒绝。 | 否（但属数据保留，建议发布前加一个简单上限检查） |
| P2-10 解析器边界/插件启用半状态 | 未修（`PromptSkills.swift:158-194`；`PluginMuseInstall.swift:16-25`） | 同初轮。 | 否 |
| P2-11 attachment 来源未接入/仅 3 工具触发登记 | 未修 | `SessionFileSource.attachment` 仍无写入方；`ChatModel` 仍只对 3 个工具取快照。 | 否 |
| P2-12 跨模式技能注入风险说明 | 未修（设计如此） | 仍建议来源可见/确认与预算按需加载，并写入 Release 说明。 | 否（风险说明） |
| **P2-13（新增）** 单归属重写非原子 + 双通知 | 新发现 | `SessionFileRegistry.swift:299-307`：`recordMuseWorkspaceChanges` 先加锁删除其它会话条目→解锁→`notifyChange()`（`moved` 时）→再调用 `record()` 重新加锁登记；解锁到 `record` 之间有窗口。两个会话并发（各自 `Task.detached`）对同一路径同时登记时，可能互相删掉对方后各自再插入，产生同 path 两条所有者；且一次成功移动会发两次通知。 | 否（P2，低概率并发）；建议把“移除其它会话条目 + 写入本会话条目 + trim + save”合并到同一个 `lock` 临界区、只发一次通知。 |

### 6.4 复核中重新核对的已验证事实

- 修复后全仓源码/工具（除 png）grep `0.2.4-alpha` 无命中；三处 UA 均为 `0.3.0-alpha`。
- `SessionFileRegistry` 生产默认 `workspaceRoots` 为空，`museWorkspaceSnapshot`/`recordMuseWorkspaceChanges` 的默认参数 `workspaceSession = MuseSandboxTools.workspaceSession`，与 `ChatModel` 调用一致；`ChatModel.swift:2056` 的 `tracksWorkspaceFiles` 仅对 `file_write`/`file_edit`/`shell_execute` 取快照，返回后 `Task.detached` 调用 `recordMuseWorkspaceChanges`，旧 `recordMuseWorkspace` 已无生产调用方（仅测试与潜在 API）。
- 新增 `WorkspaceFileStamp` 为 `Equatable, Sendable`，字段 `String/Int64/Date` 均 Sendable；`ChatModel` 捕获可选字典进入 `Task.detached` 在 Swift 5 语言模式下类型可用；新增测试 `testWorkspaceChangesDiffAttributesOnlyChangedFilesAndKeepsSingleOwner` 的调用标签与 `try` 使用与实现签名匹配。
- `build-ipa.sh` 新逻辑中 `if python3 -c 'import PIL'` 的 else 分支调用 fallback；`sha256sum` 在 WSL/Linux 构建环境存在。
- 当前 `dist/` 仍仅有 0.2.4-alpha 产物；`docs/releases/0.3.0-alpha.md`、`docs/merge/IMPLEMENTATION-0.3.0-alpha.md` 仍不存在；无本轮 `xcodebuild` 日志（主控称构建进行中）。

### 6.5 新增发现 P1-4（详细）

- 级别：P1（主线程阻塞 / 性能回归，可能造成卡顿甚至 watchdog 风险；不是崩溃或数据错误）
- 位置：`native/ios-app/Poki/Chat/ChatModel.swift:2055-2056`；`native/ios-app/Poki/Sandbox/SessionFileRegistry.swift:270-282, 595-644`
- 问题：`ChatModel` 是 `@MainActor @Observable`（`ChatModel.swift:367-369`），Muse 工具在 `perform` 路径里同步执行 `let workspaceBefore = tracksWorkspaceFiles ? SessionFileRegistry.shared.museWorkspaceSnapshot() : nil`。`museWorkspaceSnapshot()` 对每个工具调用前的**整个共享工作区**做：`regularFiles(under:)` 递归列举（无深度/数量上限）→ 对每个文件调用 `inspect(url, source: .muse)`（`attributesOfItem` + 符号链接解析 `PathConfinement.canonicalURL` + 检查组件安全名）→ 而 `inspect` 内部 `roots(for: .muse)` 每次调用都执行 `museRoots()`，重新 `contentsOfDirectory(LinuxSessions)` 并对每个会话目录做 `canonicalURL` 解析。即 N 个文件 ≈ N 次会话目录枚举与 N 次根规范化，全部在主线程、每次 `file_write`/`file_edit`/`shell_execute` 之前同步执行；工作区含数千文件（典型 `node_modules`/构建产物/下载目录）时会明显卡住 UI，极端规模可能触发主线程 watchdog。
- 证据：`ChatModel.swift:2055-2056` 的调用不在 `Task.detached`/`await` 内（对比第 2064-2065 行之后才在后台调用 `recordMuseWorkspaceChanges`）；`museWorkspaceSnapshot` 第 275-279 行逐文件 `inspect`；`inspect` 第 603-604 行调用 `roots(for:)`，后者第 646-651 行每次调用 `museRoots()`，第 630-644 行的 `museRoots()` 内含 `contentsOfDirectory(sessionWorkspacesRoot)` 与逐子目录 `PathConfinement.canonicalURL`。旧实现（本轮修复前）的整树扫描在 `Task.detached` 中，不在主线程，故这是本轮新引入的回归。
- 建议修复：a) 把快照放到 `Task.detached` 并在 `perform` 前 `await`（或仅在后台完成），或 b) 在 `SessionFileRegistry` 内为一次快照构建一次 `ConfinedRoot` 快照/缓存并让 `inspect` 接收 roots 参数（消除每文件重枚举），并给快照设数量/深度上限或仅扫描本轮实际写入路径（`file_write`/`file_edit` 已知 `path` 参数，可直接记录该路径；`shell_execute` 才需 diff）。c) 对 `shell_execute` 的情况可在启动前异步取快照、返回后再 diff，避免阻塞 UI。
- 建议优先级：发布前修复或至少用 `Task.detached` 包裹快照；若时间紧，至少在报告/Release 中作为已知性能限制如实记录。

### 6.6 复核后的最终结论

**静态复核：P0 = 0（P0-1 已关闭）；P1 = 1（新增 P1-4，遗留 P1-1/2/3 已关闭）；P2 未关闭 12 项（P2-1、2、3、4、6、7、8、9、10、11、12、13；其中 P2-3/4/9 部分修复，新增 P2-13；P2-5 关闭）。**

- 按“P0/P1 清零才发布”的既有门槛，**当前仍不建议发布**：需先处置 P1-4（至少把主线程全量快照移出主线程/缓存根/只记录已知路径），并补齐 P2-4 的 0.3.0 Release/Implementation 文档与 P2-8 的 prompt skill 配额保护。
- 静态上已无确定性编译错误（P0-1 修复核对通过）；但本轮仍**没有**任何实际构建、XCTest、PokiUITests、IPA 产物或真机证据（主控称 WSL 构建进行中，`dist/` 仍只有 0.2.4-alpha）。发布前必须补：WSL `xcodebuild` 成功日志（含新文件编译与 `LM_SKIP=0`）、至少新增 4 个测试类与更新后的 `MuseSandboxToolsTests`/`SessionFilesTests`/`DevicePrivilegeTests`/`PokiUITests` 实跑结果、IPA Info.plist 版本 `0.3.0-alpha`/build 6、两端 Release 与 live 更新证据。
- 复核未覆盖：未重新阅读本轮未触及文件（与初轮一致）；未验证 P1-4 的实际卡顿时长；未验证修正后 `recordMuseWorkspaceChanges` 在真实 iSH 并发工具调用下的行为（静态仅确认类型/标签/测试用例匹配）。


## 7. 终审（2026-12-20 第三轮，只读静态复核）

复核对象：主控最后一轮小改动，仅核对 4 处——P1-4（快照移出主线程）、P2-13（`recordMuseWorkspaceChanges` 单临界区）、P2-3 残留（`MuseSandboxTimelineView` 两处“（无输出）”）与 `MuseSandboxLiveUITests.swift` 末尾换行；另核对主控汇报的 r2 构建结果与 0.3.0 文档。未编译、未运行测试。

### 7.1 逐项确认

| 项目 | 结果 | 证据与核对 | 备注 |
| --- | --- | --- | --- |
| P1-4 主线程全量快照 | **已关闭** | `native/ios-app/Poki/Chat/ChatModel.swift:2055-2059`：`let workspaceBefore: [String: SessionFileRegistry.WorkspaceFileStamp]? = tracksWorkspaceFiles ? await Task.detached(priority: .utility) { SessionFileRegistry.shared.museWorkspaceSnapshot() }.value : nil`；第 2060 行 `await MuseSandboxTools.perform(...)` 紧随其后 | `performCall` 为 `async`（在 `@MainActor` 的 `ChatModel` 内），`await Task.detached(...).value` 合法且不阻塞主线程；闭包返回 `[String: WorkspaceFileStamp]`（`WorkspaceFileStamp: Equatable, Sendable`，键 String、值 Date/Int64 均 Sendable），`.value` 无 `try` 需求；快照仍在 `perform` 之前。Swift 5 模式下闭包捕获非 Sendable 单例属既有告警级别，不是新错误。快照与后续 `recordMuseWorkspaceChanges` 的 `after` 快照之间，若其它会话并发改同一工作区，跨会话归属仍可能按“最后一个完成者”获胜——这是共享 `muse-mode` 工作区 + 并发会话的既有语义（P1-2 修复后的单归属规则内），非本改动引入。 | 无新 actor/并发问题 |
| P2-13 单临界区登记 | **已关闭（无死锁，逻辑正确）** | `native/ios-app/Poki/Sandbox/SessionFileRegistry.swift:284-342`：`museWorkspaceSnapshot` 在锁外计算，`lock.lock()`（301）→ `ensureLoadedLocked` → `removeAll` 其它会话同 path（306）→ 逐 path `fileURL`+`inspect`（309-310）→ 同会话条目更新（保留 `addedAt`，322）或追加（329）→ `trimLocked`（335）→ 一次 `saveLocked`（338）→ `lock.unlock`（339）→ 一次 `notifyChange`（340） | 全文件锁点：190/223、301/339、358/368/385、427/450、459/465、475/486、495/498、596/629，均为“lock→工作→unlock”，无嵌套取锁；`inspect`、`trimLocked`、`saveLocked`、`ensureLoadedLocked`、`fileURL` 均不取锁也不发通知；`notifyChange` 在解锁后且只在 `indexChanged` 时调用一次（`moved` 与新增/变更都并入 `indexChanged`，`indexChanged=true` 时单次 `saveLocked` 持久化删除+登记；若重 `inspect` 失败仍因删除动作持久化并通知，状态一致）。`addedAt` 保留（322 行复制旧值）。与旧 `record()` 的行为一致（超出 `maxEntries` 时 `trimLocked` 处理）。 | 并发下同一路径最后写入者获胜，不再出现两条所有者；一次操作一次通知 |
| P2-3 残留：`MuseSandboxTimelineView` “（无输出）” | **已关闭** | `native/ios-app/Poki/Modes/MuseSandboxTimelineView.swift:52、247` 两处均已改为 `ModeCopy.text(en: "No output", zhHans: "无输出", zhHant: "無輸出")`；`MuseSandboxExecutionChainView.swift:292` 为同一写法；全仓 `无输出` 字面量只剩 `ModeCopy` 参数与 `DevicePrivilegeView.swift:326` 的 `pick(...)`（其本身已按语言选择） | `ModeCopy` 与 `MuseSandboxTimelineView` 同模块，签名匹配，无编译风险。 |
| P2-9 残留：UI 测试末尾换行 / 新测试 | **已关闭（换行与文案）** | 实测 `native/ios-app/PokiUITests/MuseSandboxLiveUITests.swift` 末字节为 0x0A；全 `PokiTests` 已无 “four sandbox tools / only its four” 文案；P1-2 双会话回归测试在 `SessionFilesTests.swift:400-425` | 仅剩：`P1-1`（通知切主线程）没有专门的单元测试（属覆盖限制，非缺陷；已在第 6.3/6.4 节记录）。 |

### 7.2 构建结果与文档状态（复核时实际可见）

- 主控汇报：r2 构建（含 P0-1 与 P1-1/2/3 修复）`BUILD_EXIT=0`，IPA 82,446,457 B、SHA-256 `66b09300…`；r3 正在用最新源码重建。
- 本 Windows 工作区 `dist/` 实测仍只有 0.2.4-alpha 及更早产物（无 `PokiMuse-0.3.0-alpha.ipa`、无 `BUILD-INFO-0.3.0-alpha.json`），`build/` 下无本轮 `xcodebuild` 日志。因此 r2 构建成功**未在本工作区独立复现**，只能记录为主控提供的证据；r3 与 IPA 产物落地后应核对：`Info.plist` 的 `CFBundleShortVersionString=0.3.0-alpha`、`CFBundleVersion=6`、架构 arm64、无 `get-task-allow`/签名（按 `tools/pokimuse-build/verify-ipa.sh` 的既定口径），并记录大小/SHA-256。
- `docs/releases/0.3.0-alpha.md` 与 `docs/merge/IMPLEMENTATION-0.3.0-alpha.md` 现已存在；IMPLEMENTATION 中仍有 `__IPA_SIZE__`/`__IPA_SHA256__` 占位符待 r3 产物回填，Release 文档中的 IPA 链接/资产也需随 r3 发布同步（当前 `dist/` 无 0.3.0 IPA，暂无法核对）。这两点归入 P2-4 的“文档待回填”，不影响静态代码结论。
- 注意：Release 文档目前写“首轮 P0/P1 均已修复；P2 中……保留”，与终审结论一致；建议在 r3 定稿时补一句“终审 P0=0、P1=0，P1-4 与 P2-13 已关闭”，并把保留的 P2 列表与未验证项（XCTest/UI 实跑、真机、iSH 运行时、IPA 核验）如实写入。

### 7.3 终审结论

**P0 = 0，P1 = 0。** 本轮 4 处改动静态核对通过，无新引入的编译风险、actor 隔离问题或死锁；P1-4、P2-13、P2-3 残留、P2-9 残留均已关闭。

**剩余未关闭 P2（9 项，均为此前已记录的已知限制，不阻断发布）：**
- P2-1 执行链展开状态只增不清理、`isExpanded` 每次重读 UserDefaults；
- P2-2 全屏终端 `sessionID` 仍为 `muse-mode`，与聊天的会话键不一致；
- P2-4 文档待 r3 回填（IMPLEMENTATION 的 IPA 大小/SHA 占位符、Release 资产链接）与旧 `fileURL` 兜底错误串残留；
- P2-6 Files 页主线程 `pruneMissing`+`discover` 性能；
- P2-7 guest 路径 `file_write` 4MB base64 经 argv 的上限风险（未实测）；
- P2-8 prompt skill 超出 200 时可能挤掉未锁定的 recorded skill；
- P2-10 PromptSkillParser front matter 边界 / 插件启用失败的半状态提示；
- P2-11 `attachment` 来源未接入、仅 3 个工具触发登记；
- P2-12 技能/插件跨模式注入的来源可见性与预算按需加载说明（设计如此，建议写入 Release）。

**发布判断：可发布（附未验证项）。** 依据：静态审计无 P0/P1；已知 P2 已在 Release/Implementation 文档中作为限制列示（待 r3 定稿回填）；r2 已有主控提供的成功构建证据，r3 正重建。仍待验证/补齐（不改变本次静态结论，但发布前应确认）：
1. r3 构建日志与产物核验（版本 0.3.0-alpha / build 6、IPA 大小与 SHA-256、`BUILD-INFO`）、Release 文档占位符回填与两端 Release/推送/live 更新证据；
2. XCTest/PokiUITests 实跑（含本轮新增 4 个测试类及 `MuseSandboxToolsTests`、`SessionFilesTests`、`DevicePrivilegeTests`、`PokiUITests`），以及 `ChatModel` 新快照路径的运行时行为；
3. 真机/模拟器 UI 验证（G1 顶部浮层避让 iOS 26 与 <26、G4 空闲沙箱条、G6 可视高度 30%~50%、Files 页开关/预览/分享/删除）；
4. iSH 运行时验证（guest 全权限、`apk add`、后台进程、guest 任意路径 file_read/write/edit 及 busybox `cat --`/`base64 -d`、4MB argv 上限、elevated 路径）；
5. 真实并发多会话场景下共享工作区单归属语义（最后写入者获胜）与 UI 表现。

**审计声明：** 本终审为静态只读复核，不构成对未执行测试或未提供构建产物的验证。
