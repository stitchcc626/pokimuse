# Poki 上游源码分析（pokimuse 合并底座评估）

- 分析对象：`D:\workspaces\deepseekworkspace\_pokimuse-research\poki`
- 提交：`ad04b16651b0cce10621ac7b92aae9b5c5be41e3`（浅克隆，单提交；`git rev-parse --is-shallow-repository` = true）
- 版本：`native/ios-app/VERSION` = **0.5.6**（README badge 仍写 0.5.5）；桌面 `desktop/Cargo.toml:7` = **0.2.11**；根 npm 包 `poki-mcp` = 0.1.1
- 方式：只读检查（未修改仓库任何源码）；本机 WSL simbox 环境已探测（见 §8）

---

## 1. 顶层与关键子目录结构与职责

依据 `AGENTS.md:7-20`，并逐一核对目录：

| 路径 | 职责 | 关键证据 |
| --- | --- | --- |
| `native/ios-app/` | iPhone/iPad 主 App（SwiftUI，`Poki/`）、Live Activity 组件（`PokiWidgets/`）、共享代码与本地化（`Shared/`）、本地 packet-tunnel 扩展（`PokiTunnel/`）、单元/UI 测试；Xcode 工程由 `project.yml` / `project-external.yml` + `project-base.yml` 用 XcodeGen 生成 | `project-base.yml`、`project.yml`、`project-external.yml`；`AGENTS.md:11` |
| `native/ios/` | `PokiCore`（平台无关的机内 MCP server/审批/runner 监管，SwiftPM，可在 Linux 测试）、`PokiLoopback`（本地 TCP 环回栈）、`RelayCheck` | `native/ios/PokiCore/Package.swift:1-17`；`AGENTS.md:12` |
| `native/launcher/` | `PokiLauncher`：Rust 静态库 `libpoki_launcher.a` + C 头，链接进 iOS App；负责拉起/维持 idevice 通道，依赖 `idevice`、`desktop/core` | `native/launcher/Cargo.toml:9-25`；`fetch-idevice.sh` |
| `native/codex-voice/` | Codex Voice：Rust 静态库 `libpoki_codex_voice.a`；构建脚本在线下载固定 revision 的上游 `openai/codex` 源码并打 iOS 补丁 | `native/codex-voice/build.sh:18-21,68-123`；`project-base.yml:154-157` |
| `native/bridge/` | Rust 物理设备桥 `poki-native`（idevice 协议：ax_tree/tap/type 等） | `native/NATIVE.md:1-28` |
| `native/ios-gym/`, `native/ios-runner/` | 自动化评分测试 App、旧 WebDriverAgent runner 源码（submodule `native/ios-runner/WebDriverAgent`，未初始化） | `.gitmodules:1-3`；`git submodule status` |
| `native/patches/` | 两个 idevice 补丁：`idevice-ddi-tss-transport.patch`、`idevice-xctest-run-over-rsd.patch` | 目录清单 |
| `src/`, `bin/`, `test/` | Node.js 24+ MCP 守护进程（`src/daemon.mjs`）、stdio 包装（`src/stdio.mjs`）、iPhone 安装 CLI（`bin/install-iphone.mjs`）、设备自动化工具集 | `package.json:1-36`；`AGENTS.md:15` |
| `agent/` | 终端/iMessage/Telegram 代理（Node 24+，依赖 pi SDK 与 MCP），已冻结新功能 | `agent/package.json:1-22`；`AGENTS.md:5,15` |
| `poki-cli/` | macOS 常驻守护进程 + 本地 CLI，做跨应用桌面确定性工作流（邮件→Numbers 报价单）、LAN Streamable HTTP MCP、Bonjour 配对；仅 macOS | `poki-cli/README.md:1-14`；`poki-cli/package.json` |
| `desktop/` | Poki Setup：Rust workspace `core/cli/bridge/app/src-tauri`；Windows Tauri 2 + React UI，macOS SwiftUI App；负责用 Apple ID 签名安装/续签/部署 relay | `desktop/README.md:1-62`；`desktop/Cargo.toml:1-4` |
| `deploy/` | Cloudflare Worker relay（`cf-relay/`）、代理环回模块（`proxy-modules/`）、iStoreOS 路由器、AltStore 源 | `deploy/` 目录 |
| `skills/` | 给编码智能体的安装/运维技能：`install-poki`、`poki-mcp`、`poki-standalone` | 目录清单 |
| `scripts/` | `phone.sh`（真机/模拟器构建安装）、`release/`（工具链校验、发布、AltStore 等） | `scripts/phone.sh` |
| `config/` | `release-toolchain.json`、`release-source.json` | 目录 |
| `third_party/`, `THIRD_PARTY_NOTICES.md`, `docs/third-party-dependencies.md` | 第三方许可证与依赖清单 | 目录 |
| `docs/` | 架构规范（`ios-core.md` 91KB、`tools.md` 34KB）与安装/验证/发布/本地化文档 | 目录 |
| `experiments/`, `test/` | 实验工程、根 Node 测试 | 目录 |

