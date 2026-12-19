# PokiMuse Muse 实时状态条 / UUID token / 流式实时终端 独立审计（2026-12-20，含修复复核）

## 1. 结论（修复复核后）

- **最终结论（2026-12-20，交付证据核对后）：P0 = 0，P1 = 0，P2 = 8 项（均为质量/残余边界项，保留）**。原 P1-1 已通过新增 `PokiUITests/MuseSandboxLiveUITests.swift` 关闭（静态核对；XCUITest 尚未运行，见第 8 节）；原 P2-1、P2-2、P2-6、P2-7 已修复并通过静态复核及最终重建编译；P2-3/P2-4/P2-5/P2-8 保留，P2-9 部分收敛，P2-10/P2-11 为待实机/实跑验证项。最终交付证据（最终 IPA/BUILD-INFO、git/Release、live 更新输出）见第 8 节，本审计已在本地独立核对 IPA 大小/SHA-256、BUILD-INFO、commit/tag 与远端 refs。
- **生产链路静态成立**：状态条在 Muse 模式读取 `@MainActor @Observable` 的 `MuseSandboxRuntime.shared`，开始/流式输出/结束立即更新；活动由 UUID token 保护，旧 token 不能清除/结束新活动；`ChatModel.stop()` 调 `resetForStop()` 并清本地标题；状态条主按钮与终端按钮都走 `requestTerminalOpen(via: openMuseTerminal)` → `PokiApp.swift:351` `museTerminalOpen = true` → `fullScreenCover` 呈现 `MuseModeView → MuseLinuxSandboxView(sessionID: workspaceSession)`；终端视图直接渲染共享 `runtime.lines`，无本地 transcript。
- **修复复核摘要**：
  - **P1-1（关闭，静态）**：新增 `native/ios-app/PokiUITests/MuseSandboxLiveUITests.swift`（52 行）：`launchChat(mode:)` 以 `-pokiChat empty -pokimuse.mode.preference <mode> -AppleLanguages (en)` 启动真实 `XCUIApplication`；`testMuseStatusStripAndTerminalButtonOpenLiveTerminal` 断言 `app.buttons["muse.statusbar"]` 与 `muse.statusbar.terminal` 存在，点主状态条断言 `modes.muse.screen` 与 `modes.muse.linux` 出现、点 `modes.muse.back` 返回后再点终端按钮再次出现并返回；`testMuseStatusStripHiddenOutsideMuseMode` 以 `poki` 模式启动，等 `capsule.field` 出现后断言两按钮不存在。静态核对：`ModeController.Keys.preference = "pokimuse.mode.preference"`（`ModeController.swift:17`）、`init` 直接按该值设 `active`（`:52,61-65`），`pokiChat` 为 `empty` 时 `bare` 仅为 `backdrop`（`ChatView.swift:80,129`），状态条在底栏渲染；两按钮 identifier 与 `MuseModeView`/`MuseLinuxSandboxView` 的 `modes.muse.screen`/`modes.muse.linux`/`modes.muse.back` 均在源码存在；`PokiUITests` 以目录 `PokiUITests` 入 target。原 `MuseSandboxRuntimeTests.swift:216-227` 仍保留，仅作 runtime 两次调用计数（名称/注释仍含 `commandAction`，见 P2-9）。
  - **P2-1（已修）**：`MuseSandboxRuntime.swift:153-168` 新增纯函数 `resolvedReadiness(prepared:rootfsInstalled:didResetWhileBooted:)`：`!rootfsInstalled || didResetWhileBooted → .notInstalled`，否则 `prepared ? .ready : .rootfsInstalled`；`refreshReadiness` 在 `await` 后读取 `installed` 与 `resetWhileBooted` 再解析。`LinuxSandbox.prepare()`（`LinuxSandbox.swift:84-92`）已把 `didResetWhileBooted` 的 `needsRelaunch` guard 移到 `if isPrepared { return }` 之前。新增 `MuseSandboxRuntimeTests.swift:295-302` `testResolvedReadinessHonorsMissingOrResetRootfs` 覆盖 ready/rootfsInstalled/notInstalled/重置后 booted/已准备但缺 rootfs 五组。
  - **P2-2（已修）**：`MuseLinuxSandboxView.swift:81-83` 改为 `.onChange(of: runtime.lines.last?.id)`，行数达 800 上限轮转时最后一行 id 仍变化，自动滚动继续触发；清空时 last 变 nil，`scrollToBottom` 在 activity/manual 均无时安全返回。
  - **P2-6（已修）**：`MuseSandboxStatusBar.swift:221-226` 的 `summary.detail` 改为 `.lineLimit(2)` + `.minimumScaleFactor(0.7)`，`/var/poki/workspace` 不再因单行 tail 截断优先丢失；大字号下可能使状态条高度略增，需真机/Simulator 视觉确认（并入第 8 节）。
  - **P2-7（已修）**：`MuseSandboxRuntime.swift:66,153-160` 新增 `readinessGeneration`：主线程递增并捕获 `generation`，`await isSandboxPrepared()` 后 `guard generation == readinessGeneration else { return }`，旧刷新结果不能覆盖新结果；无 await 穿插的 `installed/resetWhileBooted` 读取在同一主线程段内一致。
