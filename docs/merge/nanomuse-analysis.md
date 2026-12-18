# nanoMuse 上游分析报告（供 pokimuse 合并决策）

- 对象：`D:\workspaces\deepseekworkspace\_pokimuse-research\nanoMuse`（浅克隆 HEAD `85b5b789224bc308ec37446fdecffdcc2afab07e`，2026-12-12，README 标注 **1.0.11 Lantern**）。本报告只读调研，未改源码、未重跑构建。
- 旁证：`D:\workspaces\deepseekworkspace\20261215_v3\output\HANDOVER-nanoMuse.md` 记录 2026-12-16 已在本机 WSL 用 simbox 从 nanoMuse 1.0.15 真实归档出 arm64 无签名 IPA（58,374,924 B，Bundle ID `io.github.nanomuse.app`，最低 iOS 16.0，含 3 个 appex），工程 `/home/simbox/projects/nanoMuse-v15`（2.4 GB，含原生依赖产物与 DerivedData）。
- 本机技能：`C:\Users\stitch\.dsh\skills\simbox-ios-build\SKILL.md`（WSL Ubuntu 24.04.5 + simbox 0.1.1 + x86sim 0.15.0 + 完整 Darwin SDK Xcode 27.3 + Swift Build sweetpad + Swift 6.4.3；默认 arm64 无签名 IPA 交全能签重签）。

## 1. 顶层结构与职责（`AGENTS.md:3-21`、目录实列）

| 路径 | 职责与证据 |
|---|---|
| `nanomuse/` | Python 运行时：agent 循环、Sentinel、工具、hands、记忆/目标/例程、MCP/skills、云与 hub 客户端、Web 服务（FastAPI+WS）。`docs/architecture.md:31-51`；子目录 `agent sentinel tools llm memory goals reminders triggers skills hub phone computer bridge server channels coding contacts calendar vault sync evaluation avatar` |
| `cloud/` | nanoMuse Cloud 中继：FastAPI+SQLite；短信/邮箱/密码登录、模型额度转发、hub `/v1/hub`、会话同步 `/v1/sync/*`、运营后台 `cloud/console`。`AGENTS.md:9,34-36`、`cloud/pyproject.toml` |
| `web/` | Web 控制台 Vite+React+TS+Tailwind，构建到 `nanomuse/server/static/`。`AGENTS.md:10` |
| `harness/dsh-nanomuse/` | 桌面主体：DeepSeek Harness 插件 bundle（TS/React，GPL-3.0-or-later，Node>=22，pnpm 11.29.0）。`docs/harness.md:12-29`、`harness/dsh-nanomuse/package.json` |
| `harness/desktop/` | Electron 44 外壳，启动 DSH Host、内置 bundle 与 PyInstaller hands 运行时。`harness/desktop/package.json` |
| `android/` | OpenMinis 1.13 上游子树（GPL-3.0，勿重构）：`src/android`（io.github.nanomuse.* 等）、`src/ios`（iOS 应用，自有 `NanoMuse/`）、`src/shared`、`deps/`（iSH/PRoot/LAME/FFmpeg/Alpine/rclone 脚本与子模块）。`AGENTS.md:13-15,63`、`.gitmodules` |
| `scripts/` | 发布、`rebrand.py`、图标、`providers-json.mjs`/`connectors-json.mjs`、`self-host.sh`、`desktop-app/` |
| `assets/` `tests/` `docs/` `config/` | 品牌与头像预设；126 个 pytest 文件（MockLLM 无网络）；VitePress 文档；`config.example.toml` |

关键入口：`nanomuse/app.py`（组合根）、`nanomuse/agent/core.py`（`MuseAgent.run()`）、`nanomuse/sentinel/{gate,policy,audit,review}.py`、`nanomuse/vault/vault.py`（Fernet，`{{vault:NAME}}`）、`nanomuse/tools/*`、`nanomuse/llm/*`、`nanomuse/memory/store.py`、`nanomuse/goals/store.py`、`nanomuse/server/{service,outbox,api,webui,events}.py`（`docs/architecture.md:33-51`）。

