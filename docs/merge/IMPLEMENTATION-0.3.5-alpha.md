# pokimuse 0.3.5-alpha 实现与验证记录

- 基线：0.3.4-alpha（5bf2af1）；分支 pokimuse；版本 0.3.5-alpha（build 11）。
- 交付：dist/PokiMuse-0.3.5-alpha.ipa（81907308 B，SHA-256 b5c15f8cf3d9bee2c02fe994ab12ba8360f2e304b2e0bf02d222276a72a23bf6）；dist/BUILD-INFO-0.3.5-alpha.json。
- 构建：WSL Ubuntu-22.04（simbox/x86sim），`POKIMUSE_VERSION=0.3.5-alpha POKIMUSE_CHANNEL=alpha POKIMUSE_BUILD_NUMBER=11 bash tools/pokimuse-build/build-ipa.sh`；BUILD_EXIT=0，launcher=real，codex_voice=fallback。

## 一、任务与方法

用户需求（承接上一会话末尾、本会话确认的任务卡）：把 Muse 沙盒执行链路从输入框上方移入对话流，直接展示在对应助手消息气泡下方，随对话滚动；每个步骤按顺序展示，运行中高亮、完成打勾；列表过长默认折叠、保留展开入口；输入框上方不再常驻展示条；多智能体并发 + 至少一名独立审计。

执行组织：
- bind-core（子代理）：ChatModel / MuseSandboxRuntime 的轮次归属与 token 生命周期。
- chain-ui（子代理）：ChatView / MuseSandboxExecutionChain* / 新增 MuseSandboxMessageChainView 与 PokiTests。
- lead：任务卡、接口契约、集成复核、版本号（0.3.5-alpha build 11 与更新 User-Agent）、本地化检查、WSL 构建、IPA 独立校验、文档、发布与推送。
- audit-chain（独立审计子代理，项目维度 + 代码维度）：docs/merge/AUDIT-EXECUTION-CHAIN-2026-12-21.md。

## 二、归属绑定（轮次 token）

- ChatEntry 新增可选 `museTurnToken: UUID?`（旧会话 JSON 缺键解码为 nil，向后兼容；现有初始化器与调用点不变）。
- ChatModel 新增 `activeMuseTurnToken` 与 `activeMuseTurnRunToken`（本轮 runToken 归属）。任何允许沙盒工具的轮次（固定 Muse 与 Auto，`prepared.access.allowsSandboxTools`）在 runModel（以及 direct 引擎路径）调用 `MuseSandboxRuntime.shared.startThinking()` 后读取新的 `currentTurnToken` 写入本轮绑定；非沙盒轮次不设置。
- 本轮 `.poki` 助手气泡在 `add(_:)` 中统一打上 `museTurnToken`；`ended()` 的最终回复、`stop()` 的 Stopped 气泡、`phoneStepUnderWay` 的 Stopping 气泡（直接 append 处显式打标）均归属本轮；`showCountedScrollQuestion` 同理。非本轮/非沙盒气泡为 nil。
- 清理：`executePreparedSendInAutomationScope` 顶层 `defer` 在 `ended()` 与同步 `stop()` 之后执行，仅当 `activeMuseTurnRunToken == token` 时调用 `MuseSandboxRuntime.shared.endTurn(token:)`（运行时仅在 `currentTurnToken == token` 时清空）并 `resetMuseTurn()`；`prepareSend` / `began` / `newConversation` / `applyRestoredSession` 均主动复位，旧轮迟到回调不会清掉新轮 token。
- `stop()`：先同步给 Stopped/Stopping 气泡打上本轮 token，再等被取消任务退出时由匹配轮次的 defer 清理；`resetForStop()` 只清运行时 currentTurnToken 并封口本轮时间线条目。
- Auto 模式：timeline 轮次由 `isSandboxOnly` 扩展为 `allowsSandboxTools`，使 Auto 下沙盒命令卡共享本轮 turnToken，不再各自成组或沿用旧 currentTurnToken。

## 三、界面呈现