- **最终构建证据（已核对）**：P2 修复 + UI 测试文件 + `resolvedReadiness` 后的最终重建：版本 0.2.2-alpha build 3；xcodebuild `LOG_LINES=678`、`BUILD SUCCEEDED=1`、`LM_SKIP=0`、`error:=0`；`verify-ipa.sh IPA_VERIFY_OK`，Info.plist `CFBundleShortVersionString=0.2.2-alpha`、`CFBundleVersion=3`、arm64、signature=none。本地独立核对：`dist/PokiMuse-0.2.2-alpha.ipa` = 81,543,827 B，SHA-256 `f04fe46bf26b9512e3c859ca1a05239061b0698efd92afbf41fd454afb789b42`；`dist/BUILD-INFO-0.2.2-alpha.json` = 528 B，`version=0.2.2-alpha`、`build=3`、`size_bytes=81543827`、`sha256` 同值、`arch=arm64`、`minimum_os=18.0`。此 hash 取代修复前 `bbd10df0…2c5c2d2f`（81,543,498 B），后者不再是交付证据。
- **限制**：只读静态审计 + 已落地构建/资产/refs 的独立本地核对；`PokiTests`/`PokiUITests` 未实际运行（无 Simulator/真机），iSH 实时流与 UI 布局/截图未实机走查；以下“已修/关闭”中代码部分为静态核对，动态验收项见第 8 节。

## 2. 审计范围与方法

- 工作区：`D:\workspaces\deepseekworkspace\pokimuse`；首轮静态审计基线 HEAD `c21ef3c`（工作树未提交），修复复核在 lead 最终提交 `ab5bc2a96b76bd90d0e34eaa92a5f8716dd28d4c`（tag `v0.2.2-alpha`）对应源码上进行。只读审查（唯一写入本报告 `docs/merge/AUDIT-MUSE-LIVE-2026-12-20.md`；本报告已随 `ab5bc2a` 提交，随后追加最终证据章节）。
- 审查对象：`MuseSandboxRuntime.swift`（202 行）、`MuseSandboxTools.swift`、`ChatModel.swift:1700-1712,1917-1939`、`LinuxSandbox.swift`、`MuseSandboxStatusBar.swift`、`MuseLinuxSandboxView.swift`、`PokiTests/MuseSandboxRuntimeTests.swift`（17 个测试）、`MuseSandboxStatusBarTests.swift`（10 个测试）、新增 `PokiUITests/MuseSandboxLiveUITests.swift`（2 个 UI 测试）。
- 复核方法：重读修复后源码与完整 diff；核对 `ModeController` 启动参数解析、`ChatView` 启动样例下状态条可见性、`PokiUITests`/`PokiTests` 目录扫描、按钮与页面 identifier 是否与 UI 测试一致；复核 `refreshReadiness` 并发与重置边界；对照原报告逐项关闭/保留。
- 范围外可见改动：`VERSION`/`project-base.yml` 0.2.2-alpha build 3、`build-ipa.sh` 默认 build 3、`Updates/*` UA 版本字符串。发布资产、git/Release/live 证据见第 8 节。