---

## 2. 子系统功能

### 2.1 iPhone App（`native/ios-app/`）— 核心资产
- 定位：真机上的 iPhone agent；读屏、点击、输入、滚动、跨 App（含 iPhone Duo 分屏）、Siri/快捷指令、Live Activity 审批、语音对话、内置浏览器、Screen History、保存技能等。`README.md:31-49`；`native/ios-app/README.md:3-22`
- 自动化三条路径：进程内 XCTest（`Poki/Native/InProcess.m` + `Runtime/InProcessWDA.swift`，默认 iOS 18-26）、Native services（iOS 27+ 默认，走配对后的 accessibility/screenshot/HID 服务）、旧 Runner（WDA 第二 bundle，默认关）。`native/ios-app/README.md:8-22`
- 主要源码模块（`native/ios-app/Poki/`）：`App`（入口/状态/设置）、`Setup`、`Loopback`、`Activity`、`Connect`、`Runtime`（PokiCore glue、后台保活 location/audio）、`Voice`（OpenAI Realtime over WebRTC）、`Chat`（模型账户、pi 代理循环、自定义 provider、结果卡）、`History`、`Connectors`、`Browser`、`Sessions`、`Signing`（应用内自签）、`Debug`、`Bear`（品牌熊动效）。
- 目标：`Poki`（应用）、`PokiWidgets`（widgetkit 扩展）、`PokiTunnel`（仅 local 版，packet-tunnel-provider）、`PokiTests`、`PokiUITests`。`project-base.yml:181-232`；`project.yml:3-35`
- 界面语言：英/简中/繁中（`project-base.yml:68`；`docs/ios-localization.md`）。

### 2.2 桌面（`desktop/`）
- Poki Setup：USB 查找/配对 iPhone、AMFI 开 Developer Mode、Apple GSA 登录（2FA）、开发者门户注册设备/App ID/描述文件、重签 external 版 Poki、安装、7 天免费签名续签、部署 Cloudflare relay、连接器 OAuth、调试。`desktop/README.md:12-33`
- 仅 macOS/Windows 桌面；Rust 核心 + Tauri/React（Win）+ SwiftUI（Mac）。`desktop/Cargo.toml`；`AGENTS.md:17`

### 2.3 Agent（`agent/`）
- 终端 CLI（`bin/poki` → `agent/cli.mjs`）、iMessage（经 BlueBubbles，`agent/imessage.mjs`）、Telegram（`agent/telegram.mjs`）；pi 代理循环 + MCP 设备控制，任务记录/学习路由在 `agent/.runtime`，超时策略（步骤 60s、验证 45s）。`agent/README.md:1-200`
- 模型仅 OpenAI/ChatGPT（`POKI_AGENT_AUTH=chatgpt|api-key`，默认 `gpt-6.1-terra`），`agent/README.md:25-56`。

### 2.4 MCP daemon / install CLI（`src/`、`bin/`）
- `npm start` 启动 localhost:47825 的 HTTP bridge，token 写 `~/Library/Application Support/PokiMCP/mcp.json`；`src/stdio.mjs` 给 MCP 客户端用；工具覆盖截图/元素树/点击/输入/录屏/模拟器/真机，支持 `POKI_MCP_*` 环境变量。`docs/configuration.md:3-29`；`docs/install.md:26-48`
- 明确要求 macOS + 完整 Xcode（`bin/setup:4-6,18-26`），Linux/WSL 跑不了完整安装脚本。

