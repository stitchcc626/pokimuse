# pokimuse 0.2.1-alpha 实现、根因与验证记录

- 基线：`47520ad`（0.2.0-alpha 第二轮修复）；分支 `pokimuse`。
- 版本：`0.2.1-alpha`（build 2）；WSL Ubuntu 22.04 / simbox / x86sim，Release arm64 无签名。
- 交付：`dist/PokiMuse-0.2.1-alpha.ipa`（81,482,312 B，SHA-256 `4a3836756585019b1e87437ac57027f8f5b89ada383573afbad3b6560f62d94c`）、`dist/BUILD-INFO-0.2.1-alpha.json`。
- Release：GitHub / Gitee `v0.2.1-alpha`（prerelease），资产 `PokiMuse-0.2.1-alpha.ipa` + `BUILD-INFO.json`。

## 逐项：根因 → 改动 → 复现/证据

### 1. Muse 沙箱体验（G1）

**根因**
- 0.2.0 只在 Poki 聊天里加入 Muse 工具，没有 nanoMuse 的步骤反馈：工具没有 `tool_title`，聊天界面没有“Muse 沙箱”入口状态/沙箱就绪信息/当前工具标题/按需终端入口；已安装旧版还因更新未送达停留在旧 WebView 体验。
- nanoMuse 对照：工具调用统一带用户语言的 `tool_title`，聊天中可见当前处理步骤与“正在处理”状态，终端按需从工具状态打开；沙箱本身作为代理默认环境，不需要用户手动在终端敲命令。

**改动**
- `native/ios-app/Poki/Modes/MuseSandboxTools.swift`：四个工具 schema 增加必填 string `tool_title`（5–10 词用户语言摘要），instructions 要求每次调用携带；执行层不强制校验（缺失时回退工具名，避免模型漏字段直接阻断操作）。
- `native/ios-app/Poki/Modes/MuseSandboxStatusBar.swift`（新）：仅 `modes.active == .muse` 显示；标题 “Muse 沙箱 · iSH Linux”；显示 Alpine 就绪/首次准备、`/var/poki/workspace`；有活动工具时显示 “正在执行：<tool_title>” + 进度；右侧“终端”按钮调用 `openMuseTerminal`；三语通过 `ModeCopy.text` + `Text(verbatim:)`，accessibilityLabel/Value 与 `muse.statusbar` / `muse.statusbar.terminal` 标识。
- `native/ios-app/Poki/Chat/ChatView.swift`：在 `bottomBar` 的 VStack 中（输入区上方）插入状态条，保持 720 宽/18pt 边距。
- `native/ios-app/Poki/Chat/ChatModel.swift`：新增 `private(set) var museToolTitle: String?`；`performCall` 在 Muse 工具执行前读取 `args["tool_title"]`（空则工具名）设置，`defer` 以 UUID token 仅清理本次标题；`stop()` 清理；模式/工具门控与共享 `workspaceSession = "muse-mode"` 保持。
- 已存在架构未变：iSH Alpine rootfs、`/var/poki/workspace`、工具仅 Muse 模式声明/执行、宿主机路由文件 API、停止取消沙箱会话。

**复现**
1. 在 0.2.0 旧版选择 Muse 沙箱：界面仍是普通 Poki 聊天/旧 WebView，无 Muse 状态条、无工具步骤标题/终端快捷入口。
2. 0.2.1-alpha 中切换模式到 “Muse 沙箱”：输入区上方立即出现 “Muse 沙箱 · iSH Linux” 状态条与终端按钮；电脑端/真机请求沙箱内 shell/file 任务时状态条显示当前 `tool_title`；切回 Poki/自动模式状态条立即消失，模型无法执行 Muse 工具。

**证据**
- `MuseSandboxToolsTests`：四个工具 required/properties 增加 `tool_title`，新增 `testMuseToolSchemasRequireStringToolTitle`；原工具有效/拒绝路径保持不变。
- 构建与 IPA 校验通过（见下）；独立审计静态通过。

### 2. 推送后应用内未收到新版本（G2）

**根因**
1. 更新中心的数据源是 Gitee/GitHub **Releases API**，不是分支提交或 `dist/` 文件；发布 47520ad 时两端 Releases 均为空（实测返回 `[]`），所以关于页只能“暂无发布版本”。
2. 已安装版本为 `0.2.0`（build 1）；此前没有更高 SemVer 的 Release。分支只更新同名/同版本产物不会产生更新提示。
3. `PokimuseUpdatesModel.refresh()` 原先不读取最新 Release 的 `BUILD-INFO.json`，要等卡片自身 `.task`；版本相同但 build 更高的场景不能可靠在刷新返回时判定。
4. 手动刷新只有右上角图标/下拉，不够显眼；缺少“检查更新”按钮与“如何判断已是最新”的说明。