## 2. 能力全景

- **iPhone/iPad**：原生 SwiftUI 工程 `android/src/ios/Minis.xcodeproj`（scheme `Minis`），OpenMinis 1.13 的 iOS 半边，自有代码在 `NanoMuse/`（123 个 swift 文件）。已实现中继账户/登录、额度与 Cloud 模型组、自有 key 目录与四槽位模型（Chat/操作屏幕/图片/视频；iPhone 上操作屏幕禁用 `docs/ios.md:244-245`）、ChatGPT/Claude/Kimi/OpenRouter 订阅登录、Keychain（中继 key 仅本机）、代理、Connectors、Goals/Feed/routines（受 iOS 后台限制：仅前台运行+本地提醒 `docs/ios.md:206-215,1047`）、头像/视频片段、Hub/Reach/远程审批、MCP。**没有手机自身屏幕操作（Hands）**（`docs/ios.md:1050`、`README.md:119`）。
- **Android**：OpenMinis + `io.github.nanomuse.*`（account avatar cloud feed goals hands hub etc.）；Alpine+PRoot 沙箱，可操作本机屏幕。JDK21、NDK r27c、CMake 3.22.1、Go 1.25+（`AGENTS.md:50-52,90`）。
- **Desktop**：DeepSeek Harness（MIT，Cordis 插件系统）bundle + Electron；账户/头像/声音/Hands/Reach/Remote control/task/Connectors 做进插件，循环/工具/技能/日程/目标/记忆用 dsh 自带（`docs/harness.md:12-29,252-274`）。
- **Web**：`nanomuse serve`（默认 127.0.0.1:8787）提供 Python 运行时+内置 React SPA，REST+WS，无 hands；中继自带 `/app` 与后台 `/app/admin`（`docs/app.md:15-21`）。
- **relay/cloud**：单 Python+SQLite，Docker+Caddy 自托管；登录（邮箱/大陆手机号短信/密码/邀请）、免费额度、自有 key 直连不经中继、上游模型与媒体、会话同步、数据删除、公告更新；默认 `https://cloud.nanomuse.cn` 可换服（`docs/cloud.md:797-881`）。
- **Hub 多设备**：每设备出站 `WS /v1/hub`，帧 hello/welcome/devices/call/result/event/task/stop/approve/sync/working；15 分钟调用超时；凭证绑定 device_id/kind；动作按设备 `hello.actions` 宣告，目标不二次审批（发起端审批）；iOS 支持 info/open/notify/task/stop，screen 返回 no_screen、shell/files 返回 not_supported（`docs/hub.md:31-60,281-398,470-483`）。
- **Harness/Agent**：`MuseAgent` 每轮重建系统提示（profile/语言/记忆/目标），循环模型→`Sentinel.guard()`→工具，支持中途消息、卡死检测、max_steps；Sentinel allow/ask/deny、taint、vault 解析、脱敏、JSONL 审计；审批 memory once/chat/always；hold 交接登录/CAPTCHA（`docs/architecture.md:29,39`、`README.md:88`）；每 thread 一个 agent，共享 memory/goals/vault/audit（`docs/architecture.md:62-69`）。
- **Shell/Browser/MCP/Skills**：工具文件 `nanomuse/tools/`（files shell web email browser browser_backends memory_tools goal_tools reminder_tools trigger_tools skills_tool mcp_tools mcp_resources phone computer devices coding_tool calendar_tool contacts_tool surface terminate）；服务端 Playwright 或手机 WebView，live 卡片+用户接管；MCP stdio/streamable HTTP/SSE 与每工具风险覆盖，约 70 个远程 Connectors（OAuth DCR/PKCE/loopback 代理）；Skills 内置+用户 SKILL.md 可编辑开关导入（`docs/app.md:64,298-303`、`docs/harness.md:269`）；渠道飞书/钉钉/企业微信/Telegram 可选。
- **Memory/Goals/例程/触发/Feed/Ideas**：SQLite 记忆（关键词+语义、IDF、变更日志撤销）、SOUL/GLOBAL/日记 Markdown；Goals 分 Tracking/普通、领域/日期/步骤/计划修订提案；reminders/routines 语法与 `scheduled-deliveries.db` 持久 outbox（崩溃补跑一次）；triggers 四类（新邮件/事件前/webhook/设备上线）；Feed 每日简报与准备卡片；Ideas；Library；五 tab（`docs/app.md:54-80`、`docs/architecture.md:47`）。
- **Provider**：四槽位 Chat/Hands/Pictures/Clips；中继额度、31 家自有 key 目录、ChatGPT/Claude/Kimi/OpenRouter 订阅、本地 Ollama/LM Studio/vLLM、Custom OpenAI 兼容端点（`docs/own-key.md:10-88,360-383`、`nanomuse/llm/providers.json`）。

