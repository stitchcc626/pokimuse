# pokimuse 0.2.2-alpha 实现、根因与验证记录

- 基线：`c21ef3c`；分支 `pokimuse`；版本 `0.2.2-alpha`（build 3）。
- 交付：`dist/PokiMuse-0.2.2-alpha.ipa`（81,543,827 B，SHA-256 `f04fe46bf26b9512e3c859ca1a05239061b0698efd92afbf41fd454afb789b42`）、`dist/BUILD-INFO-0.2.2-alpha.json`。
- Release：GitHub / Gitee `v0.2.2-alpha`（prerelease），资产 `PokiMuse-0.2.2-alpha.ipa` + `BUILD-INFO.json`。

## 1. 实时状态显示

**根因**：上一版状态条只有静态 `activityTitle` 与固定 Alpine 文案，没有运行时长/进度、shared readiness 三态与共享工具执行流；工具结束后仅清标题，终端看不到当前过程。

**改动**
- 新增 `Poki/Modes/MuseSandboxRuntime.swift`（@MainActor @Observable）：`activity`（token/toolName/title/startedAt）、`lines`（command/output/info/success/error，上限 800 行、单行 4000 字符）、`readiness` 三态、`requestTerminalOpen`；`startActivity` 立即设置并追加 `● title · tool` 头行；`finishActivity` 追加 `✓/✗ title · Ns` 并清空。
- `LinuxSandbox` 新增只读 `isSandboxPrepared()`；`refreshReadiness()` 计算 ready/rootfsInstalled/notInstalled。
- `MuseSandboxTools`：`perform(..., activityToken:)`；`runShell` 调 `LinuxSandbox.run(onLine:)`，开始前 `appendCommand`，每行实时 `appendOutput`（ISH 主队列回调用 MainActor.assumeIsolated，其它线程回退 Task），结束 refreshReadiness。
- `ChatModel`：Muse 工具执行前 `startActivity`（立即更新 runtime 与 `museToolTitle`），结束 `finishActivity(token:failed:)`；defer 按 token 清理。
- `MuseSandboxStatusBar` 重写：灰底圆角条 + 绿色 terminal 图标；运行中 headline=tool_title + mini ProgressView + TimelineView 每秒 `Ns`；空闲显示 “Muse 沙箱 · iSH Linux”；副标题始终显示 readiness + `/var/poki/workspace`（三语 via ModeCopy）；纯摘要 `MuseSandboxStatusPresenter` 可单测；.task 刷新 readiness。

**复现**：Muse 模式空闲时显示 “Muse 沙箱 · iSH Linux”+就绪+workspace；启动带 tool_title 的 `shell_execute` 后立即显示标题/spinner/计时，执行中每秒更新且输出实时进入终端；结束后回空闲并出现完成/失败行；切到其它模式状态条立即消失。

**证据**：`MuseSandboxStatusBarTests`（idle/ready/rootfs/notInstalled/running/accessibility 耗时/fallback/finish）与 `MuseSandboxRuntimeTests`（start/append/finish 顺序与即时性）；parse/l10n 结果见下；XCTest 未运行（见限制）。

## 2. 状态一致性（UUID token / stop）

**根因**：旧实现只有局部标题清理，没有共享运行时层的 token 守卫；延迟返回的旧任务可能干扰新任务状态。

**改动**：`startActivity` 每次产生新 UUID token；`finishActivity(token:)`/`clearActivity(token:)` 只对匹配当前 token 的活动生效，旧 token 调用不清新活动、不追加完成行；旧输出行仍可按旧 token 追加历史。`ChatModel.stop()` 调 `resetForStop()` 并清 `museToolTitleToken/museToolTitle`。

**复现/测试**：`testStaleTokenCannotClearOrFinishNewerActivity` 启动 A 再 B，旧 token clear/finish 后 B 仍保留且行数不变；`testResetForStopClearsActivityAndKeepsLines`；`ChatModel.stop()` 调用路径静态核对。