### 2.5 Poki CLI（`poki-cli/`）
- macOS 专用：Unix socket daemon、Streamable HTTP MCP（Bearer + 一次性配对码）、Bonjour、依赖本机已安装的 `~/Applications/pi-computer-use.app`、以邮件/报价单为演示工作流。`poki-cli/README.md:5-14`

### 2.6 Gateway / Relay（`deploy/`）
- `deploy/cf-relay/`：自托管 Cloudflare Worker relay（`wrangler.toml`、`src/index.js`），Poki 无默认 relay，需用户自部署并在 Connect 填地址。`native/ios-app/README.md:50`；`deploy/cf-relay/`
- `deploy/proxy-modules/`：代理环回模块；`deploy/istoreos/`：路由器 Docker 运行 agent/Telegram；`deploy/altstore/`：AltStore 源示例。

---

## 3. 依赖

### 3.1 运行时/构建工具
- **Node.js ≥ 24 + npm**：根 `package.json:6-8`；`agent/package.json:6-8`；`poki-cli/package.json:7-9`。
- **Swift 5.x / SwiftPM**（`project-base.yml:36`）、**XcodeGen**（`AGENTS.md:30-33`）、**Xcode 27.x**：发布钉死 **Xcode 27.2 (27B52) + iphoneos27.2 (24B8118)**（`config/release-toolchain.json:4-34`）；iPhone Duo 要求 ≥ iOS 27.1 SDK（`native/ios-app/README.md:66-77`）；Siri tools 需 27.3+ SDK，否则关闭该 flag（`.github/actions/build-ipa/action.yml:61-63,104-114`）。
- **Rust（2024 edition）+ rustup 目标 `aarch64-apple-ios`**（模拟器再加 `aarch64-apple-ios-sim`）：`AGENTS.md:60-66`；`ios-app.yml:190-199`。
- **macOS 专用脚本运行时**：`make-assets.sh` 调用 macOS Swift 脚本（CoreGraphics/ImageIO/CoreText）与 `sips`、`shasum`（`native/ios-app/scripts/make-assets.sh:15-18,31,109-114`）；`bin/setup` 检查 Darwin + git/python3/xcrun/xcodebuild/node/npm/cargo/rustc/ffmpeg/ffprobe（`bin/setup:4-26`）。
- **git submodule**：`native/ios-runner/WebDriverAgent` → appium/WebDriverAgent（未初始化，仅旧 Runner 用）。`.gitmodules`。
- 根 `npm ci` 依赖：`@modelcontextprotocol/{client,node,server}`、`acorn`、`sharp`（预编译 libvips 说明见 `third_party/NOTICE.sharp-libvips.md`）、`zod`。`package.json:15-22`

### 3.2 iOS App 依赖（SwiftPM，`project-base.yml:8-28,137-153`）
- 本地：`PokiCore`、`PokiLoopback`（`../ios/...`）。
- 远程：
  - `WebRTC` `https://github.com/stasel/WebRTC.git` exact `155.0.0`（**预编译 xcframework**，BSD-3，用于 Realtime 语音）。
  - `PiSwift` `https://github.com/xibbon/PiSwift.git` revision `13f157d78ec2eb1ed95d5623518ec92f8aaf7ef0`（v1.6.0；MIT；提供 PiSwiftAgent/PiSwiftAI/PiSwiftMCP，模型目录、provider 适配、ChatGPT 登录、MCP client）。其传递依赖见 `Package.resolved`：SwiftAnthropic、OpenAI(MacPaw)、swift-nio、swift-certificates、swift-crypto、swift-syntax、yyjson 等 30+。
  - `MLXSwiftLM` `https://github.com/ml-explore/mlx-swift-lm.git` minor 3.32.3（MIT；本地端侧模型/技能判定/Screen History 摘要；含 `mlx-swift`，需要 Metal/Metal 着色器编译）。
  - `SwiftTransformers` `https://github.com/huggingface/swift-transformers.git` ≥1.3.0（Apache-2.0；Tokenizers）。
