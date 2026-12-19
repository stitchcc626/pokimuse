# UI Fix Round 独立代码/安全审计报告（2026-12-20）

## 1. 结论

- 首轮结论（已修复）：**有阻断项（不通过）**——发现 **1 个 P0**（Muse 模式状态读取了错误的 `ModeController` 实例）和 **4 个 P1**（文件工具 64KB 截断；停止不取消沙箱命令；Muse 工具执行未按模式/声明门控；终端与聊天沙箱不共享工作区）。
- 复核结论（task-6）：**P0/P1 = 0，无阻断项；可进入最终交付**（以 lead 提供的重新构建证据 + 本轮静态复核为准）。首轮 1 P0 + 4 P1 均已修复并经静态复核；仍保留若干 P2 与真机运行时未验证项，详见第 7 节。构建证据：WSL `xcodebuild` `BUILD SUCCEEDED=1`、`LM_SKIP=0`、`errors=0`；IPA 81,453,132 B，SHA-256 `e6cb46576793666affc8f405ff8ec9e14abd66308d86c8cd5cd0fd57a45c6952`，`IPA_VERIFY_OK`；改动文件 `swiftc -parse` exit 0。
- G1、G2、G3、G4 静态检查均通过（G3 依赖的 P0/P1 已修复）；未在 Simulator/真机执行 `PokiTests` 或真实 iSH 命令。
- 审计性质：全程只读静态审计，仅写入本报告；未修改源码/测试/文档，未执行 git commit/push。

## 2. 审计范围与方法

- 工作区：`D:\workspaces\deepseekworkspace\pokimuse`（只读）。
- 审查对象：`git diff` 全部 17 个已修改 Swift 文件，以及 3 个未跟踪新文件：`native/ios-app/Poki/Modes/MuseSandboxTools.swift`、`MuseTerminalEntry.swift`、`native/ios-app/PokiTests/MuseSandboxToolsTests.swift`。
- 对照参考：`third_party/nanoMuse` 中 `shell_execute`/`file_read`/`file_write`/`file_edit` 定义与 `AIChatViewModel+FileTools.swift` 实现；`LinuxSandbox.swift`、`LinuxShellExecutor.swift`、`PokiFsRouter.swift` 等调用链。
- 方法：逐文件差异比对、符号全局检索（旧 `showsMuse`/`hideMuseForNow`/`museHiddenByUser`/`homeCaption`/`DetailsRoute.pokimuseUpdates` 残留）、运行时调用链追踪（RootView → 屏幕注入 → ModeController → ChatModel → PiLoop → MuseSandboxTools → LinuxSandbox）、静态编译/并发/路径/注入面检查。
- 限制与未覆盖项：
  - 本环境为 Windows 本地工作区，未启动 iOS Simulator/真机，未动态运行 UI、键盘、下载、iSH 内核或沙箱命令；SwiftUI 布局、状态刷新、实际终端行为仅能静态判断，相关项已标注。
  - 未复跑 lead 的 WSL 构建/IPA/本地化命令，仅将 lead 提供的证据记录于第 5 节。
  - 现有构建证据只证明 App 编译通过，未提供 `PokiTests` 单元测试执行结果；新增测试的编译通过（swiftc parse）也不等同于类型检查或运行通过。

## 3. 问题清单

### P0（阻断）