## 3. 依赖

- **Python**（`pyproject.toml:24-69`）：>=3.11；openai、pydantic、httpx、typer、rich、loguru、cryptography、tenacity、ddgs、beautifulsoup4、html2text、mcp、fastapi、uvicorn、qrcode、pywebpush、python-dateutil、pillow、pypdf、zstandard、Windows tzdata；extra browser(playwright)、hands(mss/pyautogui/pyperclip，macOS pyobjc)、dev、feishu(lark-oapi)、dingtalk、wecom、all。入口 `nanomuse`/`nanomuse-device`/`nanomuse-browser`/`nanomuse-open`。
- **Node**：>=22；web React18/Vite8/Tailwind4/TS5.6/Vitest；cloud console 同构；dsh-nanomuse pnpm 11.29；desktop Electron 44.11.6、electron-builder、electron-updater、@computer-use/nut-js。
- **iOS 原生**：Xcode 工程 `Minis.xcodeproj`（objectVersion 70，`project.pbxproj:6`）；**非 Flutter、无 Podfile**（顶层/android/harness 检索 flutter 无命中）。远程 SPM 4 包：RealTimeCutVADLibrary、SwiftAnthropic、swift-cmark、SwiftMath（`project.pbxproj:2512-2515,3803-3828`）；`Rclone.xcframework`（`project.pbxproj:1200`）；从源码构建的 LAME 3.100、FFmpeg 6.1.2 frameworks（LGPL 配置，禁 `--enable-gpl/--enable-nonfree`）、iSH 静态库、Alpine rootfs（`android/BUILDING.md`、`android/deps/build_*.sh`）。子模块 `android/deps/ish`（OpenMinis/ish-arm64）、`android/deps/proot`（nano-muse/proot）（`.gitmodules:1-7`）；**本浅克隆子模块未初始化**（`git submodule status` 前缀 `-`，ish 目录为空），无原生产物、无 `Generated/*.swift`。
- **Android**：JDK21、NDK r27c、CMake3.22.1、Go1.25+、`scripts/android/build-natives.sh`。
- **外部服务**：中继、模型厂商、Bailian 媒体、SMTP/阿里云短信、约 70 MCP 连接器、聊天渠道、搜索 provider。

## 4. iOS 构建