- 本地二进制/构建产物（非 submodule）：
  - `libpoki_launcher.a`（native/launcher，C ABI，需先构建并按路径链接，`project-base.yml:167-178`）。
  - `libpoki_codex_voice.a`（native/codex-voice，Xcode preBuildScript 自动调用 `build.sh build aarch64-apple-ios` 生成到 `build/codex-voice/...`；依赖在线拉取上游 codex-rs，`native/codex-voice/build.sh:68-123`）。
  - `idevice` Rust crate：launcher 走 `../../.deps/idevice-launcher`（`fetch-idevice.sh` 拉 `jkcoxson/idevice` 固定 rev `89702099...` 并应用 `native/patches/*.patch`）；`bin/setup` 另建 `.deps/idevice` 并编译 `idevice-tools`/`idevice_id`。
- 系统框架/私有能力：Security、SystemConfiguration；运行期加载 Xcode developer disk image 里的 XCTest/Developer 私有库（`project-base.yml:171-178`）；`Poki/Native` 有 ObjC 文件 `InProcess.h/.m`（225KB）、`RecoveredNative.m`、`DuoDisplayMatch.h`。

### 3.3 外部服务
- 模型服务：OpenAI（ChatGPT 登录/API/Realtime）、Anthropic、Gemini、DeepSeek、OpenRouter、OpenCode Go、任意 OpenAI-compatible 服务。
- Apple：GSA 登录、开发者门户、设备签名/描述文件（desktop 安装链）；App 内自签（Signing）。
- Cloudflare Workers（relay，自部署）；BlueBubbles（iMessage）；Telegram Bot API；GitHub Releases/R2 更新目录（`config/release-source.json`）。
- 语音：OpenAI Live API `gpt-live-1.1` over WebRTC（`native/ios-app/README.md:169-174`），以及 Mac voice bridge（`bin/voice-bridge.mjs`）。

---

## 4. 构建、测试、打包、运行

### 4.1 iOS IPA 构建链（核心）
官方式（`.github/workflows/ios-ipa.yml` → `.github/actions/build-ipa/action.yml`）：
1. 选择/校验固定 Xcode+SDK（`scripts/release/release-toolchain.py`），检查 Metal Toolchain、SDK ≥27.1。
2. 构建 PokiLauncher：`native/launcher/fetch-idevice.sh` → `rustup target add aarch64-apple-ios` → `cargo build --release --locked --target aarch64-apple-ios --manifest-path native/launcher/Cargo.toml`（`action.yml:150-159`）。
3. 构建 Codex Voice：`native/codex-voice/build.sh build aarch64-apple-ios`（在线下载 codex tarball 并打补丁）（`action.yml:161-172`）。
4. 资源与工程：`native/ios-app/scripts/make-assets.sh` → `xcodegen generate --spec native/ios-app/project.yml` 与 `project-external.yml`（`action.yml:174-180`）。
5. 编译打包：`xcodebuild build -project native/ios-app/Poki[External].xcodeproj -scheme Poki -configuration Release -destination generic/platform=iOS -derivedDataPath build/app-<edition> CODE_SIGNING_ALLOWED=NO CODE_SIGN_IDENTITY="" CODE_SIGNING_REQUIRED=NO ARCHS=arm64 MARKETING_VERSION=… CURRENT_PROJECT_VERSION=… POKI_SIRI_TOOLS_FLAG=…`（`action.yml:195-206`）。
6. `native/ios-app/scripts/package-app.sh` 校验版本并把 `Poki.app` 放入 `Payload/` 压成 `Poki-unsigned.ipa` / `Poki-external-unsigned.ipa`（不签名）；可选 `--verify-release-toolchain`（`package-app.sh:46-88`）。
7. `export-signing.py` 从构建产物读取实际 App Group 导出 entitlements；`SHA256SUMS`（`action.yml:214-220`）。

关键参数：
- **Bundle ID**：默认 `nz.zheha.poki`，App Group `group.nz.zheha.poki`（`project-base.yml:4,31-32`）；子 target 为 `$(POKI_BUNDLE_ID).widgets` / `$(POKI_BUNDLE_ID).tunnel`（`project-base.yml:232`、`project.yml:34`）。签名时可通过 `POKI_BUNDLE_ID`/`POKI_APP_GROUP` 覆盖（`scripts/phone.sh:39`）；Setup 签名器会改写 `nz.zheha.poki` 前缀（`project-base.yml:91-92`）。
- **最低 iOS**：**18.0**（`project-base.yml:5-6`，`config/release-toolchain.json:18-20`）；PokiCore 包 platforms 写 iOS 17/macOS 14（`PokiCore/Package.swift:8`）。
- **签名要求**：CI 产出无签名 IPA；真机需用户自己的 Apple ID/团队签名。免费 Personal Team 只能走 external 版（无 Network Extension）；内置连接（`Poki.xcodeproj`）的 tunnel 扩展需要带 `packet-tunnel-provider` 权限的 profile（`docs/install-from-source-agent-prompt.md:28-42`）。entitlements：App Group，local 版另加 networkextension（`project.yml:7-12`、`project-base.yml:133-136`）。
- **有无预编译依赖/本地脚本**：WebRTC 为远程预编译 xcframework；launcher/codex-voice 是本地 Rust 构建脚本；`make-assets.sh`/`fetch-idevice.sh`/`bin/setup`/`build-native` 是本地依赖脚本；codex 源码和 idevice 源码在构建时联网拉取。