#### P0-1 Muse 沙箱工具读错 ModeController 实例，G3 随切换顺序失效
- 位置：`native/ios-app/Poki/Chat/ChatModel.swift:340`；关联 `native/ios-app/Poki/App/AppModel.swift:460`、`native/ios-app/Poki/App/PokiApp.swift:549`、`native/ios-app/Poki/Modes/ModeController.swift:13-14, 143-160`。
- 现象：`ChatModel.museActive` 定义为 `ModeController.shared.active == .muse`。但界面实际修改的是 `AppModel.modes`：`AppModel.init` 在 460 行新建 `ModeController(defaults: resolvedStorage.defaults)`，`PokiApp` 在 549 行把 `model.modes` 注入环境；`HomeModePicker`/`ModeQuickSwitch` 都调用注入实例的 `select(_:)`。`ModeController.shared` 是另一个实例，只在首次访问时从 UserDefaults 读一次 `pokimuse.mode.preference`，此后不随 UI 的 `select(_:)` 更新。
- 影响：
  - 若 App 启动后首次消息前 `ModeController.shared` 已被创建（或用户先以 Poki 模式发过消息），再切到 Muse，`museActive` 仍为 false：Muse 工具不会出现在 `Harness.toolSpecs(includeMuseSandbox:)` 和提示词中，G3“Muse 模式聊天代理使用 iSH 沙箱”失败。
  - 反之，先进入 Muse 后切回 Poki，同一个 App 会话内 `ModeController.shared.active` 仍可能为 `muse`：非 Muse 模式的聊天仍声明并执行 `shell_execute/file_*` 等工具，违背“只在 Muse 模式声明/使用”的边界。
  - 行为取决于首次访问 `ModeController.shared` 的时机，具有隐蔽的顺序依赖，普通编译/build 成功无法发现。
- 修复建议：在 `ChatModel` 中使用已注入的 `app.modes.active == .muse`（`ChatModel` 已有 `private let app: AppModel`，见 333 行），或让 `AppModel.modes` 与 `ModeController.shared` 为同一实例；并新增测试覆盖“先发送消息→切 Muse→再发送”和“Muse→切 Poki”的工具声明结果。

### P1（高优先级）

#### P1-1 file_read/file_edit 基于 LinuxSandbox 64KB 截断输出，file_edit 可破坏大文件
- 位置：`native/ios-app/Poki/Modes/MuseSandboxTools.swift:125,128-133,192-207,265-295`；`native/ios-app/Poki/Linux/LinuxSandbox.swift:52-54,168,228-263`。
- 现象：`file_read` 和 `file_edit` 都通过 `LinuxSandbox.shared.run(... command: "cat 'path'")` 取文件内容；`LinuxSandbox.run` 在 168 行统一调用 `Self.truncate(result.output)`，默认只保留首 32KB + `\n...[truncated N bytes]...\n` + 尾 32KB。`file_edit` 拿到这段被截断/插入标记的字符串后执行 `applyEdit`，再 `printf '%s' updated > path` 写回。
- 影响：
  - 对 >64KB 文本文件执行 `file_edit`：中间内容丢失且被写入 `[truncated ...]` 标记，造成不可逆数据破坏；若 `old_string` 落在被省略区间则报“not found”，误导模型反复失败。
  - `file_read` 的 `maxReadMaxLength = 200_000` 永远达不到（实际输出上限 64KB），且分页 `next_offset` 基于截断后的 head 内容计算，无法正确读取中段。
  - `cat` 输出经字符串解码，非 UTF-8/二进制文件会被替换字符后再写回（即使文本文件也受截断影响）。
- 修复建议：不要复用 `cat`/截断输出实现文件工具。参考 `third_party/nanoMuse/android/src/ios/Agent/Chat/AIChatViewModel+FileTools.swift:231-371`：宿主机直接读取完整数据（或按文件大小拒绝/分块），先做二进制检测（前 512 字节含 NUL 拒绝或返回 hex 预览），校验 UTF-8；`file_edit` 全量读取、全量编辑后写入临时文件再原子 rename；对读取内容单独做 `max_length` 截断并正确计算 `next_offset`。

#### P1-2 ChatModel 停止流程不取消 Muse/Linux 沙箱命令
- 位置：`native/ios-app/Poki/Chat/ChatModel.swift:1674-1694`；`native/ios-app/Poki/Modes/MuseSandboxTools.swift:105,128,160,192,202`；`native/ios-app/Poki/Linux/LinuxSandbox.swift:124-170,185-203`。
- 现象：`ChatModel.stop` 设置 `stopAsked`、调用 `loop?.stop()` 和 `task?.cancel()`，但没有调用 `LinuxSandbox.shared.cancel(session:)` 或 `stopAll()`。`LinuxSandbox.run` 使用 `withCheckedContinuation` 等待 `LinuxShellExecutor.run`，不检查 Swift `Task.isCancelled`；只有 `cancel(session:)` 才会递增 epoch 并杀进程组。`MuseSandboxTools.perform` 也不检查 `Task.isCancelled`。
- 影响：用户点击停止后，正在进行的 `shell_execute`（最长 600s）及 file_* 操作继续在 iSH guest 中运行，可能继续改文件；界面显示已停止而副作用未停，且下一次任务可能被仍在运行的命令/并发槽占用。
- 修复建议：在 `ChatModel.stop` 中对当前会话调用 `LinuxSandbox.shared.cancel(session: sessionID)`（注意 1690 行已 `runToken += 1` 之后仍保留原 session 变量）；`MuseSandboxTools.perform` 入口检查 `Task.isCancelled`；`LinuxSandbox.run` 在等待 prepare/slot 和 spawn 后检查取消并返回取消结果；补充“停止长命令”回归测试。