- **工程/目标**：`android/src/ios/Minis.xcodeproj`，scheme `Minis`，target：Minis（主 app）、MinisShare、MinisFileProvider、AgentWidgetExtension、MinisTests、MinisUITests（`project.pbxproj:2356-2462`、`Fastfile`）。
- **Bundle ID**：`io.github.nanomuse.app` + `.ShareExtension`/`.FileProvider`/`.AgentWidget`；App Group `group.io.github.nanomuse.app`；iCloud 容器 `iCloud.io.github.nanomuse.app`；URL scheme `nanomuse`、`nanomuse-mcp`，应用内链接仍 `minis://`（`docs/ios.md:111-121`、`scripts/rebrand.py:48-55`、`project.pbxproj:3506,3588,3615,3642`、`Minis.entitlements`）。
- **最低 iOS/Swift**：主 app 与扩展 `IPHONEOS_DEPLOYMENT_TARGET=16.0`、`SWIFT_VERSION=5.0`（`project.pbxproj:3493,3506,3510,3548,3581,3608,3635`）；测试 target 26.2/Swift 6.0（`project.pbxproj:3238,3244,3290,3297`）；工程级 16.0（`3387,3450`）；`AGENTS.md:89` 亦以 iOS 16 为部署目标（用 `.nmOnChange` 避开 iOS 17 两参 onChange）。`android/BUILDING.md` 写的“targets iOS 26.2/Swift 6.0、iOS 26 SDK”为上游文档滞后，实际部署下限以工程文件 16.0 为准。
- **签名**：工程 `DEVELOPMENT_TEAM=""`；上游 CI 用 Fastlane 手动签名（Apple Distribution 证书+4 个 App Store profile，均来自 secrets），只走 TestFlight、不上架、不发布可侧载 IPA（`docs/ios.md:12,858-860,941-963,1058-1059`、`Fastfile`）。无签名设备构建：`xcodebuild build -project Minis.xcodeproj -scheme Minis -configuration Debug -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO`（`AGENTS.md:55`）。
- **Entitlements**：App Groups、iCloud/CloudKit、HealthKit（含 clinical records）、HomeKit、NFC、WeatherKit（`Minis.entitlements`）。无签名+全能签重签后这些 capability 可能不可用，需实机验证；聊天/中继/模型基本功能不依赖。
- **原生桥与资源**：`NativeOffloads/` 约 60 个 ObjC/Swift 桥（Alarm/Bluetooth/BrowserUse/Calendar/Clipboard/Config/Device/FFmpeg/HealthKit/HomeKit/Location/Maps/Media/ModelUse/NFC/NLP/Notification/Open/Photos/Player/Reminders/Sessions/Speak/Speech/Vision/Weather 等）；`iSH/{ISHKernel,ISHShellExecutor,RootfsManager}`；`Vendor/cppjieba`；`NanoMuse/Resources/{providers.json,connectors.json,ideas.*.json,dragon-*.webp/mp4,...}`。
- **构建前准备**：`git submodule update --init --recursive`；`cp Configs/ProviderCustomization.xcconfig.example Configs/ProviderCustomization.xcconfig`（空值可编，仅 Claude OAuth 需 `ANTHROPIC_OAUTH_IDENTIFIER_PROMPT`，`ProviderCustomization.xcconfig.example:8-17`）；补齐 Run Script 生成的 `Generated/ProviderCustomizationGenerated.swift`、`Generated/DebugSkillGenerated.swift`；Linux 下 `build_ffmpeg.sh` 的 `sed -i ''` 改 `sed -i`，iSH `meson.build` 的 `gadgets` 固定 `aarch64`；顺序 `build_lame → build_ffmpeg → build_ish → prepare_alpine_rootfs → build_rclone_ios`（`docs/ios.md:849-856`、`android/BUILDING.md`）。原生库为 device-only 片，**不能链接模拟器**（`docs/ios.md:858-860,998-1003`）。
- **本机 WSL simbox 可行性：已证实可行**。`HANDOVER-nanoMuse.md` 记录 2026-12-15/16 在本机以 `xcodebuild` 替身 + Swift Build（sweetpad）引擎成功 archive nanoMuse 1.0.15（`/home/simbox/projects/nanoMuse-v15`，含 iSH/Alpine/LAME/FFmpeg/rclone 原生产物与增量 DerivedData），产出通过校验的 arm64 无签名 IPA。关键：首次全量 Swift 编译约 20–40 分钟（7.7 GB RAM 用 `-jobs 6`）；FFmpeg umbrella 必须用 `relink-ffmpeg-umbrella.sh` 重链，否则 ld64.lld 产生 `duplicate linked dylib` 真机启动闪退；`xtool` 路线因 `.xcstrings/.xcassets` 不可用；`XCODEBUILD_ENGINE=xcbuild` 不支持 SPM/archive，勿用；App Intents 元数据处理器会跳过 `SendPromptIntent.files` 参数（不影响安装启动）。关键脚本：`D:\workspaces\deepseekworkspace\20261215_v3\scripts\archive-nanomuse-swiftbuild.sh`、`relink-ffmpeg-umbrella.sh`、`run-build-*.sh`；日志 `/home/simbox/nanomuse-archive-swiftbuild.log`。1.0.11 树结构相同，同工具链应可构建；最快路径是复用 `nanoMuse-v15` 工程作为基线。