### 4.2 其它构建/测试命令（`AGENTS.md:22-89`）
- `npm ci`；`npm test`（根 Node 测试，Node 24+）；`npm test --prefix agent`；`npm run build:native`（需 `.deps/idevice`）。
- `swift test --package-path native/ios/PokiCore`、`PokiLoopback`；`cargo test --manifest-path native/bridge/Cargo.toml`。
- iOS：`make-assets.sh` + `xcodegen` + `xcodebuild build -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO ARCHS=arm64`；iOS 模拟器 UITest 用 `native/ios-app/scripts/app-tests.sh <UDID>`；完整构建安装用 `scripts/phone.sh device <UDID> <TEAM_ID> <BUNDLE_ID> <APP_GROUP> [--built-in]`。
- desktop：`POKI_SETUP_FILE_SECRETS=1 cargo test -p poki-setup-core -p poki-setup-cli --manifest-path desktop/Cargo.toml`；`swift test --package-path desktop/mac`；`npm --prefix desktop/app run build`；`npm --prefix deploy/cf-relay test`。
- 发布：`native/ios-app/scripts/cut-release.sh alpha|pre-alpha`（推 tag 触发 `.github/workflows/channel-release.yml`）；Alpha/Beta/Stable 发布需仓库 owner 批准（`AGENTS.md:106`）。

---

## 5. 模型接入方式与 OpenCode Go

- **App 内的模型接入**（`native/ios-app/Poki/Chat/`）：
  - `ModelProvider` 枚举：`anthropic, openai, chatgpt, deepseek, gemini, openrouter, custom`（`ModelKeys.swift:6-8`）；`piProvider` 映射为 pi 的 provider id（`ModelKeys.swift:47-59`）；真正的请求由 PiSwift 的 `PiLoop`（`Chat/PiLoop.swift`）发起，使用 `Agent` + `streamSimple`，支持 Responses/Chat Completions、推理等级、图像输入、工具调用。
  - 自定义服务（`CustomProviders.swift:8-81`）：每个 provider 可有多个 endpoint（按顺序故障转移）、`Automatic/Responses/ChatCompletions` API 风格、手填模型、推理开关、Live Voice 开关。UI 位于 `CustomProviderViews.swift` / `ModelSettingsView.swift`。
  - **配置存储**：provider 列表/端点/模型存 `UserDefaults`，key = `"custom.providers"`（JSON），选中项在 `chat.provider`、`chat.model.<provider>`、`chat.customProvider`（`CustomProviders.swift:86-126`；`ModelKeys.swift:500-535`）；API Key 存 **iOS Keychain**，service `nz.zheha.poki`，account `model-key.<provider>` 或 `model-key.custom.<uuid>`（`ModelKeys.swift:330-368`；`CustomProviders.swift:219-239`）。ChatGPT 登录凭据由 CodexAccount 管（`ModelKeys.swift:237`）。
  - **OpenCode Go 现状（重要）**：README/指南/本地化字符串均宣称支持 OpenCode Go（`README.md:62,82`；`docs/iphone-guide.zh-CN.md:17`；`Shared/Localizable.xcstrings:28427,41525`；贡献者记录称 #68 加入独立 Keychain 凭据，`scripts/contributors.curated.json:333-340`），但**当前 main 的 `ModelProvider` 枚举没有 opencode 分支**。仓库内实际实现是：
    - 通过 Custom Endpoint 配 OpenAI 兼容地址 `https://opencode.ai/inference/go/openai/v1`（测试中用作 customURL，`PokiTests/ConnectionCheckTests.swift:155-156`），模型如 `deepseek-v4-pro`；
    - 路由请求头：仅对 `https://opencode.ai` 或 `*.opencode.ai` 发送 `x-opencode-session: <会话ID>` 与 `x-opencode-client: Poki`（`CustomEndpointClient.swift:105-121`；由 PiSwift 的 `openCodeSessionHeaders` 统一处理，`PiLoop.swift:551-559`、`ConnectionCheck.swift:75-77`）；
    - 单测里出现 pi provider 字符串 `"opencode-go"`（`PokiTests/ModelSessionMetadataTests.swift:171,189`），说明 PiSwift catalog 可能内置该 provider，但 App 的账户 UI/枚举在本快照未接独立账户。**合并时如果目标是 OpenCode Go，需自行新增 provider 枚举/Keychain/模型列表/连接测试，或作为 Custom Endpoint 预设。**