#### P1-3 Muse 沙箱工具执行未按模式/已声明工具门控
- 位置：`native/ios-app/Poki/Chat/ChatModel.swift:1852-1888`（尤其 1886 行）；`native/ios-app/Poki/Modes/MuseSandboxTools.swift:75-88`。
- 现象：`performCall` 在任何 `switch call.name` 之前无条件调用 `MuseSandboxTools.perform(name:arguments:session:)`；该函数只按工具名分发，不检查 `museActive`、不检查该工具是否在本次请求的 `declared` 列表中。直接引擎在 1763 行有 `declared.contains` 检查，但 PiLoop 路径依赖 agent 拒绝未知工具，且任务中途切换模式时旧 `PiLoop` 的 `tools` 在下次发送前不会重建（`modelLoop` 重建条件在 1364-1370 行）。
- 影响：非 Muse 模式下若模型/提示注入/兼容端点发出名为 `shell_execute` 等的工具调用，只要到达 `performCall` 就会在 iSH 中执行；`museActive` 与 `loop.museSandbox` 不是执行硬门禁。与“是否只在 Muse 模式声明/使用”要求不完全一致。
- 修复建议：在 `performCall` 调用 Muse 工具前加 `guard museActive`（或检查 `loop?.museSandbox == true` + 声明集合）；对 PiLoop 在切换模式时于下一轮前结束/重建 loop，并补“非 Muse 模式调用 shell_execute 返回未授权/不执行”的测试。

#### P1-4 按需打开的终端与 Muse 聊天沙箱不共享工作区，与注释/使用预期不一致
- 位置：`native/ios-app/Poki/Modes/MuseModeView.swift:13`（`MuseLinuxSandboxView(sessionID: "muse-mode")`）；`native/ios-app/Poki/Modes/MuseLinuxSandboxView.swift:4-10`（注释称与 agent shell 同一路径）；`native/ios-app/Poki/Modes/MuseSandboxTools.swift:105`（使用聊天 `sessionID`）；`native/ios-app/Poki/Linux/PokiFsRouter.swift:145-153`（按 session 映射到 `LinuxSessions/<session>/workspace`）。
- 现象：终端固定使用 `"muse-mode"` 会话；聊天工具使用当前会话 `sessionID`（UUID，且随会话/对话变化）。`PokiFsRouter.hostPath` 把 `/var/poki/workspace` 映射到 `Application Support/Poki/LinuxSessions/<directoryName(session)>/workspace`，因此两者看到的是不同目录。
- 影响：Muse 聊天代理在 `/var/poki/workspace` 创建的文件，按需打开终端后看不到；终端里创建的文件聊天代理也读不到。与 `MuseLinuxSandboxView` 注释“the same path the agent's shell tool uses”及用户对同一 Linux 沙箱的预期不符。
- 修复建议：明确产品语义；若应共享，统一使用一个固定的 Muse workspace session（例如聊天工具与终端都传 `"muse-mode"` 或独立 `museWorkspaceSession`），并避免不同聊天会话间无意共享/串数据；若刻意按对话隔离，修正注释与终端说明，并在 UI 提示当前目录归属。

### P2（中/低优先级与质量项）