**改动**
- 版本/构建：`native/ios-app/VERSION`、`project-base.yml`、构建命令使用 `0.2.1-alpha`、build `2`；修正 `build-ipa.sh` 归档命名（避免稳定版/预发行重复后缀）。
- `PokimuseUpdatesModel.swift`：注入 `buildInfoFetcher`；`refresh()` 成功后对最新 Release 自动 `loadBuildInfo`（等待已有加载；失败写 `buildInfoErrors` 不阻断 releases）；relation/hasUpdate 立即反映 build 比较；检查时间保留。
- `PokimuseUpdatesView.swift`：当前版本 Section 顶部增加显眼的 `检查更新` 按钮（加载时进度+“正在检查…”，identifier `updates.check`）；最新版本带构建号；更新状态行强调可更新（warn）或已是最新（绿色勾/done）；无 Release 状态；检查时间始终显示；页脚说明手动触发与判定方式。
- `PokimuseUpdateService.swift`、`PokimuseUpdateDownloader.swift`：User-Agent 更新至 `PokiMuse-Updates/0.2.1-alpha (iOS)`。
- 发布 `v0.2.1-alpha` Release 到 Gitee 与 GitHub（prerelease），附带 IPA 与 BUILD-INFO 资产。
- 新增 `tools/pokimuse-build/verify-updates-live.swift`、`verify-updates-model-live.swift`，直接编译应用更新源码对真实 Release/模型做验证。

**复现**
- 发布前运行真实更新模型：输出两端 Releases 均空、`LATEST=nil`、`RELATION=noRelease`、`SUMMARY=暂无发布版本`、`HAS_UPDATE=false`。
- 发布后安装 0.2.0(1) 打开 关于：点击“检查更新”/下拉刷新可发现最新 `0.2.1-alpha`（构建 2），状态为“发现新版本”，显示检查时间；0.2.1-alpha(2) 上再次检查应显示“已是最新版本”（绿色勾）。
- 命令行复现：编译运行两个 live 工具并设 `INSTALLED_VERSION=0.2.0 INSTALLED_BUILD=1 EXPECT_RELATION=updateAvailable`，成功输出 `UPDATE_LIVE_OK`/`MODEL_UPDATE_OK`；移除 Release 或断网则显示 `暂无发布版本`/网络错误可重试。

**证据**
- 发布前：`ATTEMPTS=gitee:返回空列表 | github:返回空列表`、`RELATION=noRelease`。
- 发布：GitHub Release id 489349224（`v0.2.1-alpha`，prerelease=true，资产 `PokiMuse-0.2.1-alpha.ipa` 81,482,312 B、`BUILD-INFO.json` 528 B）；Gitee Release id 1481425（`v0.2.1-alpha`，prerelease=true，同名资产 URL `https://gitee.com/stitchxin/pokimuse/releases/download/v0.2.1-alpha/...`）；两端 IPA HEAD 200。
- `verify-updates-live.swift`（最终源码 WSL 编译）：`SOURCE=gitee COUNT=1`、`ATTEMPT gitee: 成功（1 个版本）`、`LATEST_TAG=v0.2.1-alpha`、`VERSION=0.2.1-alpha`、`PRERELEASE=true`、`IPA_URL_ALLOWED=true`、`BUILD_INFO VERSION=0.2.1-alpha BUILD=2 SIZE=81482312 SHA256=4a383675…62d94c`；`INSTALLED=0.2.0 (1) RELATION=updateAvailable SUMMARY=发现新版本 HAS_UPDATE=true`；`AFTER_INSTALL=0.2.1-alpha (2) RELATION=upToDate SUMMARY=已是最新版本`；`UPDATE_LIVE_OK`（exit 0）。
- `verify-updates-model-live.swift`（应用真实 `PokimuseUpdatesModel`，最终源码 WSL 编译）：`SOURCE=gitee HAS_LOADED=true LOADING=false`、`LATEST=v0.2.1-alpha`、`IPA_ASSET=PokiMuse-0.2.1-alpha.ipa`、`BUILD_INFO_ASSETS=["BUILD-INFO.json"]`、`BUILD_INFOS=["0.2.1-alpha build 2"] ERRORS=0`；`INSTALLED=0.2.0(1) RELATION=updateAvailable SUMMARY=发现新版本 HAS_UPDATE=true`、`LOAD_ERROR=nil LAST_CHECKED=2026-12-19T18:47:03Z`、`MODEL_UPDATE_OK`；`INSTALLED=0.2.1-alpha(2) RELATION=upToDate SUMMARY=已是最新版本 HAS_UPDATE=false`、`MODEL_STATE_OK`（均 exit 0）。
- 离线测试 `PokimuseUpdatesTests` 新增：0.2.0(1) vs 0.2.1-alpha → updateAvailable；同版本 build 1→2；upToDate/installedNewer；refresh 自动加载 BUILD-INFO 与缓存复用；BUILD-INFO 失败不阻断；无 Release 状态。

