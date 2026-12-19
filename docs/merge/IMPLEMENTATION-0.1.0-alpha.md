# pokimuse 0.1.0-alpha 实现与验证记录

- 版本：0.1.0（build 1，alpha）；分支 `pokimuse`；基线提交 `ae6ad9d`。
- 范围：用户确认“分阶段”交付；完整原生 Muse/iSH 沙箱、执行中三模式往返切换、hub 跨设备任务全链路留待下一阶段。
- 团队：lead + 13 个 subagent（12 个实现/研究角色 + 1 个独立 auditor），峰值 14 并发，≤15。

## 1. 已落地功能

| 验收 | 实现位置 | 说明 |
| --- | --- | --- |
| A1 App Intents | `Shared/PokiEntry.swift`、`Poki/Entry/*`、`tools/pokimuse-build/{appintents_metadata.py,ensure-appintents-metadata.sh,build-ipa.sh}` | 修正 `table:` const-value 形式、合并 `TalkHereIntent` extension、prune 重复 `.swiftconstvalues`、本机提取 SiriSSUKitModel 资源；构建日志不再跳过元数据。 |
| A2 Muse 后端 | `muse/**`、`docs/merge/MUSE_INTEGRATION.md` | 一键脚本管理 Python agent、relay/hub、Web、Electron/DSH、聊天渠道；默认回环 8787/8788、token 日志脱敏。 |
| A3 三模式 | `Poki/Modes/**`、`PokiApp.swift`、`HomeView.swift`、`AppModel.swift` | 首页三模式持久化；自动模式用模型选择初始模式并记录理由；Muse 在 relay 可达时加载同源 Web UI，否则静态预览；同 scheme/host/port 导航限制。 |
| A4 OpenCode Go | `Chat/OpenCodeGo.swift`、`OpenCodeGoCatalog.swift`、`OpenCodeGoRouting.swift`、`ModelUses.swift`、`AccountDecisions.swift`、`SensesModel.swift`、`ModelKeys.swift`、`PiLoop.swift`、`ConnectionCheck.swift` | 按模型 API 路由 Chat Completions / Responses / Messages，Gemini 经 Chat 翻译；四类用途可选 Go；固定主机、禁跨源重定向、脱敏错误。 |
| A5 更新中心 | `Poki/Updates/**` | Gitee 主/GitHub 回退、更新说明、暂停/续传与一致性探测、强制可信 SHA-256、历史版本分享回滚；无可信摘要的资产拒绝。 |
| A6 破甲 | `Poki/Advanced/**`、`Harness.swift` | 开关默认关闭，可编辑/恢复默认破甲词（4000 字符上限），注入任务/聊天提示词且不覆盖系统规则。 |
| A7 文件/沙箱/CLI | `Poki/Sandbox/**` | App 文件仅 Documents + `PokiMuse/Files`；敏感配对/备份/上下文/日志/更新/密钥项隐藏并拒绝操作；沙箱 CLI 纯 Swift、canonical 路径与符号/硬链接防护。 |
| A8 技能与插件 | `Poki/Plugins/**`、`Harness.swift`、`Plugins` UI | JSON/ZIP 清单导入、强制默认停用、启停/删除、低优先级提示词注入与 Skills 映射；`PluginCenter.activeSkills` 接入 Harness。 |
| A9 上下文与用量 | `Poki/Context/**`、`PiLoop.swift`、`ChatModel.swift`、`SessionStore.swift`、`ChatView.swift` | 服务端/估算 token 用量、上下文占用条、手动/自动压缩（默认 80%/保留 8 条）、存档与恢复。 |
| A10 权限中心 | `Poki/Permissions/**`、`Shared/Localizable.xcstrings` | 4 分组 15 行聚合 Poki 控制项与系统权限状态，跳转现有路由/系统设置；53 条权限文案已合并中/繁。 |
| A11 备份恢复 | `Poki/Backup/**` | 允许列表导出、排除 Keychain/vault/日志/配对等；格式版本与 SHA-256 校验、merge/replace、replace 前自动快照、导入边界校验。 |
| A12 日志中心 | `Poki/LogsUI/**`、`AppLog.swift` | 级别/来源/日期/搜索、详情、脱敏导出、清理；2MB × 5 轮转；审计事件独立保留。 |
| A13 构建交付 | `dist/PokiMuse-0.1.0-alpha.ipa`、`dist/BUILD-INFO-0.1.0-alpha.json`、`docs/releases/0.1.0-alpha.md` | 见下方构建与校验。 |
| A14 协作审计 | `docs/merge/AUDIT-0.1.0-alpha.md` | 独立 auditor 完成基线、阶段二阻断清单与提交前终审。 |