## 3. 点击查看实时终端/流式输出

**根因**：旧终端本地 `transcript` 只在完成后追加，聊天工具输出不进终端，且状态条只有终端按钮。

**改动**：主区域 Button（`muse.statusbar`）与终端 Button（`muse.statusbar.terminal`）均调用 `requestTerminalOpen(via: openMuseTerminal)`，经 PokiApp 现有 `fullScreenCover` 打开 `MuseModeView`。`MuseLinuxSandboxView` 默认 `sessionID=MuseSandboxTools.workspaceSession`，直接渲染 `runtime.lines`、按 kind 着色、自动滚底、显示 activity 标题/计时；`boot` 仅 `prepare`+`refreshReadiness`；手动命令同 session 运行并 `onLine` 实时 `appendOutput` + `appendExit`；清空/重置/键盘 Done/确认弹窗保留。

**复现**：运行耗时 shell 工具时立即点状态条或“终端”，终端显示 `$ 命令` 与逐行流式输出（命令未结束就持续出现），顶部显示 tool_title 与计时；结束后出现 `✓ title · Ns`；重开终端仍看到共享历史；手动命令在共享 `/var/poki/workspace` 运行并流式显示。`MuseSandboxRuntimeTests` 验证终端打开闭包/计数两次/nil 安全。

## 4. 显示范围

`MuseSandboxStatusBar.body` 直接 `if modes.active == .muse`，由 @Observable ModeController 立即驱动；非 Muse 为空视图；终端仅在 `MuseModeView` 打开。

## 5. 测试与验证

- `MuseSandboxRuntimeTests.swift`（7 组）：即时 start/header、实时 command/output 顺序、finish/elapsed、appendExit 成功/失败/超时、UUID 隔离、resetForStop/新 start、终端打开请求、行上限/空行/清洗、readiness 注入、clearTerminal。
- `MuseSandboxStatusBarTests.swift`（10 例）：idle/ready/rootfsInstalled/notInstalled、running 标题/状态/accessibility 耗时、runtime 优先 fallback、fallback 无计时、空 fallback idle、finish 回 idle、finish 后回落 legacy。
- `PokiUITests/MuseSandboxLiveUITests.swift`：XCUIApplication 以 `-pokimuse.mode.preference muse` 启动，断言 `muse.statusbar` / `muse.statusbar.terminal` 存在；分别点击后断言 `modes.muse.screen` + `modes.muse.linux` 出现，经 `modes.muse.back` 返回；非 Muse（poki）模式断言两按钮不存在。
- 审计复核修复：`MuseSandboxRuntime.resolvedReadiness` + `testResolvedReadinessHonorsMissingOrResetRootfs`（rootfs 重置/未安装不误报 ready）；`LinuxSandbox.prepare` 将 `didResetWhileBooted` 检查提前；终端自动滚动监听 `runtime.lines.last?.id`（超过 800 行仍触发）；状态条 detail 允许 2 行；`refreshReadiness` 增加 generation 守卫防旧结果覆盖。
- 本地化 3487 keys/0 缺口/0 未解析；全部改动/新增 Swift parse exit 0；**XCTest / PokiUITests 未运行**（无 Simulator/真机）。

## 构建与产物

- `xcodebuild`：`BUILD SUCCEEDED=1`、`LM_SKIP_METADATA_EXTRACTION`=0、`grep error:`=0；构建日志 678 行。
- `verify-ipa.sh`：`IPA_VERIFY_OK`、CFBundleIdentifier=io.github.stitchcc626.pokimuse、CFBundleShortVersionString=0.2.2-alpha、CFBundleVersion=3、MinimumOSVersion=18.0、arm64、signature=none；IPA 81,543,827 B，SHA-256 `f04fe46bf26b9512e3c859ca1a05239061b0698efd92afbf41fd454afb789b42`。

## 独立审计