1. `MuseSandboxTools.runShell` 非零退出码不标为错误：`MuseSandboxTools.swift:107` 仅 `result.timedOut || result.exitCode == -1` 置 `isError`；普通命令失败 exit 1 返回 `isError=false`，仅文本含 `exit_code: 1`。部分模型/上层 stall 逻辑可能当成功处理。建议与 nanoMuse/工具契约一致，将非零退出标记为错误或明确在 `ToolAnswer` 中体现失败。
2. `file_read` 空文件与占位串碰撞：`MuseSandboxTools.swift:132,196,329` 把输出等于 `"(command completed with no output)"` 当成空文件；若文件内容恰好是该字符串会被误判为空。建议通过 `exitCode`/专用读取接口区分真实空输出，不用魔法字符串。
3. `file_edit` 非原子且无并发保护：`MuseSandboxTools.swift:192-207` 读-改-写之间可被并发工具或中断打断，可能丢编辑或写入半截内容（写入采用 shell 重定向直接截断目标文件）。建议临时文件 + 原子 `rename`，并为同一文件串行化。
4. 路径校验只要求绝对路径：`MuseSandboxTools.swift:219-236` 校验 `/` 前缀和 NUL，但允许 `/root`、`/etc`、`/var/poki/attachments`、`/var/poki/browser` 等 guest 路径；工具提示声称与 iOS app 数据隔离，但 routed buckets 可能包含附件/浏览器共享数据。若设计只允许工作区，建议将 file_* 限制到 `/var/poki/workspace`（或允许列表）；若保留全 guest 访问，应在安全说明中如实描述，并评估提示注入下的数据外带风险（guest 可联网运行命令）。
5. 与 nanoMuse 参考实现的差异未在测试中说明：`MuseSandboxToolsTests.swift:36` 测试名 `testMuseToolSchemasMatchNanoMuseContract`，但 schema 省略 nanoMuse 的必需 `tool_title` 参数，`shell_execute` timeout 默认 60/上限 600（nanoMuse 默认 900 且无上限），`file_read` 上限 200_000（nanoMuse `kMaxFileReadChars=80_000`），且未实现 nanoMuse 的二进制文件拒绝/hex 预览。若需求是“nanoMuse 风格”可接受，建议改名并记录有意差异；若要求契约兼容需补齐。
6. `MuseTerminalEntry.swift:2` 注释称“from the mode menu and settings”，实际仅 `HomeModePicker.swift:9` 与 `ModeQuickSwitch.swift:9` 使用，无设置入口；`MuseModeView.swift:39` 返回按钮无障碍标签仍为“Back to Poki Automation”，现语义只是关闭终端。建议修正文案/注释。
7. 旧 UI 文案残留：`PokiDetailsView.swift:181` 的 PokiMuse Toolbox footer 仍写“update downloads”（更新下载已移至 About）；`PokiDetailsView.swift:1182` 的 About 刷新按钮无障碍标签硬编码中文“检查更新”（与更新页原状一致，但与项目本地化规范不一致，建议改用 `AppLocalization`/三语资源）。
8. About 合并的 SwiftUI 静态风险：`PokiDetailsView.swift:1166` 在 `List` 中嵌入 `PokiUpdatesSections`（`PokimuseUpdatesView.swift:9-34` 的 `@ViewBuilder var body` 直接返回多个 `Section`/`if`）；需在 Simulator/真机确认分组样式与 NavigationLink 行行为正常（同类自定义 Section 视图在本项目已有先例，但本次无法动态验证）。`PokimuseUpdatesView`（203-243 行）保留为无路由引用的 standalone view，属死代码/兼容保留，可接受但建议后续清理或明确用途。
9. 测试覆盖缺口：`MuseSandboxToolsTests` 仅覆盖 schema 与纯函数/参数校验；未覆盖 `ChatModel.museActive` 与真实 ModeController 切换、非 Muse 模式执行门控、停止取消长命令、>64KB 文件 read/edit、file_write/edit 端到端（需 iSH）等 P0/P1 场景。`DecisionFallbackTests` 覆盖了 primary 失败后 chat 接管与下一次回 primary、同模型包装、无法构建时 ChatOnly，但未覆盖 `AccountDecisions.ask` 的 key 解析/超时/日志脱敏路径。
10. 更新/后台证据边界：About 内嵌刷新通过 `.task` + toolbar + `.refreshable` 触发，`scenePhase == .background` 调 `pauseDownloadIfNeeded()`；`PokimuseUpdatesModel` 为 `@Observable`，`@State` 持有可用。未在真机验证离开 About 页面后下载模型释放/暂停行为（与旧路由页面相同模式，非本次回归引入）。
11. 代码组织与越界检查：本次 17 个修改文件 + 3 个新文件均属于 G1-G4/测试范围，未发现无关模块改动；未发现密钥/令牌、本地绝对路径、调试输出进入提交内容。新增字符串 `Open Sandbox Terminal`/`Linux Terminal` 使用 `ModeCopy.text` 三语，工具描述/错误文本为英文模型接口文本；更新页既有中文硬编码属存量迁移，非新增泄露。