Settings 统一入口（`PokiDetailsView.swift`）：`PokiMuse Toolbox` 分组新增 Update Center、Files & Sandbox、Skills & Plugins、Permissions Center、Backup & Restore、Log Center、Model Breakout；Context 用量条由 context 模块直接接在会话页。

## 2. App Intents 元数据修复

- 原因 1：x86sim 拒绝字面量 `table: "Entry"` 的 const-value；改为运行期 `nil ?? "Entry"`。
- 原因 2：`TalkHereIntent` 的 app-only extension 放在独立文件导致同一 typeName 在两个 `.swiftconstvalues` 中重复；并入 `PokiEntry.swift` 的 `#if POKI_APP` 块，并保留 `prune` 兜底。
- 原因 3：x86sim AppIntentsSSUTraining 缺少 SiriSSUKitModel 资源；用本机 `Xcode_27.3.xip` 执行 `x86sim ctl xip siri-ssu --out ~/.cache/xtool/darwin-pokimuse.xtoolsdk.SiriSSUKitModel` 补齐。
- 结果：最终 `build/pokimuse-xcodebuild.log` 中 `LM_SKIP_METADATA_EXTRACTION` 计数 0、`BUILD SUCCEEDED`；`Poki.app/Metadata.appintents/{extract.actionsdata 18454B, version.json 46B, root.ssu.yaml 2346B}`；12 actions；App Shortcuts 2 条：`TalkHereIntent → Poki Voice`、`SendTaskToPokiIntent → Send Task`；Widget 9 actions。
- 注意：App Shortcuts 元数据已在包内，但真机系统注册仍需真机确认。

## 3. OpenCode Go 实测

- `GET /inference/go/v1/models`：200，38 个模型（30 chat、5 decision、3 embedding）。
- Chat Completions `deepseek-v4.1-flash` 200；Responses `gpt-6-luna` 200；Messages `claude-haiku-5-5` 200；Gemini 原生带 Bearer 200 而 `?key=` 401，因此实现经 Chat Completions 翻译且实测 200。
- Decisions（chat 提示 / systemone `jev-1.14`）200；Senses 提示 `gpt-6-luna` Responses 200；缺 `x-opencode-session` 返回 400；重定向单测证明 302→evil.example 不携带认证。
- 密钥未写入仓库/日志；原始响应不含完整 key。

## 4. 构建与校验

- 最终 `xcodebuild` 成功（WSL simbox，Xcode 27.3 SDK + Swift Build，Release arm64，无签名）。
- IPA：`dist/PokiMuse-0.1.0-alpha.ipa`，77,048,660 字节，SHA-256 `79d0f9d92dc7d39bd04a001170cd8af4700920adb897b1930de6c39565a11d7a`。
- `verify-ipa.sh`：`IPA_VERIFY_OK`；`app=Poki.app executable=Poki`；`signature=none`；arm64。
- Info.plist：`CFBundleDisplayName=PokiMuse`、`CFBundleIdentifier=io.github.stitchcc626.pokimuse`、`CFBundleShortVersionString=0.1.0`、`CFBundleVersion=1`、`MinimumOSVersion=18.0`。
- IPA 456 个条目，含 `PokiWidgets.appex`、App 与 Widget 的 `Metadata.appintents`、Muse 静态资源；`BUILD-INFO` 记录 `launcher=real`、`codex_voice=fallback`、`app_shortcuts=[TalkHereIntent, SendTaskToPokiIntent]`。
- 修复过程：`ModelUses.swift` 混合 `return`/表达式 getter 两处编译错误已修复；P1 审计修复（文件管理器过滤、强制更新摘要、Muse 文案）完成后重建并重验。