- 报告：`docs/merge/AUDIT-MUSE-LIVE-2026-12-20.md`
- **通过（P0=0、P1=0）**：P1-1（真实 UI 点击测试）已通过新增 `PokiUITests/MuseSandboxLiveUITests` 关闭；P2-1/2/6/7 已修复并经审计静态复核；残余 P2-3/4/5/8/9/10/11（行缓冲/超时残行顺序、旧 token 输出、共享 session stop 副作用/终端 manualRunning、内存历史、测试缺口/UI 测试实跑与视觉验证）保留；`PokiTests`/`PokiUITests` 未实际运行（无 Simulator/真机）。

## 推送与 Release

- 提交：`ab5bc2a96b76bd90d0e34eaa92a5f8716dd28d4c`（`fix(pokimuse): show Muse sandbox status and stream live terminal output`）。
- 分支与标签：GitHub `stitchcc626/pokimuse` 与 Gitee `stitchxin/pokimuse` 的 `refs/heads/pokimuse`、`refs/tags/v0.2.2-alpha` 均为 `ab5bc2a`；无 force push。
- Release：GitHub id 489389890 / Gitee id 1481509，均为 `v0.2.2-alpha` prerelease，资产 `PokiMuse-0.2.2-alpha.ipa`（81,543,827 B，SHA-256 `f04fe46bf26b9512e3c859ca1a05239061b0698efd92afbf41fd454afb789b42`）与 `BUILD-INFO.json`（528 B，build=3）。
- 仓库 dist：`dist/PokiMuse-0.2.2-alpha.ipa`、`dist/BUILD-INFO-0.2.2-alpha.json` 已提交同步；Q1 默认推送仓库保持 active。

## 更新发现验证（0.2.1-alpha(2) → 0.2.2-alpha(3)）

- 发布：GitHub Release id 489389890（`v0.2.2-alpha`，prerelease=true，IPA 81,543,827 B + BUILD-INFO.json 528 B）；Gitee Release id 1481509（同名资产 URL 可访问）；两端 prerelease 与资产大小核对一致，IPA HEAD 200。
- `verify-updates-live.swift`（最终源码 WSL 编译）：`SOURCE=gitee COUNT=2`、`LATEST_TAG=v0.2.2-alpha`、`VERSION=0.2.2-alpha`、`PRERELEASE=true`、`IPA_URL_ALLOWED=true`、`BUILD_INFO VERSION=0.2.2-alpha BUILD=3 SIZE=81543827 SHA256=f04fe46b…9b42`；`INSTALLED=0.2.1-alpha (2) RELATION=updateAvailable SUMMARY=发现新版本 HAS_UPDATE=true`；`AFTER_INSTALL=0.2.2-alpha (3) RELATION=upToDate SUMMARY=已是最新版本`；`UPDATE_LIVE_OK`（exit 0）。
- `verify-updates-model-live.swift`（应用真实 `PokimuseUpdatesModel`）：`SOURCE=gitee HAS_LOADED=true LOADING=false LATEST=v0.2.2-alpha BUILD_INFOS=[0.2.2-alpha build 3] ERRORS=0`；`0.2.1-alpha(2) RELATION=updateAvailable SUMMARY=发现新版本 HAS_UPDATE=true LOAD_ERROR=nil MODEL_UPDATE_OK`；`0.2.2-alpha(3) RELATION=upToDate SUMMARY=已是最新版本 HAS_UPDATE=false MODEL_STATE_OK`（均 exit 0）。

## 未执行 / 限制

- 无 iOS Simulator/真机：XCTest 未运行；状态条/点击打开/终端自动滚动/浅深色/窄屏/无障碍未实机走查；iSH 真机实时输出未观察。
- readiness 刷新依赖 .task 与工具结束后的 refresh；首次内核准备完成而界面无状态变化时可能需要下一次刷新才显示 ready。
- 终端历史为内存有界（800 行）；高吞吐输出仍在主线程追加，超长行截断；未做磁盘持久化。
