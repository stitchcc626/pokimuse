# pokimuse 合并计划（0.0.1-beta）

> 状态：已执行。用户确认范围为 **poki-base**（Poki 原生 App 作底座，移植 nanoMuse 能力）且仓库公开。

## 1. 上游与血缘

| 上游 | 采集提交 | 角色 |
| --- | --- | --- |
| `JosssphZhou/poki` | `ad04b16651b0cce10621ac7b92aae9b5c5be41e3`（Poki App 0.5.6） | 主 App、PokiCore、PokiLauncher、审批、记忆/例程、模型循环 |
| `nano-muse/nanoMuse` | `85b5b789224bc308ec37446fdecffdcc2afab07e`（1.0.11 Lantern） | 完整快照置于 `third_party/nanoMuse/`；产品概念与源码参考 |

两份上游的详细结构、功能、依赖与构建调查见同目录的 `poki-analysis.md`、`nanomuse-analysis.md`；OpenCode Go 的官方文档核对与实测见 `opencodego-analysis.md`。

## 2. 取舍结论

- **底座**：Poki 的 `native/ios-app` SwiftUI 工程（iOS 18+）。保留真实 iPhone 操作、自动化审批、Live Activity、PokiCore、PokiLauncher。
- **品牌**：显示名 `PokiMuse`，Bundle ID `io.github.stitchcc626.pokimuse`，App Group `group.io.github.stitchcc626.pokimuse`，版本 `0.0.1`（build 1，beta 渠道）。图标与启动图由 `tools/pokimuse-build/make-assets-linux.py` 新绘，不复用 Poki 熊素材。
- **OpenCode Go 一等支持**：`Add Provider` 顶部新增一键 `OpenCode Go` 条目，预设官方当前网关 `https://opencode.ai/inference/go/openai/v1`、Chat Completions 风格与默认模型 `deepseek-v4.1-flash`；保存 Key 后，供应商详情页显示 5 小时 / 每周 / 每月三档用量与重置时间。请求继续使用 Poki 既有的 `x-opencode-session` 稳定会话头和 OpenCode 专属客户端标识。
- **移植 nanoMuse 能力**：保留 Poki 已有 Memory / 例程 / 审批；新增 **Muse Goals**（目标标题、说明、进度、完成状态、截止日期），本地保存并作为背景优先级注入每个任务提示词，但不擅自触发任务。nanoMuse 的 Python agent、relay/hub、Web/Electron 壳、飞书/钉钉/微信渠道不并入 0.0.1-beta，保留在 `third_party/nanoMuse/` 待后续按需吸收。
- **构建裁剪**：移除 MLXSwiftLM / SwiftTransformers 包依赖。`BacktapeModel` 源码已有 `#if canImport(MLXLLM)` 保护，缺少模块时自动降级为不可用，不影响聊天与手机操作。Codex Voice 改为可替换的 C 库：本机构建用 `tools/pokimuse-build/stubs/poki_codex_voice_stub.c`，不需要使用订阅语音；正式 macOS 构建可恢复上游 Rust 库。
- **仓库形态**：根目录 = Poki 主干（便于沿用 XcodeGen、CI 与构建脚本），`third_party/nanoMuse/` = 完整 nanoMuse 上游快照。

## 3. 构建与交付路径

1. 生成新品牌资源：`python tools/pokimuse-build/make-assets-linux.py`（Windows/Linux + Pillow）。
2. WSL simbox 环境生成外部版工程：`xcodegen generate --spec native/ios-app/project-external.yml`（无 Network Extension，适合免费 Apple ID / 全能签重签）。
3. 准备本机静态库：优先构建真实 `native/launcher`（`fetch-idevice.sh` + cargo `aarch64-apple-ios`），或用 `tools/pokimuse-build/stubs/` 的 fallback；Codex Voice 使用 fallback。
4. `xcodebuild build`（Release、`generic/platform=iOS`、arm64、关闭签名、Swift Build 引擎、jobs 6）。
5. 打包 `PokiMuse-0.0.1-beta.ipa`，以 `simbox-ios-build` 的 `verify-ipa.sh` 校验 arm64、无签名、Info.plist、版本号与扩展。

## 4. 验收与限制

- 验收：仓库公开且默认分支为 `pokimuse`；包含计划、上游分析与实测记录；OpenCode Go 模型列表/Chat/usage 用测试 Key 实测通过；IPA 产出并校验。
- 已知限制：本机没有可用的真机重签环境与 Apple 开发者账号，**真机启动与自动化 Banner 未验证**；无 MLX 本地模型与 Codex 订阅语音；若采用 fallback launcher 则自动化/自签能力不可用，需在最终交付说明中如实标注。