## 5. 模型接入与配置/密钥

- **统一目录** `nanomuse/llm/providers.json`（version 1，updated 2026-10，`capabilities: chat/vision/image/video`，`auth_kinds: key/none/oauth-chatgpt/oauth-claude/oauth-gemini/oauth-openrouter/device-kimi`）；`scripts/providers-json.mjs` 生成桌面与手机的 `providers.json`，CI `--check`（`AGENTS.md:65`、`docs/own-key.md:85-88`）。
- **31 个条目**（正则提取 id 去重）：bailian, deepseek, moonshot, zhipu, siliconflow, volcengine, minimax, openrouter, openai, anthropic, gemini, xai, groq, mistral, opencode-zen, opencode-go, standardcompute, api-route, cheaperinference, opper, atmorouter, uberllm, trustedrouter, synap, llmtr, worldrouter, aimlapi, ollama, lm-studio, vllm, custom。
- **协议/实现**：`nanomuse/llm/{openai_chat,openai_responses,prompt_tools,codex,chatgpt,chatgpt_proxy,gemini_backend,gemini_oauth,gemini_proxy,catalogue,factory,retry,budget,vision,session,base,mock}.py`（`docs/architecture.md:46`）；中继侧 `cloud/nanomuse_cloud/providers.py`+`providers.json`。
- **配置存储**：Python 运行时 `config/config.toml` 或 `~/.nanomuse/config.toml`（搜索顺序 `nanomuse/config.py:3-8`），数据目录 `~/.nanomuse`；`<data_dir>/app-settings.json` 叠加模型/连接器/MCP（`nanomuse/config.py:14-15`）；密钥以 `{{vault:NAME}}` 存 Fernet vault（`nanomuse/vault/vault.py`、`docs/architecture.md:40`）；`/api/vault` 只列名不回显值（`docs/app.md:303`）；支持 `${ENV}` 展开；`config/config.toml`、`cloud/.env` 被 git 忽略（`AGENTS.md:74`）。
- **iOS 密钥**：中继 key 仅本机 Keychain（不进 iCloud Keychain、首解锁后可用；`NanoMuseAccountData.swift:18,234-271`）；自有 provider key 经上游 `ProviderKeychainHelper` 存 Keychain（`306`）；代理密码存 Keychain（`docs/ios.md:398-410`）；非敏感偏好放 UserDefaults（`NanoMuseAllowance.swift` 等）。**中继**：同步的 provider 条目 AES-256-GCM 静态加密（`docs/cloud.md:868-872`），profile/docs 拒收密钥字段（`862,865`）。
- **OpenCode Go：支持**。`providers.json` 条目 `id: opencode-go`、`protocol: openai`、`base_url: https://opencode.ai/zen/go/v1`、`key_url: https://opencode.ai/auth`、`auth: ["key"]`、`regions: ["global"]`、`capabilities: ["chat"]`、`defaults.chat: deepseek-v4.1-flash`、`session_header: x-opencode-session`。note：Go（$10/月）或 Go Plus（$40）订阅后控制台申请 key；按模型计月/周/5 小时限额；客户端需自报身份并每会话带稳定 `x-opencode-session`（运行时发头：`nanomuse/llm/factory.py:35-57`、`openai_chat.py:64-68`、`catalogue.py:93-94`；iOS 有 `NanoMuseOpenCodeSession.swift:6,20`，桌面走适配器路由）；手机端只走 OpenAI 格式；唯一视觉模型 `deepseek-v4-flash-vision-exp` 已退役，故 **Hands 未声明**；无套餐登录只有 key。→ 聊天可用；不能看屏操作手机，不满足 Poki Hands 需求。
- **订阅/本地**：ChatGPT（Codex OAuth）、Claude、OpenRouter、Kimi 设备码（`docs/ios.md:380-397`）；Ollama/LM Studio/vLLM 默认 `:11434/:1234/:8000` 可无 key、Custom 任意 OpenAI 兼容端点（`docs/own-key.md:360-383`）。