## 4. 各目标静态核验结论

### G1 启动流程（通过，静态）
- `PokiApp.swift`：`RootView` 已移除 `model.modes.showsMuse` 全屏 `MuseModeView` overlay；`showsTabBar`/`PokimuseTabBarVisibility` 删除 `showsMuse` 参数；启动 `tab = .chat`，首页不受 Muse 偏好覆盖。
- `ModeController.swift`：`showsMuse`、`museHiddenByUser`、`hideMuseForNow()`、`homeCaption` 已删除；持久化 `preference` 与 auto 决策逻辑保留（`init`/`select`/`start`/`runAutoDecision`/`rerunAutoDecision`）。
- 全局检索：`showsMuse`、`hideMuseForNow`、`museHiddenByUser`、`homeCaption` 在 `native/` 下无残留引用。
- `openMuseTerminal` 仅由 `HomeModePicker.swift:89-108` 与 `ModeQuickSwitch.swift:28-40` 显式按钮触发；设置值为 `RootView` 提供的 fullScreenCover 开关。

### G2 决策模型失败回退（通过，静态；保留观察项）
- `QuickFixes.decider` 委托 `makeDecider(in: .live)`；`makeDecider` 在选定账户模型无法构建（`AccountDecisions.decider` 返回 nil）时不直接返回 nil，而是 `combined(primary:nil, chat: chatDecision)`，由 `ChatOnlyDecider` 接管。
- `combined` 对 primary + chat 一律包装 `AuxiliaryDecider`（不再因 `chat.identity == identity` 跳过同模型）；每次 `decide` 均从 primary 开始，primary 失败/未运行（状态过大）/弱答案时交 chat，成功返回后下一次决策重新从 primary 开始——同模型与不同模型均满足“成功后交还决策模型”。
- `AuxiliaryDecider`：state 过大、primary 抛错、逐题缺失/低置信度（confidence<0.6 或 margin<0.15）触发 chat；primary 失败且 chat 缺答案时抛 `DeciderError`；primary 有答案而 chat 失败时保留 primary 答案；日志仅记录模型名/题数，不含 state/prompt/key。`ChatOnlyDecider` 记录“decision model unavailable”后直接转 chat。
- `AccountDecisions`：`chatDecision(storage:)` 将 `storage` 透传给 `piModel`、`ask`；`ask` 新增 `storage` 参数，`provider.piModel(id, storage:)`，非 custom 分支向 `ModelCredential.apiKey` 传入 `codexService/codexHome/modelKeysService`；custom 分支用 `CustomProviders.provider(piProvider: model.provider, storage:)` 解析 key（缺失时 `"none"` 作为占位，OpenCode Go 缺 key 已由 `chatDecision` 前置拦截）。未发现 key 进入日志（`failed` 对错误字符串做替换后截断）。
- 观察项（P2）：`AuxiliaryDecider.name` 仍是 primary 名称，chat 实际接管时 UI/日志显示 primary 名；`ChatOnlyDecider.name` 为 `"Chat model"`，若决策模型只是暂时不可用而下次可构建，需依赖每次 `config.decider()` 重新调用（`LiveCore.swift:32` 为闭包读取，当前实现正确）。

