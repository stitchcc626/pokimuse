# pokimuse 0.2.3-alpha 实现、根因与验证记录

- 基线：`dd2230a`（0.2.2-alpha 文档/审计提交）；分支 `pokimuse`；版本 `0.2.3-alpha`（build 4）。
- 交付：`dist/PokiMuse-0.2.3-alpha.ipa`（81,381,907 B，SHA-256 `ed1fd42730d6de35bd4b73245b5036e8c2f304067b93cfc8c63f7477754a6920`）、`dist/BUILD-INFO-0.2.3-alpha.json`。
- Release：GitHub / Gitee `v0.2.3-alpha`（prerelease），资产 `PokiMuse-0.2.3-alpha.ipa` + `BUILD-INFO.json`。

## 1. 严格模式互斥

**根因**：QuickRequest 条件未看 modes.active（Muse 下“打开微信”走 openApp）；Harness 在 Muse 仍声明整套 Poki 手机工具/手机指令；performCall 未阻止非沙箱工具；ChatModel 仍注入 ConnectorTools（PiLoop shelf.tools 绕过 performCall）；语音/FastVoiceActions 不读模式且直连 core；Auto 只在启动决策一次。

**改动**
- `ModeModels`：`ModeRoute`/`ModeRouting.parse`（@沙箱执行/@sandbox/@poki执行/@poki 执行/@poki，大小写不敏感、可多次、边界安全、最后标签生效）；`resolve` 固定 Muse→Muse / Poki→Poki 忽略反向标签，Auto 顺序：显式标签→QuickRequest.match(body)→沙箱关键词→保留 active；模式说明与 Auto 文案改为当前 iSH 架构、严格互斥与 @标签。
- `ModeController`：`applyActive` 仅 Auto 生效，只改本轮 active 不写 preference；固定模式无副作用；自动初始/逐条状态文案。
- `ChatModel`：prepareSend 先路由、Auto applyActive、routedText（剥离标签）用于 QuickRequest/模型消息/continuation/Namer 等，用户可见条目保留原文；QuickRequest 增加 `!museActive` 门控、匹配 routedText、open 分支再守卫；modelLoop/direct 传 `museOnly: museActive`；performCall 在 museActive 下拒绝非 `MuseSandboxTools.handles` 工具。
- `Harness`：toolSpecs `museOnly=true` 只返回四个沙箱工具（split 也同）；taskInstructions `museSandbox=true` 走 Muse 身份+沙箱说明+可选 Goals/Jailbreak/Plugins，无手机工具/bundle/skills/memory；Poki 不声明沙箱。
- 语音模式门：`PhoneVoiceModeGate` 按偏好屏蔽固定 Muse；AppModel 的 `runVoicePhoneTool`/`runFastVoicePhoneTool`/clearTap/phoneActionsAllowed 全走 preference（Auto 即使 active Muse 也允许手机语音）；VoiceModel `canTalk`/`canTalkLive`/`start`/工具结果工具闭包/openLink 门控并 `modeBlockedNotice`；FastVoiceActions `run/prewarm/invokeTool/performDirectAction/executeFastPath` 门控；PokiApp openLiveVoice/takeEntry/poki://voice 与 ChatView alert 显示提示。新增 `VoiceModeGateTests`（gate 三模式、Auto 偏好 active Muse、FastVoice 拒绝不调 tool/openLink、AppModel Muse 工具拒绝、Muse start 返回 nil）。
- `MuseSandboxTools`：instructions 明确“无 phone tools，不能打开/操作 iPhone 应用；遇到打开微信等应说明只能处理沙箱任务，绝不声称已操作 iPhone”。
- Connector 隔离：ChatModel 新增 `ChatTurnConnectors.resolve`，museActive 时不调用 mentioned/prepare/tools/connectedNames，`loop.connectorTools=[]`、不拼 connectorInstructions；Poki 保持；新增 `MuseConnectorIsolationTests` 断言 Muse 最终只有 4 沙箱工具且 0 connector 调用、Poki 保留 connector。
- Muse P2：`ChatTurnCarryover` 跳过旧 Poki 续接/restoredContext/continuation；`ChatTurnText` 纯标签空正文不回退原文；ModeRoutingTests 增补。`performCall` 的 Muse 门控仍拒绝任何非沙箱工具。

**复现/测试**
- ModeRoutingTests：固定 Muse/Poki 忽略反向标签；Auto @标签/打开微信→Poki（含中文“打开微信”与 open Calculator）/沙箱关键词→Muse/无信号保留 active/注入 quickMatch；标签剥离/大小写/多次/边界；applyActive 仅 Auto 且不改偏好。
- MuseSandboxToolsTests：museOnly 仅 4 沙箱工具、不含 do/look/open_app/finish_task 等；Muse 指令无手机工具说明/bundle ids；Poki 目录无沙箱。
- 旧行为：Muse 模式输入“打开微信”会执行 Poki open；新行为：只暴露沙箱工具、QuickRequest 不触发、performCall 拒绝手机工具。

## 2. 移除“安装与签名”

