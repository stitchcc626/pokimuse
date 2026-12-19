# pokimuse 0.0.1-beta 实现与验证记录

## 范围

按用户 2026-12-19 的确认，采用 **poki-base**：以 Poki 原生 iOS App 为 IPA 底座，移植 nanoMuse 能力；仓库 **公开**。

## 代码改动

| 文件 | 改动 |
| --- | --- |
| `native/ios-app/Poki/Chat/OpenCodeGo.swift`（新） | OpenCode Go 预设、旧 Zen 网关识别、用量 API、5h/周/月用量 UI。 |
| `native/ios-app/Poki/Chat/ModelSettingsView.swift` | Add Provider 顶部新增 OpenCode Go 一键入口。 |
| `native/ios-app/Poki/Chat/CustomProviderViews.swift` | 编辑器支持预设；OpenCode Go 供应商详情显示用量卡。 |
| `native/ios-app/Poki/Chat/MuseGoals.swift`（新） | nanoMuse 风格目标：本地存储、进度、截止日期、编辑界面、提示词块。 |
| `native/ios-app/Poki/Chat/Harness/Harness.swift` | 将活动目标作为背景优先级注入任务提示词。 |
| `native/ios-app/Poki/Chat/PokiDetailsView.swift` | 设置页增加 Muse Goals 入口与路由。 |
| `native/ios-app/Poki/Chat/MessageScrollTarget.swift` | 修复 Swift 6.4.3 下 `split` 重载歧义（改用 `components(separatedBy:)`）。 |
| `native/ios-app/Poki/Voice/VoiceUtteranceGoal.swift`、`Shared/PokiSigningIdentity.swift` | 适配新 Bundle ID 的语音自识别与 App Group fallback。 |
| `native/ios-app/project-base.yml` | 品牌、Bundle ID、App Group、版本 0.0.1；移除 MLXSwiftLM/SwiftTransformers；移除 Codex Voice 预构建脚本。 |
| `tools/pokimuse-build/`（新） | 原创图标生成、无 Pillow 的 stdlib fallback、构建脚本、Codex Voice/Launcher C fallback、构建说明。 |
| `README.md`、`docs/merge/`、`docs/releases/0.0.1-beta.md` | 新版说明、上游分析、合并计划、品牌说明与发布说明。 |

Poki 原 README 保存在 `docs/upstream/README.poki.md`；nanoMuse 完整快照保存在 `third_party/nanoMuse/`。

## OpenCode Go 接入与实测

- 官方资料：`https://opencode.ai/zh/docs/console/go`、`/console/harnesses`、`/console/api/inference`（详见 `opencodego-analysis.md`）。
- 实测 `GET https://opencode.ai/inference/go/v1/models`：HTTP 200，38 个模型；每项包含 `api.chat-completions.base_url = https://opencode.ai/inference/go/openai/v1`、能力、上下文、价格与 Go 月额度。
- 实测 `POST https://opencode.ai/inference/go/openai/v1/chat/completions`（`deepseek-v4.1-flash`，带 `x-opencode-session`）：HTTP 200，`usage.opencode.billing_source = go`，含 `allowance`、`list_cost` 与 token 明细。
- 实测 `GET https://opencode.ai/inference/go/v1/usage`：HTTP 200，`usage.rolling / weekly / monthly` 各含 `status`、`percent`、`resetsAt`。
- 缺少 `x-opencode-session` 时 Go Chat 端点返回 400 `MissingSessionID`（分析员实测）；Poki 的 custom endpoint 路径已对 `opencode.ai` 附加该头，见 `CustomEndpointClient.swift` 与 `PiLoop.swift` 的 `openCodeSessionHeaders` 调用。
- 测试 Key 未写入仓库、脚本或日志；只在本地环境变量/命令中使用。

## 构建记录

- 工具链：WSL Ubuntu + simbox/x86sim + Xcode 27.3 SDK（xcodebuild 替身 27.0）+ Swift 6.4.3 + XcodeGen 2.49.1 + Swift Build 0.1.29。
- `PokiLauncher` 真实 Rust 库编译成功：`aarch64-apple-ios`，约 194MB（idevice revision `89702099...` + 两个上游补丁）。最终 `launcher=real`。
- Codex Voice：使用 C fallback（订阅语音后端不可用）。
- 首次编译曾失败于上游 `MessageScrollTarget.swift` 的 `split` 重载歧义，已用 `components(separatedBy:)` 修复；其余失败主要是环境/裁剪问题。
- 2026-12-19 08:00 CST 最终构建成功：`xcodebuild build` 退出码 0；构建脚本输出 `xcodebuild succeeded`；IPA 为 `dist/PokiMuse-0.0.1-beta.ipa`，73,971,810 字节，SHA-256 `79f83cff5178db7d130e273f209e947af499535669e99a3acf17e8dea393bf57`。构建日志在 WSL 仓库 `build/pokimuse-xcodebuild.log`。首次构建后修复了 `MessageScrollTarget.swift` 的 `split` 歧义，并重跑增量构建完成打包。

## IPA 校验

- `verify-ipa.sh` 输出：`IPA_VERIFY_OK`；`app=Poki.app executable=Poki`；`signature=none`；可执行文件为 `Mach-O 64-bit arm64`。
- Info.plist：`CFBundleDisplayName=PokiMuse`、`CFBundleIdentifier=io.github.stitchcc626.pokimuse`、`CFBundleShortVersionString=0.0.1`、`CFBundleVersion=1`、`MinimumOSVersion=18.0`、`UILaunchStoryboardName=LaunchScreen`。
- IPA 共 393 个条目，含 `Payload/Poki.app/PlugIns/PokiWidgets.appex` 与 `Assets.car`（新品牌图标目录）；外部版不含 Network Extension。
- 二进制字符串检查：包含 `OpenCode Go Usage`、`Muse Goals`、`opencode.ai/inference/go/openai/v1`；不包含旧 `opencode.ai/zen/go/v1`。
- 文件已复制到 `dist/PokiMuse-0.0.1-beta.ipa`、`dist/BUILD-INFO.json` 与 `C:\Users\stitch\Downloads\PokiMuse-0.0.1-beta.ipa`。`BUILD-INFO.json` 标注 `launcher=real`、`codex_voice=fallback`。

## 未验证与限制

- 尚未在物理 iPhone 上重签并启动；需用户用全能签验证，再按需排查 iOS 自动化 Banner、App Group、Keychain。
- App Intents 元数据在本机工具链被跳过（App Shortcuts 可能不注册）。
- 未包含 MLX 本地模型与 Codex 订阅语音；nanoMuse 的 Python agent、relay/hub、Web/Electron 壳和聊天渠道未并入 0.0.1-beta。
- x86sim 构建允许开发与分发测试，但不构成 Apple 官方工具链的签名/上架流程。