## 6. 许可证与品牌约束

- 主许可 **GPL-3.0-or-later**（`README.md:44,275`、`pyproject.toml:10-17`、`LICENSE`、`NOTICE`、各 package.json）。`NOTICE`：Android/手机树基于 OpenMinis 1.13（GPL-3.0，tag 1.13/commit 4ef2900），2026-09-24 起修改；早期 Python 线（tag `pre-openminis`）MIT。
- 第三方：FFmpeg 配置 **LGPL**，不要加 `--enable-gpl`/`--enable-nonfree`（`android/BUILDING.md`、`THIRD_PARTY_NOTICES.md`）；Mika 的无线调试配对/后台截屏 UI 为 Apache-2.0（`NOTICE`）；DSH MIT 外部依赖，bundle 本体 GPL-3.0-or-later（`docs/harness.md:321-328`）。
- 品牌：nanoMuse 独立社区项目、与 Meta 无关，Muse 为 Meta 商标，默认小龙自有；不逐字复制 Meta UI 文案（`README.md:269-271`、`AGENTS.md:68`、`NOTICE`）；OpenMinis 名称/logo 不用作自有应用（`NOTICE`）；DSH/DeepSeek Harness 是 DeepSeek 名字，只说 built on DeepSeek Harness（`docs/harness.md:325-328`）。
- 工程约束：`android/` 保持可 `git subtree pull`；新代码放新文件（`io.github.nanomuse.*`/`NanoMuse/*.swift`），改上游文件每处 `// nanoMuse:`，不改 Kotlin 包名/namespace/沙箱路径；品牌化只跑 `scripts/rebrand.py`（幂等）；锁文件 resolved 仅公共 npm registry；可见字符串补齐所有 locale；文案禁营销词/感叹号/最高级/破折号（`AGENTS.md:63-74`）。
- **Poki 侧**：源码 **AGPL-3.0-only**（`poki/LICENSE`、`poki/README.md`）；Poki 熊形象、应用图标、宣传图为独立版权素材、不在 AGPL、fork 须替换（`poki/BRAND.md`）。与 GPL-3.0-or-later 组合分发需按 AGPL-3.0 提供完整对应源码（含网络服务源码可得）并保留 GPL/LGPL/第三方声明；品牌素材二选一，改名换形象后也要满足开源义务。

## 7. 合成 pokimuse：吸收/替换/剔除