## 3. P0（阻断）

- 无。未发现数据竞争崩溃、旧 token 清掉新状态、终端点击断链、越权/泄漏或回归上一轮 Muse 门控的问题。

## 4. P1（高优先级）

- 无（P1-1 已关闭，静态）。

### 4.1 原 P1-1 关闭依据（静态）
- 原缺口：`MuseSandboxRuntimeTests.testStatusBarAndTerminalButtonShareSameOpenAction` 不触达视图/按钮，G6 的“点击打开终端”缺少真实 UI/集成保护。
- 现覆盖：`MuseSandboxLiveUITests.swift:21-43` 真实启动应用点击 `muse.statusbar` 与 `muse.statusbar.terminal`，断言 `modes.muse.screen`/`modes.muse.linux` 出现并经 `modes.muse.back` 返回；`:45-51` 在 `poki` 模式断言两按钮不存在，覆盖 G5 模式门控。代码路径与 identifier 静态一致。
- 关闭条件（静态已满足）：测试把点击动作与真实 SwiftUI 按钮、环境闭包、`fullScreenCover` 呈现串起来；若两个 Button 的 action 被改为空、终端按钮被删或非 Muse 模式仍渲染，UI 测试会失败（前提是测试可运行并通过）。
- **残余风险（并入 P2-9/P2-10）**：UI 测试尚未运行；`modes.muse.screen`/`modes.muse.linux` 是加在普通 `VStack` 上的 identifier（未显式 `.accessibilityElement(children: .contain)`），能否被 `app.descendants(matching: .any)[id]` 命中需 Simulator 实跑确认；`ChatModel` 活动/title/stop 与 `onLine → appendOutput` 仍缺单测（原同批缺口，非本 P1 核心）。

## 5. P2（中/低优先级与残余项）

