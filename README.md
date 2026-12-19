# PokiMuse

**PokiMuse 0.1.0-alpha** 是 [Poki](https://github.com/JosssphZhou/poki) 原生 iPhone Agent 与 [nanoMuse](https://github.com/nano-muse/nanoMuse) 个人 Agent 能力的融合迭代版。当前提供可直接侧载的 arm64 无签名 IPA（全能签重签）。

> 本项目与 Apple、Poki 上游作者、nanoMuse 上游作者均无隶属或背书关系。Poki 的熊/图标等品牌素材未复用；PokiMuse 使用自行生成的新图标。

## 0.1.0-alpha 功能

### 三模式首页
- **Poki 自动化**：现有 Poki 手机操作、审批、Live Activity、Memory、例程与模型账户。
- **Muse 沙箱**：配置的 Muse Relay/Agent Web UI 可达时，直接加载该地址的同源 Web UI；未配置或不可达时回退到随包内置的 nanoMuse 静态 Web UI。完整原生 Muse/iSH 沙箱与执行中往返切换属于下一阶段。
- **自动**：由当前模型选择初始模式并记录理由，失败时启发式回退。

### OpenCode Go 一等支持
- `Add Provider → OpenCode Go` 一键预设（官方网关 `https://opencode.ai/inference/go/openai/v1`、默认模型 `deepseek-v4.1-flash`）。
- 按模型 `recommended_api` 路由：Chat Completions / Responses / Anthropic Messages；Gemini 通过 Go 的 Chat Completions 翻译。
- Chat、Voice（本机听写 → 文本模型 → iOS 朗读回退）、Decisions、Senses 四类用途都可选 Go 模型。
- 供应商详情页显示 5 小时 / 每周 / 每月用量与重置时间；所有 Go 请求固定 `opencode.ai` 主机并拒绝跨源重定向。

### 更新、文件、插件与系统能力
- **更新中心**：Gitee 为主、GitHub 回退；展示更新说明；IPA 下载有进度、暂停/续传、SHA-256 与长度校验（无可信摘要的资产会被拒绝）；历史版本列表可分享旧 IPA 供全能签回滚。
- **文件与沙箱**：应用文件管理器（仅 Documents 与专用用户目录，隐藏配对/备份/日志/更新包等敏感项）+ 受限沙箱文件管理器 + 纯 Swift 独立沙箱 CLI（`pwd/ls/cd/cat/mkdir/touch/rm/cp/mv/echo/find/grep/clear/help` 等，canonical 路径 + 符号链接/硬链接防护）。
- **技能与插件**：复用现有 Skills；支持 JSON/ZIP 插件包导入、安全限额、启停与删除；插件提示词仅作为低优先级附加块注入。
- **上下文与用量**：会话页 token 用量/上下文占用条、服务端用量与估算区分、手动/自动压缩、压缩前存档与恢复。
- **权限中心**：聚合自动化、审批、屏幕历史、通知、麦克风、语音识别、相机、照片、本地网络、后台刷新与定位状态，并跳转到对应设置。
- **备份与恢复**：显式允许列表导出、版本与 SHA-256 校验、merge/replace、覆盖前自动快照；不导出 Keychain、模型 Key、设置保险库、日志等敏感数据。
- **日志中心**：按级别/来源/日期/关键词筛选、详情、脱敏导出、清理与 2 MB×5 份轮转；审计事件另行保留。
- **模型破甲**：开关默认关闭；可编辑/恢复默认破甲词（4000 字符上限），作为附加系统指令注入任务与聊天提示词，不覆盖系统规则与审批。

### App Intents 元数据
- 修复了 x86sim 下 App Intents 元数据生成：处理 `table:` const-value 形式、合并重复声明的 const-values、并补装 SiriSSUKitModel 资源。
- 构建产物含 `Poki.app/Metadata.appintents/{extract.actionsdata,version.json,root.ssu.yaml}`；`autoShortcuts = [TalkHereIntent, SendTaskToPokiIntent]`，12 个 actions；Widget 9 个 actions。

### nanoMuse 后端接入
`third_party/nanoMuse` 保留完整上游；`muse/` 提供一键脚本与测试：
- `bash muse/bin/muse-up.sh start|status|stop`（默认回环：relay 8787、agent/Web UI 8788）
- `muse/bin/muse-agent.sh`、`muse-relay.sh`、`muse-hub.sh`、`muse-web.sh`、`muse-channels.sh`、`muse-desktop.sh` / `.ps1`
- `bash muse/bin/muse-smoke.sh` 与 `docs/merge/MUSE_INTEGRATION.md`

## 安装

1. 取得 [dist/PokiMuse-0.1.0-alpha.ipa](dist/PokiMuse-0.1.0-alpha.ipa)（arm64、无签名；版本 0.1.0 build 1，最低 iOS 18.0）。
2. 用全能签等工具重签安装。External 版不使用 Network Extension，适合免费 Apple ID。
3. 自动化仍需要按上游 Poki 要求开启 Developer Mode / Automation Mode，并配置指向 `10.7.0.1` 的外部连接（如 LocalDevVPN）。

## 从源码构建（WSL / Linux simbox）

```bash
# 仓库根目录（WSL）
bash tools/pokimuse-build/build-ipa.sh
```

脚本会生成 XcodeGen 工程、去重 Swift const-values、构建并补写/校验 App Intents 元数据、产出 `dist/PokiMuse-0.1.0-alpha.ipa` 与构建信息。需要 simbox/x86sim、完整 Darwin SDK、XcodeGen 与 Swift Build。详见 [tools/pokimuse-build/README.md](tools/pokimuse-build/README.md)。

## 仓库布局

| 路径 | 内容 |
| --- | --- |
| `native/ios-app/` | PokiMuse SwiftUI iOS 工程（Poki 主干 + 三模式/新模块） |
| `native/ios/`、`native/launcher/` | PokiCore、PokiLoopback、真实 Rust PokiLauncher |
| `native/ios-app/Poki/{Modes,Updates,Sandbox,Plugins,Context,Permissions,Backup,LogsUI,Advanced}/` | 0.1.0-alpha 新模块 |
| `muse/` | nanoMuse 的 Python agent、relay/hub、Web/Electron、渠道的启动脚本与测试 |
| `third_party/nanoMuse/` | nanoMuse 上游完整快照（GPL-3.0-or-later） |
| `docs/merge/` | 上游分析、合并计划、Muse 集成、审计与实现验证记录 |
| `tools/pokimuse-build/` | 资产、构建、App Intents 元数据与 fallback 库脚本 |
| `dist/` | 安装包与 `BUILD-INFO-*.json` |

## 验证与已知限制

- 0.1.0-alpha 已通过 WSL `xcodebuild` 构建、`verify-ipa.sh`（`IPA_VERIFY_OK`）、App Intents 元数据检查（日志无 `LM_SKIP_METADATA_EXTRACTION`）与结构检查；详见 [IMPLEMENTATION-0.1.0-alpha.md](docs/merge/IMPLEMENTATION-0.1.0-alpha.md) 与 [AUDIT-0.1.0-alpha.md](docs/merge/AUDIT-0.1.0-alpha.md)。
- **未在物理 iPhone 上重签启动验证**；Muse WebView 实际渲染、权限交互与更新下载续传需真机/模拟器进一步验证。
- 单元测试证据以各模块测试文件、Linux Swift 逻辑测试与审计报告为准；Xcode 模拟器 XCTest 全量套件未运行。
- 本阶段不包含：完整原生 Muse/iSH 沙箱移植、执行中三模式往返切换、hub 跨设备任务全链路、Electron/WSL 桌面壳实际启动、真实飞书/钉钉/企微/Telegram 凭据联调。
- 为 WSL 构建移除了 MLX 本地模型依赖；Codex 订阅语音为 C fallback；App Intents 元数据已生成，但 App Shortcuts 在真机上的实际注册仍待真机确认。

## 许可与致谢

- 主仓库基于 Poki，按 **AGPL-3.0-only** 分发；保留原始版权、来源与许可证，网络分发时按 AGPL 提供对应源码。
- `third_party/nanoMuse` 保留其 **GPL-3.0-or-later** 许可证与 NOTICE；`muse/` 集成脚本按其上游约束使用。
- 感谢 Joseph Zhou 与 Poki 贡献者、nanoMuse 贡献者、OpenCode 团队。