**最值得吸收**：
1. **审批与安全层（Sentinel + 审批卡 + 授权记忆 + 审计 + 密钥隔离）**：allow/ask/deny、风险、taint、vault、once/this chat/always、远程审批回传发起端、hold 交接登录/CAPTCHA、密码验证码由用户输入。Poki 已有付款/删除/钱包硬确认，可叠加通用策略引擎与授权记忆/审计（`docs/architecture.md:39`、`README.md:88`、`NanoMuseApprovalGrantTarget.swift`、`nanomuse/sentinel/`）。
2. **模型抽象与 provider 目录**：统一 `providers.json` 生成到各端、OpenAI/Responses/Anthropic/Gemini/Codex 翻译、`x-opencode-session` 等厂商头、四槽位选择与失败卡片/回退、OpenCode Go 已在列（`nanomuse/llm/`、`docs/own-key.md:47-88`、`NanoMuseModelSlots.swift`）。
3. **个人记忆 + 目标/例程/触发/Feed**：Markdown 可读（SOUL/GLOBAL/日记/例程）+ SQLite 检索；Goals 步骤/进度/计划修订提案；outbox 持久化崩溃补助；四类触发；iOS 前台补跑与本地通知实现可参考（`docs/app.md:72-80`、`NanoMuseGoals.swift`、`NanoMuseScheduler.swift`）。
4. **多设备 hub 协议与持久设备会话**：出站 WS、能力宣告、`@设备` 委派、turn_id 幂等、`task.status` 断线恢复、`stop` 精确取消、`interrupted` 不重放、跨设备审批、profile/连接器/会话/working 同步；协议文档与四端实现+`tests/test_hub.py` 齐全（`docs/hub.md:9-29,281-365,452-494`）。
5. **中继（cloud）与自托管形态**：单进程 FastAPI+SQLite+Docker/Caddy，含登录、额度、转发、同步、hub、数据删除/贡献开关、公告，可整套自托管或只取协议/模块（`docs/cloud.md:797-881`）。
6. **MCP + Skills + Connectors**：MCP 三传输、每工具风险、OAuth DCR/PKCE/loopback 凭证代理、约 70 服务目录、SKILL.md 生命周期（`docs/app.md:298-303`、`docs/harness.md:269`）。
7. **iOS 壳层资产（若沿用 OpenMinis 树）**：iSH+Alpine 沙箱、Muse 布局/头像/模型槽位/自有 key 表单、Keychain/账户数据隔离、Remote Approval、Device Mention、资源生成脚本、iOS16 兼容与零警告 CI（`docs/ios.md:97-500,843-1051`）。
8. **工程化资产**：`rebrand.py` 幂等品牌化、单一目录生成+CI `--check`、pytest MockLLM 离线测试、全 locale 约定、`self-host.sh`/Docker。

**应替换/改造**：nanoMuse Cloud 默认中继地址与运营功能（额度/邀请/公告/star 提示/更新检查/数据贡献/`POST /v1/events` 遥测/`X-NanoMuse-*` 头）替换或关闭；`nanomuse.cn` 更新源、GitHub 链接、`nanomuse://` scheme、`io.github.nanomuse.*` Bundle ID 全改；品牌名/小龙/图标/OpenMinis 内部 `minis://` 约定换为 pokimuse 品牌（保留 Poki 名与熊素材时遵守 `poki/BRAND.md` 与 AGPL）。**Hands 能力必须来自 Poki**：nanoMuse iOS 无本机屏幕操作（`docs/ios.md:1050`、`README.md:119`），Poki 的 PokiCore/launcher/tunnel/审批应为操作主干，nanoMuse 以工具/能力包接入。

**应剔除/不纳入**：飞书/钉钉/企业微信/Telegram 渠道（非必需）、头像视频片段（Bailian 专属）、Desktop Electron 壳与 PyInstaller 运行时、Web 运营后台、自家更新/公告/star 提示/评测脚本、`demo/ site/ website/`；中继计费/邀请/充值/审核地址等运营代码（除非做对外服务）；不要 Meta Muse 素材；若只做 iPhone 则不带 Android 树，若不需本地 shell/媒体工具可评估去掉 iSH/FFmpeg（但与 `Minis` 工程结构深度耦合，删改成本高）。

## 8. 技术栈冲突与整合建议