### 3. 决策/快速打开失败反复提示（G3）

**根因**
- 触发文案位于 `ChatModel.openApp`：仅当 `QuickRequest.verified(bundle, after: result)` 为 false 时返回 “I couldn’t verify that screen. Try again to use the model.”（中文“我无法确认是否已打开目标页面。重试时会使用模型。”）。
- `QuickRequest.verified` 原先只接受 `answer.readApp == bundle`；PokiCore 仅在元素树读取成功时设置 `readApp`。启动成功但树读取失败/为空（截图-only/恢复读取）时 `readApp` 为 nil，quick open 被误判失败并直接结束。
- 失败文案要求用户重试/重发；用户再次发送相同语句仍先走 quick 路径（只有 `again:true` 的重试按钮绕过 QuickRequest），导致同一提示反复出现。
- 核对决策模型：`QuickFixes.makeDecider/combined` 在聊天模型可用时始终用 `AuxiliaryDecider` 包 primary；primary 失败/未跑/超窗/弱答案时由聊天模型接管，成功则下一步回到 primary；primary 不可构建时由 `ChatOnlyDecider` 接管。`AuxiliaryDecider` 记录失败/超窗/弱答案日志，`ChatOnlyDecider` 记录不可用接管。该提示不是 decider 产生，但 quick-open 回退与决策回退语义保持独立且均有日志。

**改动**
- `PokiCore/Computer.swift`：`ToolResult` 新增 `observedBundleID`；`readAndReply` 返回本次 `reading.foreground?.bundleID`（不落旧 `lastForeground`）；launch 验证错误分支置 nil；确认成功填 launched、未确认填本次 observedFront、stream 步填 expectedBundle。`readApp`/`isError` 语义不变。
- `PokiCore/Core.swift`：`ToolAnswer` 新增 `observedBundleID: String? = nil`，`callTool` 映射。
- `QuickRequest.swift`：`verified` 收紧为原拒绝条件全部保留，且 `readApp == bundle || (readApp == nil && observedBundleID == bundle)`。
- `ChatModel.swift` quick 分支：`.version` 不变；`.open` 失败时写 `AppLog`（`quick open could not verify <bundle>; handing off to the model`），在 `runToken == token, !stopAsked, !Task.isCancelled` 时同轮调用 `runModel`；只有 quick 成功才记录一次本地 `Done.` 与添加消息，避免重复回复；其他取消/拒绝结果不误回退。
- `QuickRequestFallbackTests.swift`、`QuickRequestChatFallbackTests.swift`（新）覆盖。

**复现/测试**
- 旧代码：开启即时快速请求（SpeedOptions.instant），发送 “open Calculator” 且前台读取失败/为空 → 只出现无法确认提示；重发相同文本再次失败。
- 新代码：同场景下发模型请求（Carry 用户文本 “open Calculator”），模型回复只出现一次、无本地 Done、AppLog 含 `quick open could not verify com.apple.calculator; handing off to the model`；成功 quick-open（前台=com.apple.calculator）只回复一次 `Done.` 且不调用模型。
- 单测：`QuickRequestFallbackTests`（readApp 匹配、observedBundleID 匹配、readApp 不同但 observed 匹配拒绝、readApp 匹配而 observed 不同接受、所有失败标志拒绝、默认 nil、match）；`QuickRequestChatFallbackTests`（ChatModel 成功/回退两条真实路径）。
- 决策回退测试继续由 `ModelUseIndependenceTests.DecisionFallbackTests` 覆盖；日志见 `AppLog` 的 `decisions` 区域。

### 4. 模式选择按钮选中态（G4）

**根因**
- `ModeQuickSwitch` 标签原先固定 32pt，只显示当前模式 symbol + 下箭头；用户看不到文字标签，选中状态仅靠不同的小图标，易猜错；菜单当前项仅把图标换成 checkmark，无文字“当前”；根按钮无障碍 value 只有模式名。
- ChatView 又固定了 `.frame(width:32)`，即使内容加文字也会被裁切。