- ChatView：删除输入区上方常驻的 `MuseSandboxStatusBar(...)` 调用；输入区恢复干净。`MuseSandboxStatusBar.swift` 与 presenter 保留（历史测试仍引用其 API）。
- ChatTranscript：对 `.poki` 行，用 `VStack(alignment: .leading, spacing: 6)` 包裹 `MessageBubble` 与执行链路；仅当 `entry.museTurnToken != nil` 且该 entry 是该 token 在 `entries` 中最后一条 `.poki` 时渲染 `MuseSandboxMessageChainView(turnToken:sessionID:)`（`MuseSandboxMessageChain.lastAssistantEntryIDs(entries:)`），同一轮多段文本只在最新气泡下显示一次。
- 新增 `MuseSandboxMessageChainView`：从 `MuseSandboxRuntime.shared.timeline` 过滤 `turnToken == token` 的条目并保持时间顺序（空则不渲染）；复用 `MuseSandboxExecutionChainView`（`style: .compact`、`maxHeight: 150`、`autoScroll: false`、`showsBulkActions: false`、`terminalAction`），默认折叠、展开状态按 `sessionID|turnToken` 持久化（`MuseSandboxChainExpansionStore`）；链头提供“终端”按钮调用 `live.requestTerminalOpen(via: openMuseTerminal)`。
- 步骤视觉（`MuseSandboxExecutionChainView`）：运行中条目标题高亮（展开态浅绿底 `Tint.green.opacity(0.14)` + 绿描边 + ProgressView + “运行中”徽标；折叠态组头 spinner + 当前运行步骤标题绿色显示）；命令成功显示绿色 `checkmark.circle.fill`（折叠态组头完成也用对勾），失败显示红色 `xmark.circle.fill`；思考行保留灯泡、字符数与运行指示；时长运行中 `TimelineView` 每秒跳动、结束固定；点击步骤展开完整命令/参数/输出/思考文本（`MuseSandboxChainPresenter.expandedDetail`）。
- 可访问性：原 `muse.chain` / `muse.chain.group.*` / `muse.chain.item*` 标识与展开全部/收起全部标识保持；新消息链标识带 turnToken 后缀（`muse.chain.message.<UUID>`、`muse.chain.terminal.<UUID>`），多轮不重复；`chainHeader` 集中渲染标题、可选终端按钮与批量按钮，无 Button 嵌套。
- 本地化：新增文案使用 `ModeCopy.text(en:zhHans:zhHant:)`（终端 / 打开 Muse 实时终端），无新 Catalog 键缺口。

## 四、审计与处理

独立审计报告：docs/merge/AUDIT-EXECUTION-CHAIN-2026-12-21.md。
- 首轮：P0=0、P1=1、P2=7。
- P1-1（构建脚本默认 build 号 10）：已修复为 `tools/pokimuse-build/build-ipa.sh` 默认 11。
- P2-1（activeMuseTurnToken 清理无比对）：已修复，加入 `activeMuseTurnRunToken`，仅归属轮次可清理并调用 `endTurn`。
- P2-4（折叠态看不到完成对勾）：已修复，折叠组头完成态改为 `checkmark.circle.fill`（失败 `xmark.circle.fill`）。
- P2-6（可访问性标识多轮重复）：已修复，消息链/终端标识加 turnToken 后缀。
- 复核（2026-12-21 06:59:04 +08:00）：P1-1、P2-1、P2-4、P2-6 全部关闭；当前 P0=0、P1=0，保留 P2=4。
- 保留并记录的 P2：P2-2 失败轮次无 `.poki` 文本时链不锚定；P2-3 timeline 仅内存/200 条上限、运行中清空终端含 timeline 会影响当前轮 token；P2-5 Auto 纯手机轮次的 thinking 也会形成链卡片（Auto 允许双向调用的有意行为）；P2-7 状态条代码与 `museToolTitle` 残留（仅历史测试引用）。

## 五、验证

- 本地化：`python tools/l10n/check_zh.py` → 8 catalogs / 3459 keys / 0 gap；Swift source 23696 literals / 2117 localized call sites / 0 unresolved。
- Swift 语法：改动/新增 Swift 文件经 WSL `swiftc -parse` 通过（PARSE_OK / PARSE_EXIT=0）。
- WSL xcodebuild：BUILD SUCCEEDED；launcher=real；App Intents 12 actions / 2 Shortcuts（TalkHereIntent、SendTaskToPokiIntent）、Widget 9 actions；MARKETING_VERSION=0.3.5-alpha、CURRENT_PROJECT_VERSION=11。
- IPA 校验（独立解包）：467 条目；`io.github.stitchcc626.pokimuse`；0.3.5-alpha；CFBundleVersion 11；PokiMuse；MinimumOSVersion 18.0；Mach-O arm64；无 `_CodeSignature`；含 `PokiWidgets.appex`、`Metadata.appintents/extract.actionsdata`、`alpine-rootfs.zip`、`libvdso.so.elf`；二进制包含 `muse.chain.terminal`、`muse.chain.message`、`muse.chain.expandAll`、`PokiMuse-Updates/0.3.5-alpha`、`MuseSandboxMessageChainView`。
- 产物核对：dist IPA SHA-256 与 BUILD-INFO 一致（b5c15f8cf3d9bee2c02fe994ab12ba8360f2e304b2e0bf02d222276a72a23bf6）。