- **Agent / MCP daemon**：仅 OpenAI（ChatGPT 或 `OPENAI_API_KEY` + 可选 `OPENAI_BASE_URL`），`agent/README.md:25-56`。
- **自定义 endpoint 的模型发现**：`ModelCatalog.refresh` 用 key 拉 provider 模型列表（`ModelCatalog.swift:118-190`）。

---

## 6. 许可证与品牌/第三方限制

- **代码许可**：根 `LICENSE` = **AGPL-3.0-only**（`package.json:23`、`README.md:18`、`AGENTS.md`）。若分发修改版/网络服务，需履行 AGPL 源码提供等义务（保留版权与许可声明）。
- **品牌例外（`BRAND.md`）**：
  - Poki 熊角色/插画/3D 模型/渲染动画（`native/ios-app/Poki/Bear/`、`ActivityBears/`、`LaunchBear.png`、`PokiFace.png`）、App 图标、官网宣传图/动图**不受 AGPL 授权**，版权归 Joseph Zhou。
  - 不询问可做：自用构建、fork 并提 PR、原样分享、评测截图/视频、如实声明"based on Poki"。
  - 需书面许可：在自有 App/网站/产品/周边使用熊/图标等品牌资产、创作衍生熊形象、以暗示官方身份的方式使用 Poki 名称。
  - **发布 fork 要求**（`BRAND.md:51-57`）：替换熊/图标/品牌资产；改名；使用自己的 Bundle ID / App ID；保留 AGPL 版权与许可声明。→ 合成 pokimuse 必须换品牌素材与 bundle id（`nz.zheha.poki` 不能沿用）。
- **第三方**：`THIRD_PARTY_NOTICES.md`、`docs/third-party-dependencies.md`、`third_party/`（含 sharp/libvips、pi-computer-use、PiSwift、MLX、WebRTC、Allo/Geist 字体、各模型 provider logo 等）。他人 App 图标（`Poki/AppIcons`、`ProxyIcons`）、AI provider logo（`ProviderIcons`）、字体均属各自所有者；vendor 目录 `poki-cli/vendor/pi-computer-use` 为 MIT。
- 文档免责声明：Poki 与 Apple 无关，iPhone/iMessage 为 Apple 商标（`docs/verification.md:55-61`）。

---

## 7. 对合成 pokimuse 的建议（底座模块/可删减/冲突）

### 7.1 最有价值、建议作为底座的模块
1. **`native/ios-app/`（App 源码 + XcodeGen 工程定义）**：完整 iOS agent 产品壳（聊天/语音/权限审批/Live Activity/设置/连接器/内置浏览器/本地化）。合并底座首选。
2. **`native/ios/PokiCore` + `native/ios/PokiLoopback` + `PokiTunnel`**：机内 MCP server、审批/工具逻辑、本地环回，平台无关部分可在 Linux 测试（`PokiCore/Package.swift:1-3`）。
3. **PiSwift 接入层（`Chat/PiLoop.swift`、`ModelKeys.swift`、`CustomProviders.swift`、`ModelCatalog.swift`、`ConnectionCheck.swift`）**：多 provider + 自定义 OpenAI 兼容端点 + Keychain 存储，可直接扩成 OpenCode Go 账户。
4. **`native/launcher`（Rust + idevice）与 `native/codex-voice`**：若保留"无电脑可用/应用内自签/Codex 语音"能力则需要；否则属重依赖。
5. **`deploy/cf-relay`**：可选远程接入（自部署 Cloudflare Worker）。
6. **`skills/install-poki`、`scripts/phone.sh`、`project*.yml`**：真机构建安装与 XcodeGen 工程定义。