## 5. 测试证据（如实区分执行层级）

| 模块 | 已执行证据 | 未执行 |
| --- | --- | --- |
| Muse 后端 | `muse/bin/muse-smoke.sh` 6 passed；上游离线单测 44 passed；muse-up 测试端口 start/status/probe/stop 通过 | 真实模型对话、真实渠道 SDK、Electron 启动 |
| Modes | Linux 逻辑 harness 与 controller harness（23 log lines）通过；测试文件含 16 个 XCTest 用例，XCTest 套件未在 Xcode 执行 | WKWebView 真机渲染、自动模式真实模型调用 |
| Updates | Linux XCTest 27 tests / 0 failures；`-typecheck` 通过 | 真机实际续传/分享面板 |
| Sandbox | Linux XCTest 28 tests / 0 failures；iPhoneOS 27.3 SDK typecheck 0 error | 真机 UI 点击 |
| Plugins | Linux XCTest 32 tests / 0 failures；开发期纯逻辑 62 + 29 checks | 真机文件提供方/UI |
| Backup | 纯逻辑 harness 88 checks；XCTest 文件已写但未在 Xcode 跑 | Xcode XCTest、真机文件选择器 |
| LogsUI | Linux driver checks 通过；核心 `-typecheck` 通过 | 模拟器 XCTest/UI |
| Context | 纯 Swift 核心测试通过（空/3000 条/摘要失败/恢复） | Xcode XCTest |
| Jailbreak | 104 项逻辑断言；15 个 XCTest | 模拟器 XCTest |
| Permissions | 映射/目录逻辑 24 个 XCTest 用例文件；Linux shim `-typecheck` 通过 | 模拟器 XCTest/系统权限实机 |
| OpenCode Go | 真实 API 请求与重定向单测、`-parse`/独立 `-typecheck` | 真机端到端 |
| App Intents | 实际 WSL 构建 + 元数据校验脚本 verify 通过 | 真机系统注册 |

所有 SwiftUI 新页面均经过最终 `xcodebuild` 编译（不是仅语法解析）；完整 Xcode 模拟器 XCTest 套件未在本机运行。

## 6. 审计修复与残留风险

已关闭 P1：产物过期（最终重建重验）、文件管理器敏感项暴露（收窄根 + canView/canModify 过滤 + 测试）、更新无摘要放行（强制可信 SHA-256 + manifest 域名白名单移除 + 测试）、A3 文案/文档冲突（代码、文案与 MUSE_INTEGRATION 已同步）、测试证据如实归档。

残留 P2（阶段一/二审计记录，未阻断本版，下一阶段处理）：
- 备份 replace 为非原子多存储操作，自动快照可恢复但非事务；沙箱单文件哈希未逐一校验。
- 更新续传对缺失 ETag/Last-Modified 的服务器仍允许续传（有长度与 Range 校验）；历史 IPA 分享前的 sidecar 哈希复核可加强。
- 远程 Muse WebView 使用非持久化数据存储（每次需重新登录）；Muse relay `CODE_SENDER=log` 验证码仅部分脱敏；hub 远端控制默认随上游启用，建议家庭部署显式设 `remote_control=false`。
- 旧 `nz.zheha.poki` URL scheme/Keychain service 命名仍用于兼容；自定义 http 端点与明文 ATS 例外仍存在（UI 有本地明文警示）。
- `muse/.venv` 依赖锁未带哈希；Electron/DSH 构建与真机安装未验证。

## 7. 真机验证缺口

- 未在物理 iPhone 上重签安装，未验证启动、App Shortcuts 注册、三模式页面、Muse WebView 渲染/登录、OpenCode Go 真实对话、权限交互、更新续传与文件选择器。
- 建议真机按顺序验证：安装启动 → Models 添加 OpenCode Go → 选择 Chat/Decisions/Senses → 首页三模式 → Muse relay/静态回退 → 更新中心检查 → 备份导出/恢复 → 沙箱 CLI。