1. **P2-1 残余文案边界（已修功能，文案未区分）**：重置 rootfs 后 `didResetWhileBooted = true` 被 `resolvedReadiness` 归入 `.notInstalled`，状态条显示 “首次使用会准备 Alpine Linux · /var/poki/workspace”，但实际需要的是重启 App 而非首次安装；终端内 `resetRootfs` 已追加“请重新打开 App 后再次进入 Muse 沙箱”。如需更准确可增加 `.needsRelaunch` 状态或该场景专属文案。
2. **P2-3（保留）流式粒度为整行，超时路径残行可能排在结束行之后**：`ISHShellExecutor.m:1158-1188` 仅按 `\n` 回调，无换行输出/回车进度在 EOF 或超时 `:1145-1155` 才 flush；`LinuxShellExecutor.swift:137-156` 超时工作项在 utility 队列直接 resume，残行回调经 main queue，可能晚于 `finishActivity` 的 `✓/✗` 行。主路径正常退出时 completion 在 main queue 200ms drain 后执行，顺序基本有保证；不影响状态/token 正确性。
3. **P2-4（保留，设计语义）旧 token 输出仍追加**：`appendOutput` 只打 `token` 标签，不校验当前活动；`MuseSandboxRuntimeTests.swift:137-141` 明确接受；G3 状态隔离成立，但 stop/新任务后旧输出可能混入终端显示。
4. **P2-5（保留，既有与共享会话副作用）**：`ChatModel.stop()` 取消 `muse-mode` session 会同时终止终端手动命令；`manualRunning` 为视图本地 `@State`，关闭终端重开丢失运行指示；手动命令不进入聊天状态条（仅 runtime.activity）。
5. **P2-8（保留）全局单例 transcript 常驻**：`lines` 上限 800×4000 字符，跨会话保留，仅手动清空/重置清除；`appendOutput` 丢弃纯空白行、长行截断带 `…`。上限满足，长期多会话可考虑清理策略。
6. **P2-9（部分收敛）剩余测试质量/覆盖缺口**：`MuseSandboxRuntimeTests.swift:216-227` 仍名 `testStatusBarAndTerminalButtonShareSameOpenAction` 且注释提 `commandAction`，实际只测 runtime 两次调用计数——真实按钮已由 UI 测试覆盖，建议改名/改注释删去误导；仍缺 `ChatModel.performCall` 的 `startActivity → finishActivity/failed → clearActivity`、`stop() → resetForStop`、`museToolTitle` 同步测试；仍缺 `MuseSandboxTools.runShell` 的 `onLine → appendOutput` 流式桥接测试；`refreshReadiness` 只测纯函数 `resolvedReadiness`，未测 generation 守卫与启动/重置后的异步状态；视图无障碍 label/hint/value 挂载未测。
7. **P2-10（新，UI 测试待执行风险）**：`MuseSandboxLiveUITests` 仅静态核对。需在 Simulator/真机实跑确认：① `modes.muse.screen`/`modes.muse.linux` 容器 identifier 能被 `descendants(matching: .any)` 命中（`MuseModeView`/`MuseLinuxSandboxView` 未加 `.accessibilityElement(children: .contain)`）；② `-pokiChat empty -pokimuse.mode.preference muse` 下首启 curtain/welcome/whatsNew 不遮挡底栏；③ `.accessibilityElement(children: .contain)` 包裹后两个状态条按钮仍是可命中 `buttons`；④ 点击状态条主区域时终端按钮不与主按钮命中重叠。
8. **P2-11（残余视觉/布局未验证）**：P2-6 改为两行后状态条高度在大字号/长工作区文案下会增长，可能在运行开始/结束时引起输入区轻微上下移动；`MuseLinuxSandboxView` 无显式 `import Foundation`（依赖 SwiftUI 传递导入，构建已通过）属可读性小债；`TimelineView(.periodic(from: startedAt, by: 1))` 以过去时间起点，长时间活动依赖系统快进。

## 6. 各目标静态核对（复核后）

### G1 Muse 模式实时展示执行状态并支持点击查看终端 — 静态通过
- 状态条 `ChatView.swift:228-230` 位于输入区上方；`MuseSandboxStatusBar.body:135-141` 仅 `.muse` 显示；两按钮均 `live.requestTerminalOpen(via: openMuseTerminal)`（`:146-165`）→ `PokiApp.swift:351` → `fullScreenCover` `:353-355` → `MuseModeView` → `MuseLinuxSandboxView(sessionID: workspaceSession)`。
### G2 状态条字段与即时更新 — 静态通过
- `MuseSandboxStatusPresenter.summary:26-70` 显示 activity.title、ProgressView、`TimelineView` 秒表、readiness+workspace；`readinessDetail` 三态含 `/var/poki/workspace`；`detail` 两行可缩放（`:221-226`）。开始/输出/结束在 `ChatModel.swift:1923-1936` 与 `MuseSandboxTools.swift:129-149` 主线程即时写入。
### G3 UUID token 与 stop — 静态通过
- `startActivity/finishActivity/clearActivity/resetForStop`（`MuseSandboxRuntime.swift:82-111`）token 守卫；`ChatModel.swift:1921-1937` defer 清活动与 `museToolTitle`，`:1700-1709` stop 清 runtime 与本地；`museToolTitle = runtime.activityTitle ?? displayTitle` 与 runtime 同步。
### G4 实时终端共享输出/会话/workspace — 静态通过（带 P2-3/P2-5）
- `MuseLinuxSandboxView.swift:8,50-89,245-275` 共享 `sessionID = workspaceSession`，`ForEach(runtime.lines)`，`onChange(of: runtime.lines.last?.id)` 自动滚动，手动命令与工具同 session 同 workspace；`onLine` 主队列 `MainActor.assumeIsolated` 或 `Task { @MainActor }`，线程安全；无本地 transcript；启动只 prepare+refreshReadiness。
### G5 仅 Muse 显示 — 静态通过
- `MuseSandboxStatusBar.swift:135-141` `modes.active == .muse` 门控；UI 测试 `testMuseStatusStripHiddenOutsideMuseMode` 已补（待跑）。
### G6 测试覆盖 — 静态通过（待运行验证）
- Runtime 17 个测试 + StatusBar 10 个测试 + 新增 2 个 UI 测试；P1-1 UI 覆盖已补；残余见 P2-9/P2-10。
### G7 回归/安全 — 静态通过
- `MuseSandboxTools.handles`/`museActive` 门控、`/var/poki/workspace` 文件校验、取消路径未回退；`LinuxSandbox` 仅新增只读 `isSandboxPrepared` 并调整 `prepare` guard 顺序（重置后正确抛 `.needsRelaunch`）；无新增日志/网络/权限面，终端输出仅内存 `Text(verbatim:)` 渲染且有 800×4000 上限；`PokiUITests` 目录扫描自动纳入新文件。