### 7.2 可删减（对 iOS 产品非必需）
- `desktop/`、`poki-cli/`、`agent/`、`src/`、`bin/`、`test/`（macOS MCP daemon/桌面 CLI/终端 agent；PokiCore/PiSwift 已有 App 内实现）——除非要保留 Poki Setup 的免 Xcode 签名安装链（那是独立的 Windows/macOS 工程）。
- `native/bridge/`、`native/ios-runner/`（WDA 旧路径、submodule）、`native/ios-gym/`、`experiments/`。
- App 内可选功能模块：WebRTC 语音（`Voice/`，WebRTC 155 预编译包很大）、MLX 本地模型（`Settings/LocalModels.swift`、MLXSwiftLM/SwiftTransformers 依赖）、Codex Voice、`Bear/` 品牌动效（必须换）、Screen History/Connectors/结果卡等按需求保留。
- `docs/` 内多语言 README/指南、`experiments/`、历史研究文档可精简。

### 7.3 潜在冲突/坑
- **AGPL 传染性**：合成 pokimuse 若分发/联网服务，需按 AGPL 开源并保留声明；若闭源发布则与上游不兼容。
- **品牌资产**：必须替换 `Poki/Bear/`、`ActivityBears/`、`LaunchArt/`、`AppIcon`、provider/图示之外的品牌图，并改显示名；否则违反 `BRAND.md`。
- **包名/标识符**：`nz.zheha.poki`、`group.nz.zheha.poki`、`poki` URL scheme、`_poki._tcp`、`_poki-cli._tcp`、BFForward 等需成体系替换；Setup 签名器硬编码前缀改写逻辑（`project-base.yml:91-92`）。
- **模型账号**：OpenCode Go 独立账户在当前 main 未落地，需自建；PiSwift 固定 revision 的 provider catalog/headers 行为紧密耦合，升级需回归。
- **苹果私有接口**：进程内 XCTest / Native services / developer disk image 私有库随 iOS 版本变化（`docs/verification.md:48-51`）；iOS 18-26 与 iOS 27 自动化路径不同。
- **构建工具链**：项目强依赖 Xcode 27.1+（Duo）、iOS 27.3 SDK 才能开 Siri tools；`make-assets.sh` 是 macOS 专属 Swift/CoreGraphics 脚本；codex-voice 构建时联网拉取上游 codex；idevice 固定 commit + 补丁。
- **平台限制**：MCP daemon、Poki Setup、poki-cli 均 macOS/Windows 专属，不要指望在 WSL 直接跑。

---

## 8. 本机 WSL simbox 工具链可构建性评估

本机实测（只读探测，命令：`wsl.exe -d Ubuntu-22.04 -u simbox -- bash -lc '…'`）：
- WSL Ubuntu 24.04.5，磁盘 871G 可用；网络可访问 github.com（HTTP 200）。
- PATH 补全后：`xcodebuild -version` → **Xcode 27.0 (27A266a)**（x86sim 替身）；`xcodebuild -showsdks` 有 **iOS 27.3 / iphoneos27.3**；`xcrun --sdk iphoneos --show-sdk-version` → **27.3**；Swift **6.4.3**；Swift Build（sweetpad 0.1.29）已装；`actool` 存在；Rust `aarch64-apple-ios` 已装（**无** `aarch64-apple-ios-sim`）；**无 `xcodegen`**、**无 `metal` 编译器**。
- 未安装的：xcodegen、Metal 工具链；非登录 shell 默认 PATH 不含 swift/xcodebuild（需显式 export，与技能文档一致）。