### G3 Muse 沙箱入口与工具（存在 P0/P1，见第 3 节）
- 选择 Muse 模式不再自动展示全屏终端：已确认 overlay 移除、`MuseModeView` 仅在 `museTerminalOpen` fullScreenCover 中呈现，首页选择模式只调用 `ModeController.select`。
- 工具实现：`MuseSandboxTools` 提供 `shell_execute`/`file_read`/`file_write`/`file_edit` 四个 schema；参数先校验（必填、类型、绝对路径、NUL、direction 枚举、timeout clamp），shell 参数均经 `shellQuote` 单引号转义（内嵌 `'` → `'\''`），未发现命令拼接注入；文件操作通过 iSH 的 `LinuxSandbox` 路径而不是直接 iOS 文件 API。
- 主要问题：P0-1 使模式激活不可靠；P1-1 截断破坏大文件；P1-2 停止不取消命令；P1-3 执行未按模式门控；P1-4 终端与聊天工作区不共享。ChatModel 的 loop 重建条件已包含 `loop.museSandbox == museActive`，并在 `Harness.taskInstructions`、`Harness.toolSpecs`（PiLoop 与 direct 路径）传入 `museSandbox`/`includeMuseSandbox`，但底层 `museActive` 取值错误导致这些接线被抵消。

### G4 更新中心与软件关于合并（通过，静态；存在布局/文案观察项）
- 旧 `DetailsRoute.pokimuseUpdates` 及 `PokiDetailsView` 设置列表中的 Update Center 行已移除；全局检索无 `pokimuseUpdates` 路由残留（`PokimuseUpdatesView` 作为独立视图保留但无导航入口）。
- `PokiApp.swift:236` 与深链 `case "updates"`（811-812 行）均改为打开 `DetailsRoute.about`；账号／签名提示的 `.updates` 跳转也指向 About。
- `AboutSettingsView`（`PokiDetailsView.swift:1100-1207`）新增 `@State updatesModel`、刷新 toolbar、`.refreshable`、`.task` 首次加载、`scenePhase == .background` 暂停下载；通过 `PokiUpdatesSections(showCurrentVersion: false)` 复用更新 sections，不重复当前版本行。
- 静态风险：About 的 List 内嵌多 Section 的自定义 View、Standalone 更新页保留无路由、部分中文硬编码/旧 footer 文案，见 P2-7/8。

### G5 构建与发布证据、G6 多智能体审计
- G5/G6 为 lead 侧执行与流程项；本人作为独立审计智能体完成只读审计并输出本报告。构建/IPA/本地化证据见第 5 节（由 lead 提供，未由本人复跑）。

## 5. lead 提供的构建与验证证据（核验节，原样记录）

- 本地化：`python tools/l10n/check_zh.py` 退出码 0；8 个 String Catalog 3487 keys，0 缺口；源码 22709 字面量/2304 本地化调用点，0 未解析 key。
- 所有改动/新增 Swift 文件（20 个，含测试）通过 WSL `swiftc -parse`，退出码 0。
- WSL `xcodebuild`（0.2.0-alpha，arm64，Release 无签名）成功：`BUILD SUCCEEDED=1`、`LM_SKIP=0`、`errors=0`（日志 1711 行）；App Intents：Poki 12 actions/2 App Shortcuts，Widget 9 actions。
- IPA：`/home/simbox/projects/pokimuse-ios/dist/PokiMuse-0.2.0-alpha.ipa`，81,453,132 字节，SHA-256 `e6cb46576793666affc8f405ff8ec9e14abd66308d86c8cd5cd0fd57a45c6952`；`verify-ipa.sh` 输出 `IPA_VERIFY_OK`；launcher=real，codex_voice=fallback。
- 工作区副本：`build/ui-fix/PokiMuse-0.2.0-alpha-ui-fix.ipa` 与 `BUILD-INFO-0.2.0-alpha-ui-fix.json`（已同步复制）。
- 证据解读：上述证据证明编译、资源本地化和 IPA 打包成功；不覆盖本报告 P0-1/P1-1~P1-4 的运行时行为，也未包含 `PokiTests` 执行结果。

## 6. 修复优先级建议