## 7. 测试有效性（复核后）

- **新增 UI 测试**：直接以真实 `XCUIApplication` 点击两个 identifier 并验证终端页面与返回，针对原 P1-1 的“按钮未接线/被删/模式门控失效”能失败（未运行）。
- **Runtime/StatusBar 单测**：token stale、stop、上限、清洗、legacy fallback、readiness 纯函数均已覆盖；新 `testResolvedReadinessHonorsMissingOrResetRootfs` 能抓住原 `.ready` 误报。
- **仍弱/缺**：`testStatusBarAndTerminalButtonShareSameOpenAction` 名称/注释仍误导（保留为计数测试）；缺 ChatModel/onLine 桥接/异步 readiness generation 测试；UI 测试执行结果未提供。

## 8. 最终交付证据与限制（2026-12-20 核对）

### 8.1 最终构建与 IPA（lead 提供构建日志；本审计本地独立核对文件/哈希/JSON）
- 版本 0.2.2-alpha build 3（含 P2-1/2/6/7 修复、`MuseSandboxLiveUITests.swift`、`resolvedReadiness` 及对应单测）。xcodebuild：`LOG_LINES=678`、`BUILD SUCCEEDED=1`、`LM_SKIP=0`、`error:=0`。
- `verify-ipa.sh IPA_VERIFY_OK`：`CFBundleShortVersionString=0.2.2-alpha`、`CFBundleVersion=3`、arm64、signature=none。
- 本地独立核对：`dist/PokiMuse-0.2.2-alpha.ipa` = 81,543,827 B，SHA-256 `f04fe46bf26b9512e3c859ca1a05239061b0698efd92afbf41fd454afb789b42`；`dist/BUILD-INFO-0.2.2-alpha.json` 528 B，字段 `version=0.2.2-alpha`、`build=3`、`size_bytes=81543827`、`sha256=f04fe46b…9b42`、`arch=arm64`、`minimum_os=18.0`、`built_at=2026-12-20T03:37:04+08:00`。旧 `bbd10df0…`（81,543,498 B）已被取代。