**改动**
- `ModeQuickSwitch.swift`：当前模式短标题（Poki / Muse / 自动|Auto|自動）+ 图标 + 下箭头，蓝色 tinted 胶囊、蓝色描边/前景（浅/深色适配）、contentTransition、切换动画；菜单当前项 `checkmark.circle.fill` + title 追加“（当前）/(Current)/(目前)”，每项 accessibilityValue 与 `.isSelected` trait；根按钮 label“模式”、value 当前模式+“（当前）”、hint 说明可切换、selected trait、identifier `composer.mode`。
- `ChatView.swift`：移除给模式按钮的固定 32pt 宽 frame，改由固有宽度参与布局。
- `ComposerLayout.swift`：折叠阈值从 140 调整为 100，以容纳带标题胶囊；窄屏/超大字号仍会按布局规则展开。

**复现**
- 旧版：三种模式按钮外观相同仅小图标不同，无法直接判断当前选中；菜单无“当前”文字。
- 新版：按钮直接显示 “Poki / Muse / 自动”，切换后立即变化并带蓝色选中态；打开菜单，当前项带勾选与“（当前）”；VoiceOver 读“模式，<当前标题>（当前）”。

## 构建与产物

- 最终命令：`POKIMUSE_VERSION=0.2.1-alpha POKIMUSE_CHANNEL=alpha POKIMUSE_BUILD_NUMBER=2 bash tools/pokimuse-build/build-ipa.sh`
- `xcodebuild`：`BUILD SUCCEEDED=1`、`LM_SKIP_METADATA_EXTRACTION`=0、`grep error:`=0；构建日志 921 行；App Intents 12 actions / 2 App Shortcuts，Widget 9 actions。
- `verify-ipa.sh`：`IPA_VERIFY_OK`、CFBundleIdentifier=io.github.stitchcc626.pokimuse、CFBundleShortVersionString=0.2.1-alpha、CFBundleVersion=2、arm64、signature=none；IPA 81,482,312 B，SHA-256 `4a3836756585019b1e87437ac57027f8f5b89ada383573afbad3b6560f62d94c`。

## 独立审计

- 报告：`docs/merge/AUDIT-UI-FIX-2026-12-20-r2.md`
- 首轮：无 P0，2 个 P1（observedBundleID 新鲜度、ChatModel 回退缺测试）已按建议修复；P2 中 UA、project-base 版本、museToolTitle token 清理已修复。
- 复核结论：**通过（P0=0、P1=0）**：P1-1（observedBundleID 新鲜度）与 P1-2（ChatModel 回退/成功回归测试）静态复核关闭；P1-3（build=2 与脚本默认 2）已由最终 IPA/Info.plist/BUILD-INFO 与本地脚本关闭；报告已更新 7.3 最终证据。保留 P2、无 Simulator/真机、`PokiTests` 未运行限制。

## 推送与 Release

- 提交：`73ddd091042642a5c8f53015785d86151ee35ece`（`fix(pokimuse): ship 0.2.1-alpha with Muse status, update delivery, and quick-open fallback`）。
- 分支与标签：GitHub `stitchcc626/pokimuse` 与 Gitee `stitchxin/pokimuse` 的 `refs/heads/pokimuse`、`refs/tags/v0.2.1-alpha` 均为 `73ddd09`；无 force push。
- Release：GitHub id 489349224 / Gitee id 1481425，均为 `v0.2.1-alpha` prerelease，资产 `PokiMuse-0.2.1-alpha.ipa`（81,482,312 B，SHA-256 `4a3836756585019b1e87437ac57027f8f5b89ada383573afbad3b6560f62d94c`）与 `BUILD-INFO.json`（528 B，build=2）。
- 仓库 dist：`dist/PokiMuse-0.2.1-alpha.ipa`、`dist/BUILD-INFO-0.2.1-alpha.json`；Q1“默认推送仓库”保持 active。

## 未执行 / 限制

- 无 iOS Simulator/真机：XCTest 未运行（仅 `swiftc -parse` + 随 App 编译）；Muse 状态条/终端弹层/模式按钮浅深色窄屏布局未实机截图走查；iSH 真机命令与 quick-open 真机启动未实地操作。
- `MuseSandboxStatusBar` 的 `LinuxRootfsManager.isInstalled` 不是可观察源：首次安装完成时不会主动刷新文案，需后续状态变化触发。
- BUILD-INFO 按 `release.id` 缓存：同一 tag 重新上传不同 BUILD-INFO 不会在同一会话再次拉取（需重启/新 release）；本次 0.2.1-alpha 首次发布 build 2 不受影响。
- 更新页新增中文文案沿用该文件 `Text(verbatim:)` 风格，未迁移 String Catalog；模式按钮缺少 UI 快照/XCTest；Release 资产生成的 BUILD-INFO 资产名为 `BUILD-INFO-0.2.1-alpha.json`（应用按文件名包含 build-info 选择，正常识别）。
- 真机/线上下载安装 IPA 未执行；仅验证在线 Release 元数据、BUILD-INFO 与更新模型判定。