1. 立即修复 P0-1（统一 ModeController 实例），并新增 Mode 切换工具声明测试。
2. 修复 P1-1（文件工具脱离截断输出）和 P1-2（停止取消沙箱命令）；这两项涉及数据完整性与用户可感知的停止语义。
3. 修复 P1-3（执行门控）与 P1-4（工作区语义统一/文档澄清）。
4. 处理 P2 项（退出码错误语义、占位串、原子写、路径范围、文案/测试命名、About 布局验证），补充单元/集成测试并执行 `PokiTests`。
5. 修复后重新构建/IPA 验证；在 Simulator 或真机验证：启动直接首页、选择 Muse 不自动进终端、Muse 对话可调用四个沙箱工具且非 Muse 不可调用、停止长命令、About 内嵌更新列表与后台暂停。

## 7. task-6 复核：P0/P1 修复验证（2026-12-20）

### 7.1 复核结论

- **仍存在的 P0：无。仍存在的 P1：无。** 上一轮列出的 P0-1 与 P1-1~P1-4 均有对应代码改动，静态复核成立。
- 仍需保留的 P2 与未验证项见 7.3；这些不构成当前交付阻断，但应在真机走查时确认，并在后续迭代清理。

### 7.2 逐项复核

1. **P0-1 已修复**：`ChatModel.swift:341` 改为 `private var museActive: Bool { app.modes.active == .muse }`；`app` 为 `ChatModel` 持有的 `AppModel`，`app.modes` 即 `AppModel.init`（`AppModel.swift:460`）创建并经 `PokiApp.swift:549` 注入环境的同一实例。全局检索不再有 `ModeController.shared` 在业务路径中的引用。`modelLoop`（`ChatModel.swift:1366-1390`）在 reuse 条件中比较 `loop.museSandbox == museActive`，模式变化会重建 loop；`taskInstructions`/`toolSpecs`/direct 路径声明均按该值传入。
2. **P1-1 已修复（文件工具脱离 LinuxSandbox 截断输出）**：`MuseSandboxTools.swift:122-211,215-293` 已删除 `cat`/`printf` 文件路径与 `noOutputPlaceholder`/`readCommand`；`file_read`/`file_write`/`file_edit` 改用 `PokiFsRouter.shared.hostURL(forGuest:session:)` + `FileManager`/`Data` 宿主机 API。`fileURL` 仅允许 `/var/poki/workspace` 及子路径，拒绝 `..` 组件、空路径/NUL，并通过 `resolvingSymlinksInPath` 验证目标（存在时）或父目录（不存在时）仍在 workspace 内；`readTextFile` 拒绝目录、>4MB、前 8192 字节含 NUL 的二进制与非 UTF-8；`file_write` 用 `.atomic` 覆盖或 `FileHandle` 追加；`file_edit` 全量读取→替换→`.atomic` 写回，并要求结果 ≤4MB。工具描述与 instructions 已同步限定 `/var/poki/workspace`。
3. **P1-2 已修复（停止取消 + 任务取消）**：`ChatModel.swift:1680-1681` 在 `stop` 中发起 `LinuxSandbox.shared.cancel(session: MuseSandboxTools.workspaceSession)`；`LinuxSandbox.swift:130-132,143-145` 在入口和取得槽位后检查 `Task.isCancelled`，并在 `LinuxShellExecutor.run` 外包 `withTaskCancellationHandler(onCancel:)` 触发 `cancel(session:)`；`MuseSandboxTools` 四个 handler 入口均检查 `Task.isCancelled`。静态链路可覆盖停止长 `shell_execute` 与取消等待槽位/执行中的命令。
4. **P1-3 已修复（执行前模式/名称门控）**：`MuseSandboxTools.swift:77-83` 新增 `handles(_:)`；`ChatModel.swift:1889-1895` 先判断 `handles`，再 `guard museActive`，不满足返回 `isError: true` 且不进入 `perform`；`perform` 统一以 `MuseSandboxTools.workspaceSession` 调用。非 Muse 模式下沙箱工具名不再执行。
5. **P1-4 已修复（共享工作区）**：新增 `MuseSandboxTools.workspaceSession = "muse-mode"`（`MuseSandboxTools.swift:15`）；`MuseModeView.swift:13` 与 `ChatModel.swift:1893` 均使用该常量；`MuseModeView.swift` 返回按钮无障碍标签改为 `Close Sandbox Terminal`；`MuseTerminalEntry.swift:2` 注释更正为 mode menu 与 home picker。聊天工具与按需终端现在映射到同一会话目录（`LinuxSessions/muse-mode/workspace`）。
6. **测试补充**：`MuseSandboxToolsTests.swift:104-124` 增加 `handles`/`workspaceSession` 与越界路径拒绝（`/etc/hosts`、`/var/poki/workspace/../attachments/secret`）用例；仍无 `PokiTests` 实际运行结果（见 7.3）。