结论：**不能"零改动"直接构建，但经过裁剪/替代后可以产出 arm64 无签名 IPA**。逐项：
1. ✅ Xcode 替身 + Swift Build 引擎 + iOS 27.3 SDK 满足 ≥27.1 与 27.3；可 `CODE_SIGNING_ALLOWED=NO` 出无签名包（external 版不需 Network Extension）。跳过 `--verify-release-toolchain`（本机是 27.3 而非钉死的 27.2）。
2. ❌ **资源脚本**：`make-assets.sh` 依赖 macOS 的 `swift` CoreGraphics/ImageIO/CoreText 与 `sips`，WSL 无法执行。需在别处生成 `Assets.xcassets`、storyboard、LaunchImages（可用 Pillow/Python 改写脚本）或直接复用已生成产物。
3. ❌ **产物/工程准备**：无 `xcodegen`，需先安装（Go/brew 不可用时可下载 xcodegen Linux 二进制，未验证）或用其它方式生成 `Poki.xcodeproj`。
4. ⚠️ **MLXSwiftLM/SwiftTransformers**：MLX 需要 Metal 着色器编译（`metal`/`metallib`），WSL 无 Metal 工具链，**大概率编不过**；需删除本地模型相关源码/依赖，或保留但接受失败。WebRTC 为预编译 xcframework，下载后可链接（体积大）。
5. ⚠️ **PokiLauncher**：需 `fetch-idevice.sh` + `cargo build --target aarch64-apple-ios`，涉及 aws-lc 交叉编译，需 ios-shim 的 clang 与 SDK；工作量大但理论可行（仅 device 目标已装）。
6. ⚠️ **Codex Voice**：`build.sh` 会从 codeload.github.com 下载 codex 源码并编译整个 codex-rs 到 aarch64-apple-ios，内存/时间/成功率风险高；若不需要该语音后端应删除 preBuildScript 与链接 `-lpoki_codex_voice`。
7. ⚠️ **ObjC 私有桥接**：`InProcess.m`（225KB）等需用 ios-shim clang 编译，可能触发私有头/符号问题；需实测。
8. ✅ 不涉及签名的 external 版：不需要 Apple 账号；产出后交全能签/AltStore 重签（项目自身也如此分发）。

**建议路径**：复制源码到 WSL ext4 → 删除/替换品牌资源并用 Python 生成 assets（或预先复制生成的 xcassets）→ 安装 xcodegen 生成 `PokiExternal.xcodeproj` → 移除非必需重依赖（MLX、WebRTC、Codex Voice、launcher 视功能取舍）→ 先跑 `xcodebuild` 验证能否过 SPM 解析与 Swift 编译，再逐步补回原生库。

---

## 9. 关键证据速查（文件:行）
- 仓库布局与冻结策略：`AGENTS.md:5-20`
- iOS 目标/依赖/Bundle/最低版本：`native/ios-app/project-base.yml:4-6,8-28,31-36,137-180`
- external 版：`native/ios-app/project-external.yml:1-3`；local tunnel：`native/ios-app/project.yml:3-35`
- IPA 构建链：`.github/actions/build-ipa/action.yml:150-232`；`.github/workflows/ios-ipa.yml:18-53`
- 打包/版本校验：`native/ios-app/scripts/package-app.sh:46-88`
- 工具链钉死：`config/release-toolchain.json:1-35`
- 模型 provider/Keychain：`native/ios-app/Poki/Chat/ModelKeys.swift:6-59,327-369,500-535`
- 自定义模型/OpenCode 头：`native/ios-app/Poki/Chat/CustomProviders.swift:45-126,219-239`；`CustomEndpointClient.swift:105-121`
- 许可证/品牌：`LICENSE`、`BRAND.md:1-62`、`THIRD_PARTY_NOTICES.md`
- 桌面安装链：`desktop/README.md:12-62`；`desktop/Cargo.toml:1-4,7`
- 本机工具链探测输出：见本次会话 WSL 探测（Xcode 27.0/27A266a、iOS 27.3、Swift 6.4.3、无 xcodegen/metal、Rust 仅 aarch64-apple-ios）。

## 10. 未完全查证/说明
- 浅克隆仅 1 个提交，无法看 OpenCode Go 引入/移除历史（PR #68 未包含在历史中）；其是否在 PiSwift 包内提供完整账户能力需在 Xcode 中解析 SPM 后确认。
- 未实际执行构建（任务为只读研究；WSL 无源码拷贝、未安装任何工具）。构建可行性为基于工具链现状与工程依赖的评估。
- `UserDefaults` 具体 suite（App Group vs standard）由 `PokiStorage` 封装，未逐行核对其初始化位置；Keychain service 明确为 `nz.zheha.poki`（可被测试/签名覆盖）。