### 8.2 Git 与 Release（lead 提供 Release 元数据；本审计核对本地 commit/tag 与远端 refs，并直连 Gitee API 核对）
- commit `ab5bc2a96b76bd90d0e34eaa92a5f8716dd28d4c`（`fix(pokimuse): show Muse sandbox status and stream live terminal output`），tag `v0.2.2-alpha` 指向同一 commit；`git show --stat` 共 19 文件（含 `MuseSandboxRuntime.swift` 202 行、两新单测、`MuseSandboxLiveUITests.swift` 52 行、最终 dist IPA/BUILD-INFO、docs、版本/UA 更新）。
- `git ls-remote`（origin）独立核对：`refs/heads/pokimuse` 与 `refs/tags/v0.2.2-alpha` 均为 `ab5bc2a96b76bd90d0e34eaa92a5f8716dd28d4c`；dist IPA/BUILD-INFO 已随该 commit 提交，与 Release 资产同步。
- Release（lead 提供并部分独立核对）：GitHub release id `489389890`、tag `v0.2.2-alpha`、`prerelease=true`，assets `BUILD-INFO.json` 528 B + `PokiMuse-0.2.2-alpha.ipa` 81,543,827 B；Gitee release id `1481509`、tag `v0.2.2-alpha`、`prerelease=true`，同名资产 URL 可访问，两端 IPA HEAD 200。本审计直连 Gitee API 核对到 `id=1481509`、`tag_name=v0.2.2-alpha`、`target_commitish=ab5bc2a96b76bd90d0e34eaa92a5f8716dd28d4c`、`prerelease=true` 且正文含最终大小/SHA-256；GitHub API 匿名请求遇 rate limit，以 lead 提供的 release id/资产数据与本地/远端 git refs 为准。

### 8.3 Live 更新检查（lead 在最终源码 WSL 编译运行）
- `verify-updates-live`：`SOURCE=gitee COUNT=2`、`LATEST_TAG=v0.2.2-alpha`、`BUILD_INFO version=0.2.2-alpha BUILD=3 SIZE=81543827 SHA256=f04fe46b…9b42`、`IPA_URL_ALLOWED=true`；`INSTALLED=0.2.1-alpha(2) RELATION=updateAvailable SUMMARY=发现新版本 HAS_UPDATE=true`；`AFTER_INSTALL=0.2.2-alpha(3) RELATION=upToDate SUMMARY=已是最新版本`；`UPDATE_LIVE_OK`。
- `verify-updates-model-live`：`SOURCE=gitee LATEST=v0.2.2-alpha BUILD_INFOS=[0.2.2-alpha build 3] ERRORS=0`；`0.2.1-alpha(2) RELATION=updateAvailable HAS_UPDATE=true MODEL_UPDATE_OK`；`0.2.2-alpha(3) RELATION=upToDate HAS_UPDATE=false MODEL_STATE_OK`。

### 8.4 仍未闭合的验证限制（不改变 P0/P1 = 0；残余 P2-3/4/5/8/9/10/11 保留）
1. **测试运行**：`PokiTests`（含 `MuseSandboxRuntimeTests` 17 个、`MuseSandboxStatusBarTests` 10 个）与 `PokiUITests`（含 `MuseSandboxLiveUITests` 2 个）未实际运行（无 Simulator/真机），仅源码静态核对与编译。需实跑确认 UI 测试可命中 `modes.muse.screen`/`modes.muse.linux` 与两个状态条按钮、模式隐藏用例稳定通过，并确认单测全绿。
2. **真机/Simulator 视觉与实时流**：验证状态条中文/英文、浅深色、最大字号两行 detail 与 `/var/poki/workspace` 完整可见、运行/结束切换不遮挡输入区、点击跳转与返回、非 Muse 模式隐藏；iSH 实际流式输出/超时残行顺序未实机走查（P2-3）。
3. **残余 P2**：P2-1 重置后“首次使用”文案未区分需重启；P2-3 整行缓冲与超时行序；P2-4 旧 token 输出仍追加（按设计）；P2-5 共享 session 的 stop 联动与 `manualRunning` 本地状态；P2-8 全局 transcript 常驻；P2-9 测试质量/ChatModel/onLine 集成缺口及误导性旧测试注释；P2-10 UI 测试容器 identifier 命中待实跑；P2-11 大字号两行高度变化与传递 import Foundation 小债。
4. **结论边界**：本报告确认最终交付物（源码修复、最终 IPA/BUILD-INFO、commit/tag、GitHub/Gitee Release、live 更新输出）与静态验收一致，**最终结论 P0 = 0、P1 = 0**；动态 UI/XCTest 实跑与实机走查列为未执行限制，不宣称已通过。