### 7.3 复核后剩余观察项（均 P2，不阻断）

- `file_write` 的 `append: true` 未检查追加后总大小：只校验本次 `content` ≤4MB（`MuseSandboxTools.swift:165-167`），对已接近/超过 4MB 的文件继续追加可超出上限；随后 `file_read`/`file_edit` 会以 >4MB 拒绝，行为不一致。建议追加前校验现有大小 + 新内容 ≤ `maxTextFileBytes`。
- `file_edit` 仍是宿主机读-改-写，跨进程/并发工具下存在 lost update 可能（`.atomic` 保证单次写入不半截，但不提供读改写事务）；`file_write` 的 `append` 非原子。属可接受的 P2，后续可用文件锁/临时文件 rename 强化。
- 取消粒度为会话级：`cancel(session:)` 与 `workspaceSession` 使停止一个聊天任务会取消同一 session 的其它在途 Muse 命令（包括按需终端中运行的命令），且所有 Muse 会话共享同一 `muse-mode` 工作区。若产品希望多对话/终端并发隔离，应改用每对话/每任务 session 或按命令 id 取消。
- `readTextFile` 二进制检测只看前 8192 字节（`MuseSandboxTools.swift:254`），NUL 出现在更后面的文件仍可能通过 UTF-8 解码；与 nanoMuse `file_read` 契约仍有差异（尚无 `tool_title`、上限/超时不同），`testMuseToolSchemasMatchNanoMuseContract` 名称建议改为“style contract”或在文档记录差异。
- `shell_execute` 非零退出码仍不置 `isError`（仅 `timedOut || exitCode == -1`，`MuseSandboxTools.swift:119`）；`sliceRead` 对空文件/仅首字符换行与 `maxLength` 边界仍有细小边界，属于 P2。
- ~~`docs/merge/IMPLEMENTATION-0.2.0-alpha.md` 的 2026-12-20 小节仍写“`ChatModel` 以 `ModeController.shared.active == .muse` 判定”~~ **已修复（复核）**：lead 已将 `docs/merge/IMPLEMENTATION-0.2.0-alpha.md:44` 更新为“以注入的 `app.modes.active == .muse` 判定”，并补充了 `handles`/模式门控、文件工具限制、任务取消与共享 `workspaceSession` 说明，与代码一致。
- About/Updates 的静态布局（List 内嵌多 Section 自定义 View）与更新下载后台暂停仍待 Simulator/真机走查；重建证据（`swiftc -parse`、`xcodebuild`、`IPA_VERIFY_OK`）仅覆盖编译与打包。

### 7.4 复核所用构建证据（lead 提供，未由审计复跑）

- WSL `xcodebuild`（0.2.0-alpha，arm64，Release 无签名）成功：`BUILD SUCCEEDED=1`、`LM_SKIP=0`、`errors=0`；App Intents 12 actions/2 App Shortcuts，Widget 9 actions。
- 新 IPA：81,453,132 B，SHA-256 `e6cb46576793666affc8f405ff8ec9e14abd66308d86c8cd5cd0fd57a45c6952`；`verify-ipa.sh` 输出 `IPA_VERIFY_OK`；`launcher=real`，`codex_voice=fallback`。
- 改动文件 `swiftc -parse` exit 0。
- 仍未提供 `PokiTests` 实际执行结果；建议交付前在真机或可用的 Simulator 运行 XCTest 并走查：Muse 切换后四工具声明、非 Muse 调用被拒、停止长命令、>64KB 文件 read/edit 不损坏、终端与聊天文件互通、About 更新页与后台暂停。