**改动**：PokiDetailsView 删除 Signing & Installation 行/moreSettings.updates/DetailsRoute.updates/SigningUpdatesPage/验证码 sheet；SigningViews 重写仅留测试兼容 UpdateStep/ExpiryWarning/.pokiDetailsOpen；删除 Welcome/Setup appleAccount 项与签名区；删除 RenewSignIn.swift 与 PokiApp renewAsk/RenewSignInSheet；ChatView 删除签名到期提示；SelfSigner 删除指向 Signing & Installation 的通知；更新 Localizable 与测试（SigningPageTests/RenewSignInTests 删除，SigningProfileTests 新增，AppModelTests 改为不再显示签名到期提示，SettingsRowLayoutTests 替换样例标题）。

**保留**：SelfSigner/SignerBridge/AppModel.signer 内部运行时用于启动、loopback recovery、安装状态守卫；不提供页面/入口/死链接。

**证据**：Swift/Catalog 中“Signing & Installation/Signing & Updates/安装与签名/SigningUpdatesPage/RenewSignIn”等用户可见引用 0；l10n 0 缺口；AppModelTests/SigningProfileTests parse 通过（XCTest 未运行）。

## 3. 移除“本地”模型提供商

**改动**：ModelUses 删除 ProviderRef.local/ModelUse.local/ModelPick.local 及 local 组/分支，ProviderRef.all 只列已配置线上/自定义；QuickFixes.Choice 删除 .apple/.downloaded 与 OnDeviceDecisions；LocalProviderMigration.runIfNeeded 一次性清理/迁移旧 QuickFixes 本地选择、senses.model、local.offered.*、local.useWhenReady 与旧 Go Voice .automatic 路由；ModelSettingsView 移除本地行/页面/推荐与“Local always there”文案；删除 Settings/LocalModels.swift；ModelTickList 删除 local；Welcome 删除本机模型项并改写 footer；清理 22 条死本地化 key。History Backtape/Apple/SensesLocalModel 内部保留用于屏幕历史笔记，不作为模型提供商/决策/Senses 选择。

**复现/测试**：ModelUsesTests 新增 testLocalProviderIsGoneAndLegacyLocalPicksMigrateSafely（无 local 组；旧 apple/downloaded 决策与 senses/offered 清理回退 .off）；grep 无模型提供商/用户可见本地模型引用；l10n 3459 keys 0 缺口。

## 4. OpenCode Go 语音模型接入

**根因**：OpenCode Go 模型列表只有 chat/decision/embedding，无 Realtime 端点；现有 Go Voice 为听写+文本回答+iOS 朗读回退。原 pick(.voice,.go) 设 routePreference=.automatic 且 usesChatGPTSubscription 在 ChatGPT 活跃时优先，导致 Go 选择被 ChatGPT/live account 覆盖。

**改动**：VoiceDirect.account 在 routePreference==.off 时返回 nil；新增 disableAllLive（关闭所有 liveVoice/OpenAI/Gemini 开关并设 routePreference=.off）；ModelPicks.pick(.voice,.go) 调 disableAllLive 并持久化 ModelUseGoStore.voice/Go 模型；选 live account/ChatGPT voice 清除 Go pick 并恢复路由；canDictate 支持仅有 Go Voice pick+provider key；VoiceView.liveModel 在无 live/ChatGPT 时显示 Go 模型；模型列表 groups(.voice) 列出全部 Go chat 模型；CustomProviderViews 保留“无 Realtime 端点，听写+Go 回答+朗读”说明。

**复现/测试**：VoiceGoSelectionTests：Go Voice pick 持久化、route .off、current(.voice)==.go、Chat 选择不变、picker 列出 Go 模型；ChatGPT credential + chat provider chatgpt 下 Go 覆盖 ChatGPT 语音；live OpenAI 账户开启时选 Go 关闭账户；切 live/ChatGPT voice 清除 Go 并可再次选 Go；只有 Go pick 时 canDictate=true；旧版 Go Voice 路由 .automatic 迁移 .off。

**审计 P1/P2 补修**：VoiceModel.canTalkLive/canTalk/startFastVoice 的 Go-only 放行（canDictate）；VoiceModel/FastVoiceActions/AppModel 的固定 Muse 偏好语音门控与提示；Auto 偏好按 preference 保留手机语音；重新开启 OpenAI live 时清 Go 并因 route==.off 恢复 `.direct`；`testFastVoiceGoOnlyCanTalkLive`、`testEnablingOpenAIAfterGoClearsGoAndRestoresDirectRoute`、`VoiceModeGateTests` 覆盖。

## 5. 验证与限制

- l10n 3459 keys/0 gap/0 unresolved；全部改动/新增 Swift parse exit 0；diff check 0。
- 测试文件（仅 parse，XCTest 未运行）：ModeRoutingTests、MuseConnectorIsolationTests、MuseSandboxToolsTests、VoiceGoSelectionTests、VoiceModeGateTests、ModelUsesTests。
- 无 iOS Simulator/真机：XCTest、UI 点按、模式/设置/模型/语音实机行为均未运行；Go 语音仅听写+Go文本+iOS朗读（无连续 Realtime 对话）。
- 其它残余见审计报告。