已知限制 / 未验证（如实）：
- 未执行 iOS Simulator / 真机 XCTest 与 UI 测试（含新增 MuseSandboxMessageChainTests 及既有 MuseSandboxExecutionChainTests / MuseSandboxStatusBarTests）；未做模拟器/真机走查与截图（折叠/展开、运行高亮、对勾、终端按钮、滚动性能）。
- timeline 仅内存（重启后不显示历史链）、200 条上限；失败轮次无 `.poki` 文本时链不锚定；Auto 轮次仅用手机工具时也可能因 thinking 出现链卡片。
- WSL 未安装 `~/.dsh/skills/simbox-ios-build/scripts/verify-ipa.sh`（构建脚本提示 skipped），改由本机 Python 解包校验替代。

## 六、发布与更新送达（2026-12-21）

- 发布提交：`1c8e38b`（分支 `pokimuse`；标签 `v0.3.5-alpha` 指向该提交）。
- GitHub：分支与标签已推送；Release https://github.com/stitchcc626/pokimuse/releases/tag/v0.3.5-alpha （id 490491682）；资产 `PokiMuse-0.3.5-alpha.ipa`（id 912966219，81907308 B）与 `BUILD-INFO-0.3.5-alpha.json`（id 912968226，529 B）。
- Gitee：git 推送被仓库配额拒绝（1371.551MB > 1024MB，分支与 tag 未更新）；Release https://gitee.com/stitchxin/pokimuse/releases/tag/v0.3.5-alpha （id 1486335）与附件已上传（IPA id 4256945，81907308 B；BUILD-INFO id 4256946，529 B）。
- 更新实测（2026-12-21，真实 `verify-updates-live.swift` 编译运行）：`SOURCE=gitee COUNT=6 LATEST_TAG=v0.3.5-alpha VERSION=0.3.5-alpha BUILD=11 SHA256=b5c15f8c…23bf6`；`INSTALLED=0.3.4-alpha (10) RELATION=updateAvailable SUMMARY=发现新版本`（`HAS_UPDATE=true`）；`INSTALLED=0.3.5-alpha (11) RELATION=upToDate SUMMARY=已是最新版本`；两例均 `UPDATE_LIVE_OK`（CASE1_RC=0 / CASE2_RC=0）。
### Gitee 容量处理补充（2026-12-21 后续）

- 扩容核实：Gitee 官方《使用配额说明》《仓库扩容》显示，个人/社区版无自助单仓库扩容入口（社区版单仓库上限 500M、附件单仓库 1G；扩容仅企业版可升级套餐）；本仓库 owner 为个人账号（User，enterprise=None），不进行付费开通。
- 已删除 Gitee 最旧 5 个 Release 及其附件：v0.3.0-alpha（1481823）、v0.3.1-alpha（1481980）、v0.3.2-alpha（1482239）、v0.3.3-alpha（1485524）、v0.3.4-alpha（1486101）；仅保留 v0.3.5-alpha（1486335，IPA 81907308 B + BUILD-INFO-0.3.5-alpha.json 529 B）。删除前快照：`%TEMP%\pk-gitee-deleted-releases-snapshot.json`。
- 删除后复测：`SOURCE=gitee COUNT=1 LATEST_TAG=v0.3.5-alpha`；0.3.4(10)→`updateAvailable`，0.3.5(11)→`upToDate`，均 `UPDATE_LIVE_OK`。
- 删除后 Gitee git 推送仍被拒：`Repo size: 1371.559MB, exceeds quota 1024MB`（Release 附件与 Git 仓库体积分属不同配额；恢复 git 推送需升级企业版扩容或清理历史大文件后 GC）。

## 七、文档索引

- 审计报告：docs/merge/AUDIT-EXECUTION-CHAIN-2026-12-21.md
- 发布说明：docs/releases/0.3.5-alpha.md；构建信息：dist/BUILD-INFO-0.3.5-alpha.json