| 维度 | nanoMuse iPhone | Poki iPhone | 建议 |
|---|---|---|---|
| 语言/UI | SwiftUI+UIKit（OpenMinis 1.13，iOS 16，主 target Swift 5.0，4 个 SPM 包） | SwiftUI（iOS 18+，Xcode 27.1/iOS 27.1 SDK，XcodeGen `project.yml`，Widget/Tunnel、PokiCore/PokiLoopback、Rust `libpoki_launcher.a`） | 同为原生 Swift，可做单 App 多模块；统一最低 iOS（建议 18 对齐 Poki）与工程生成方式（XcodeGen 或并入 poki 工程） |
| Agent 运行地 | 原生 Swift agent+可选 iSH Python 工具；中继模型 | 原生 Swift + 本机 MCP（PokiCore）+可选外部账号；USB 引导 launcher/tunnel | 保留 Poki 的屏幕操作/审批主干，nanoMuse 以 Swift Package 提供模型路由/记忆/目标/审批策略/同步 |
| 模型 | providers.json 31 项+四槽位+中继/订阅/自有 key | 自有账号（ChatGPT/Claude/OpenRouter/OpenCode Go 等） | 采用 nanoMuse 目录与四槽位 schema 统一；注意 OpenCode Go 无视觉/Hands |
| 多设备/远端 | Cloud `WS /v1/hub`+`/v1/sync/*`+账户 | Cloudflare Worker relay + 本机 tunnel + Poki CLI/Mac 配对 | 两套 relay 不通用；选一套为主，或把 hub 协议做成传输适配层；勿同时跑两套账户/同步 |
| 依赖/构建 | 5 个源码原生依赖 + 4 SPM，device-only | XcodeGen + Swift 包 + Rust launcher | 均可在本机 simbox 构建；合并后首次编译与维护成本升；是否保留 iSH 沙箱取决于本地 shell/MCP 需求 |
| 许可 | GPL-3.0-or-later（OpenMinis GPL-3.0、FFmpeg LGPL） | AGPL-3.0-only（源码）；熊/图标素材单独版权 | 组合按 AGPL-3.0 分发并给完整对应源码+声明；品牌素材二选一 |

**推荐路线：单 App、原生 Swift 为主干、模块化接入**。以 Poki 的 XcodeGen iOS 工程为核心壳与 Hands/审批/隧道主干，移植 nanoMuse 为独立 Swift 模块（`NMProviders` 目录+协议头+四槽位；`NMMemory/Goals/Scheduler` SQLite+Markdown；`NMApprovals` 在 Poki 审批卡前加策略/授权记忆/远程回传；`NMHub` 可选，传输适配到 Poki relay 或自有中继）。不引入 Python 运行时/Electron/Web 壳，除非明确需要其 Linux shell 工具生态。

次选：若必须复用 nanoMuse 完整 Agent 能力，则以 `Minis.xcodeproj` 为宿主，把 Poki 屏幕读取/注入/审批封装成 `hands` 工具集或远程 MCP 服务供 agent 调用，UI 改 pokimuse 品牌；代价是 iOS 16 基线、iSH/FFmpeg 等重原生依赖、需适配 iOS 18 API 与两套审批模型。

不推荐 Flutter/WebView+Python：nanoMuse 手机端本就是原生 Swift+iSH 沙箱，无 Flutter；Poki 为原生 SwiftUI 且重度依赖 iOS 系统能力（屏幕操作、launcher、tunnel、Live Activity、Widget）；改写等于重做两端，且 iOS 后台/截取/注入限制仍存在。

**落地顺序**：定基线（最低 iOS、Bundle ID/scheme/App Group、品牌与 AGPL 声明）→ 复用 WSL `/home/simbox/projects/nanoMuse-v15` + `archive-nanomuse-swiftbuild.sh` 作为 nanoMuse 构建基线，Poki 用现有 XcodeGen（WSL `~/projects/XcodeGen`）生成工程后同流程构建，先各自构建通再链接合并 → 先合纯 Swift 的模型抽象/审批策略/记忆目标数据层（低风险、可单测），再评估 hub 与 iSH 沙箱 → 替换所有 nanomuse 链接/中继/遥测/公告 → MockLLM 离线单测+真机全能签验证启动/扩展/Keychain/审批卡/模型请求/后台通知，保留回滚副本与日志。

## 9. 未验证项

- 本轮未重新构建 1.0.11；可构建性依据 simbox 技能文档与 1.0.15 实际构建交接记录（同工程结构、同工具链）。
- 浅克隆缺子模块与 `deps/` 原生产物、`Generated/*.swift`，直接构建前需按 4 节补齐。
- 无签名侧载对 HealthKit/HomeKit/NFC/CloudKit/App Groups 的实际可用性未实机验证；上次 FFmpeg 修复后的真机启动在交接文档中仍待确认。
- `android/BUILDING.md` 与工程文件对 iOS 最低版本表述不一致，已按 `project.pbxproj` 实际值记录。