## 构建与产物

- `xcodebuild`：`BUILD SUCCEEDED=1`、`LM_SKIP_METADATA_EXTRACTION`=0、`grep error:`=0；构建日志 1189 行。
- `verify-ipa.sh`：`IPA_VERIFY_OK`、CFBundleIdentifier=io.github.stitchcc626.pokimuse、CFBundleShortVersionString=0.2.3-alpha、CFBundleVersion=4、MinimumOSVersion=18.0、arm64、signature=none；IPA 81,381,907 B，SHA-256 `ed1fd42730d6de35bd4b73245b5036e8c2f304067b93cfc8c63f7477754a6920`。

## 独立审计

- 报告：`docs/merge/AUDIT-MODE-CLEANUP-2026-12-20.md`
- **最终通过（P0=0、P1=0）**：独立代码/项目审计经 4 轮复核，F-1/F-2/F-3 与 P2-A/B/C 均源码关闭；最终 build 4 证据核对一致。验证边界：无 Simulator/真机，XCTest/PokiUITests 及新增测试未实跑（仅解析/随 App 构建编译）；残余 P2 记录项见审计报告第 12 节。

## 推送与 Release

- 提交：`595448c7803e5c69c98358f579684d09ad5296fa`（`feat(pokimuse): enforce strict mode isolation, remove signing/local providers, support Go voice`）。
- 分支与标签：GitHub `stitchcc626/pokimuse`、Gitee `stitchxin/pokimuse` 的 `refs/heads/pokimuse` 与 `refs/tags/v0.2.3-alpha` 均为 `595448c`；无 force push。
- Release：GitHub id 489448397 / Gitee id 1481612（`v0.2.3-alpha` prerelease），资产 `PokiMuse-0.2.3-alpha.ipa`（81,381,907 B，SHA-256 `ed1fd42730d6de35bd4b73245b5036e8c2f304067b93cfc8c63f7477754a6920`，GitHub asset id 907706655）与 `BUILD-INFO.json`（528 B，build=4，asset id 907708692）。
- 仓库 dist：`dist/PokiMuse-0.2.3-alpha.ipa`、`dist/BUILD-INFO-0.2.3-alpha.json` 已提交同步；Q1 默认推送仓库保持 active。

## 真实更新验证（0.2.2-alpha(3) → 0.2.3-alpha(4)）

- 发布核对：GitHub Release 489448397 / Gitee Release 1481612 均 `v0.2.3-alpha` prerelease，资产 IPA 81,381,907 B + BUILD-INFO.json 528 B；两端 IPA HEAD 200。
- `verify-updates-live`（最终源码同一次 WSL 编译运行）：`SOURCE=gitee COUNT=3`、`LATEST_TAG=v0.2.3-alpha VERSION=0.2.3-alpha PRERELEASE=true`、`IPA_URL_ALLOWED=true`、`BUILD_INFO VERSION=0.2.3-alpha BUILD=4 SIZE=81381907 SHA256=ed1fd427…6920`；`INSTALLED=0.2.2-alpha (3) RELATION=updateAvailable SUMMARY=发现新版本 HAS_UPDATE=true`；`AFTER_INSTALL=0.2.3-alpha (4) RELATION=upToDate SUMMARY=已是最新版本`；`UPDATE_LIVE_OK`（exit 0）。
- `verify-updates-model-live`：`SOURCE=gitee HAS_LOADED=true LOADING=false LATEST=v0.2.3-alpha BUILD_INFOS=[0.2.3-alpha build 4] ERRORS=0`；`0.2.2-alpha(3) RELATION=updateAvailable HAS_UPDATE=true MODEL_UPDATE_OK`；`0.2.3-alpha(4) RELATION=upToDate HAS_UPDATE=false MODEL_STATE_OK`。

## 未执行 / 限制

- 无 iOS Simulator/真机：`PokiTests`（ModeRoutingTests/MuseConnectorIsolationTests/VoiceGoSelectionTests/VoiceModeGateTests/ModelUsesTests/MuseSandboxToolsTests/SigningProfileTests/AppModelTests 等）与 `PokiUITests` 未实际运行，仅 parse 并随 App 构建编译；模式/设置/模型/Go 语音未实机点按。
- OpenCode Go 无 Realtime API；Go 语音为按住听写 + Go 文本回答 + iOS 朗读，非连续实时对话。
- 残余 P2：共享 ModeController.active 的 Auto 并发竞态（fail-closed 可能误拒工具/中断任务）；VoiceView 在 Go 下沿用 “Talk back and forth in real time” 通用文案；Localizable 残留旧签名/本地模型死 key；AppModelTests 两个旧签名兼容测试名称过时；History 本机 Backtape/Apple 内部设施保留但不再是模型提供商选项。
- 审计报告：`docs/merge/AUDIT-MODE-CLEANUP-2026-12-20.md`。
