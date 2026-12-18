# PokiMuse

**PokiMuse 0.0.1-beta** 是一个独立、开源的 iPhone 个人 Agent 实验版：以 [Poki](https://github.com/JosssphZhou/poki) 的原生 iPhone 操作能力为底座，吸收 [nanoMuse](https://github.com/nano-muse/nanoMuse) 的记忆/目标/例程理念，并把 **OpenCode Go** 做成开箱可用的一等模型账户。

> 本项目与 Apple、Poki 上游作者、nanoMuse 上游作者均无隶属或背书关系。Poki 的熊形品牌素材不包含在本项目的品牌资源中；PokiMuse 使用自行生成的新图标与启动图。

## 0.0.1-beta 包含什么

- **Poki 原生 iPhone Agent 主干**：真实屏幕读取与点击输入链路、自动化审批、Live Activity、聊天/声音/连接器、记忆 **Memory**、例程、PokiCore 与 PokiLauncher 均保留。
- **OpenCode Go 一等支持（新增）**：`Add Provider` 顶部出现 `OpenCode Go` 一键预设，自动填入当前官方网关、Chat Completions 风格和默认模型 `deepseek-v4.1-flash`。保存 API Key 后，供应商详情页显示 5 小时 / 每周 / 每月三档用量与重置时间。
- **Muse Goals（移植自 nanoMuse 理念）**：在 `Settings → Muse Goals` 管理目标标题、说明、进度、截止日期和完成状态。活动目标保存在本机，并作为背景优先级注入每个任务提示词；它们不会自行发起任务。
- **新的品牌与构建适配**：显示名 `PokiMuse`、Bundle ID `io.github.stitchcc626.pokimuse`、版本 `0.0.1`（build 1），含 Linux/WSL 可复现构建脚本。

完整取舍与调查材料见 [docs/merge/MERGE_PLAN.md](docs/merge/MERGE_PLAN.md)、[poki-analysis.md](docs/merge/poki-analysis.md)、[nanomuse-analysis.md](docs/merge/nanomuse-analysis.md)、[opencodego-analysis.md](docs/merge/opencodego-analysis.md)。

## 安装 0.0.1-beta IPA

1. 从 `dist/PokiMuse-0.0.1-beta.ipa` 取得安装包（arm64、无签名）。
2. 在 iPhone 上用「全能签」或其他自签工具重签并安装。外部版（External）不使用 Network Extension，适合免费 Apple ID；自动化仍需要按 Poki 上游要求开启 Developer Mode、Automation Mode，并配置指向 `10.7.0.1` 的外部连接（例如 LocalDevVPN）。
3. 首次打开后按应用内 Setup 完成模型账户与权限设置。

**兼容性**：iOS 18 或更高；IPA 为 `PokiMuse.app`，主二进制名仍是 `Poki`（沿用上游 target 名）。App Intents 元数据在本机工具链上被跳过，App Shortcuts 可能不注册，但不影响启动、聊天与已有界面。

## 配置 OpenCode Go

1. 在 [OpenCode Console](https://opencode.ai/console) 订阅 Go / Go Plus / Go Teams，或在控制台创建能调用 Go 模型的 API Key。
2. 打开 `Settings → Models → Add Provider → OpenCode Go`。预设已经填好：
   - Base URL：`https://opencode.ai/inference/go/openai/v1`
   - API：Chat Completions
   - 默认模型：`deepseek-v4.1-flash`
3. 粘贴以 `oc_sk_` 开头的 API Key 并保存。应用会测试连接并读取该 Key 可见的模型列表；按需在 `In Use` 里选择 Chat/Voice/Decisions/Senses 使用的模型。
4. 进入该供应商详情页查看 **OpenCode Go Usage**：5 小时、每周、每月三档用量和重置时间，可手动刷新。

说明：OpenCode 官方要求客户端发送稳定的 `x-opencode-session`。Poki 的 custom endpoint 代码已对 `opencode.ai` 主机自动附加该会话头与客户端标识，本次合并沿用。API Key 仍只保存在本机 Keychain。

## 从源码构建（WSL / Linux + simbox 无 Xcode 工具链）

本机已验证路径为 WSL Ubuntu + simbox/x86sim + 完整 Darwin SDK + Swift Build。仓库提供：

- `tools/pokimuse-build/make-assets-linux.py`：生成新品牌 AppIcon、AccentColor、PokiIcon、最小 LaunchScreen（用 Pillow 绘制，不依赖 macOS CoreGraphics）。
- `tools/pokimuse-build/stubs/`：Codex Voice 的可链接 fallback；未构建真实 PokiLauncher 时也可用 launcher fallback。
- `tools/pokimuse-build/build-ipa.sh`：生成工程、准备静态库、`xcodebuild`、打包并输出到 `dist/`。

```bash
# 在 WSL 的仓库根目录
bash tools/pokimuse-build/build-ipa.sh
```

默认使用 `project-external.yml`（无 Network Extension）。若本机已按上游方式构建真实的 `native/launcher/target/aarch64-apple-ios/release/libpoki_launcher.a`，脚本会优先使用它；否则编译 fallback 并在输出中标注。详细环境要求与手工步骤见 [tools/pokimuse-build/README.md](tools/pokimuse-build/README.md)。

## 仓库布局

| 路径 | 内容 |
| --- | --- |
| `native/ios-app/` | PokiMuse 的 SwiftUI iOS 工程（Poki 上游主干 + 本次合并修改） |
| `native/ios/` | PokiCore、PokiLoopback、RelayCheck |
| `native/launcher/` | PokiLauncher Rust 静态库源码 |
| `native/codex-voice/` | 上游 Codex Voice（本机构建以 stub 替代） |
| `third_party/nanoMuse/` | nanoMuse 上游完整源码快照（GPL-3.0-or-later），供后续吸收 |
| `docs/merge/` | 上游梳理、合并计划、OpenCode Go 实测记录 |
| `tools/pokimuse-build/` | 资产生成、构建脚本与 fallback 静态库源码 |
| `dist/` | 交付的 0.0.1-beta IPA |

## 已知限制

- 本机没有真机重签环境：**IPA 尚未在物理 iPhone 上验证启动与自动化 Banner**。
- 为在本机 WSL 构建，移除了 MLXSwiftLM / SwiftTransformers 依赖；`BacktapeModel` 会自动降级，因此本地下载模型功能不可用。聊天、OpenCode Go、目标、记忆、例程等不依赖它。
- 默认以 C fallback 替代 Codex Voice 订阅语音后端；需要该后端时请按上游 `native/codex-voice/build.sh` 在 macOS 构建并用真实 `libpoki_codex_voice.a` 替换。
- 若构建时未成功编出真实 PokiLauncher，则使用 launcher fallback：应用可启动与聊天，但依赖 launcher 的自动化/自签/历史读取能力不可用。请以 `dist/BUILD-INFO.json` 中的 `launcher` 字段为准。
- nanoMuse 的 Python agent、relay/hub、Web/Electron 壳和聊天渠道未并入 0.0.1-beta，只保留完整上游快照。

## 许可与致谢

- 本仓库以 Poki 为主干，按 Poki 上游的 **AGPL-3.0-only** 分发；请保留原始版权、来源与许可证文本，网络分发时按 AGPL 提供对应源码。
- `third_party/nanoMuse/` 保留其 **GPL-3.0-or-later** 许可证与 NOTICE；PokiMuse 0.0.1-beta 未把 nanoMuse 的 Python 代码链接进 IPA。
- Poki 是非官方开源项目，与 Apple 无关；Poki 的熊/图标/宣传素材由上游品牌条款单独约束，本次未复用，详见 `docs/upstream/README.poki.md` 与 `BRAND.md`。
- 感谢 Joseph Zhou 与 Poki 贡献者、nanoMuse 贡献者，以及 OpenCode 团队公开的 Go API 文档。
