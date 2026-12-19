# PokiMuse 0.1.0-alpha 独立审计报告

- 阶段：阶段一 · 基线审计（只读）
- 审计日期：2026-12-19（Asia/Shanghai）
- 基线提交：`ae6ad9d`（`feat: deliver PokiMuse 0.0.1-beta IPA and verification`）
- 审计对象：当前工作树基线 + `docs/merge/0.1.0-alpha-PLAN.md` + lead 提供的 A1–A14 验收原文
- 审计身份：auditor（独立只读审计；唯一写入文件为本报告）

## 1. 范围与方法

- 阅读：`README.md`、`docs/merge/MERGE_PLAN.md`、`docs/merge/IMPLEMENTATION.md`、`docs/merge/BRANDING.md`、`docs/releases/0.0.1-beta.md`、`docs/merge/0.1.0-alpha-PLAN.md`、`PROJECT-CARDS.md`。
- 代码抽查：OpenCode Go（`OpenCodeGo.swift`、`CustomProviders.swift`、`CustomEndpointClient.swift`、`AccountDecisions.swift`、`ModelCatalog.swift`、`ModelKeys.swift`）、Keychain 与设置备份（`RelayIdentity.swift`、`SettingsVault.swift`）、Poki Setup 文件交接（`PokiHandoff.swift`、`PokiSigningIdentity.swift`）、日志（`AppLog.swift`、`LocalModelErrorDiagnosticLog.swift`）、构建配置与脚本（`project-base.yml`、`tools/pokimuse-build/build-ipa.sh`、`dist/BUILD-INFO.json`）。
- 全仓扫描：对跟踪文件做 secret 模式、危险文件名、网络明文、UserDefaults/文件写入与日志模式检索；未读取或输出任何真实密钥、令牌或配对凭据。
- 未执行：完整 `xcodebuild`、后端运行、网络请求、真实设备验证、任何写入型测试。本阶段只给出静态证据与验收缺口。
- 并行状态快照：审计开始时 team 中 13 个 running 代理（含 lead 与 auditor）；共享任务板当时为空；仅见两个初期临时产物 `.scratch-backup/`、`muse/.probe.sh`，尚无 `Poki/Modes`、`Updates`、`Sandbox`、`Plugins`、`Context`、`Backup`、`LogsUI`、`Permissions`、`Advanced` 模块。

## 2. 基线结论

当前仓库仍是 0.0.1-beta 交付状态，0.1.0-alpha 各模块处于启动阶段。A1–A13 在基线时均尚未完成；A4 只有 0.0.1-beta 的 OpenCode Go 预设和用量卡；A14 处于进行中。下列发现分为“已确认基线风险”和“最终验收前必须消除的实现风险”，最终复核以代码落地后的证据为准。

## 3. 发现（按严重级别）

### P1（高）— A11 备份/导出必须排除密钥及密钥材料的全部来源

- 现状：基线尚无 alpha 备份模块；以下为必须覆盖的现有敏感数据面。
- `native/ios-app/Poki/App/SettingsVault.swift:12-15` 把 `chat.`、`voice.`、`models.` 前缀及 `setup`、`relayAddress` 等设置整包复制进 Keychain；`SettingsVault.swift:80-85` 会序列化这些 UserDefaults 键。
- `native/ios-app/Poki/Chat/ModelKeys.swift:327-345`、`CustomProviders.swift:219-232`、`RelayIdentity.swift:240-242` 中的 API Key、登录态与 relay 身份存放在 Keychain。
- 风险：若备份实现简单遍历 UserDefaults、应用容器或 Keychain，可能把模型 Key、relay 身份、ChatGPT 登录态、配对资料或设置保险库内容导入导出文件，直接违反 A11 的“不含明文密钥”。
- 必须验证：导出采用允许列表而非排除列表；显式排除 Keychain 全部条目、`settings.v1`、配对/签名资料、诊断/会话文件；测试断言导出字节中不存在测试哨兵密钥；导入后不覆盖本机现有密钥。

### P1（高）— 更新中心供应链完整性

- 现状：基线无更新中心模块，风险待实现后核实。
- 风险：Gitee 主源、GitHub 回退、续传和回滚共同引入“远端清单/包替换”信任边界。只校验传输层 HTTPS 不足以证明 IPA 与验证记录一致；续传还可能把两段不同内容的响应拼接。
- 必须验证：优先源失败时仅在明确错误类别回退，不把 Gitee 内容交给 GitHub 的校验值混用；对最终文件重新计算摘要并校验版本/构建号；续传使用 ETag/Last-Modified/固定长度并在变更时重下；下载写临时文件、验证后原子替换；历史版本保存路径与回滚目标做范围校验，回滚不破坏当前配置与密钥。

### P2（中）— OpenCode Go 用量请求缺少显式重定向与凭据传输约束

- `native/ios-app/Poki/Chat/OpenCodeGo.swift:64-76` 直接使用 `URLSession.shared.data(for:)` 发送 `Authorization: Bearer <key>` 到 usage 端点，没有限制 HTTP 重定向、缓存策略或跨源头转发。
- 对比现有实现：`native/ios-app/Poki/Chat/ModelCatalog.swift:142` 对内置模型列表请求使用 `NoRedirectDelegate`（定义在 `:452-455`），避免 Bearer 随重定向离开原主机；新代码未沿用该保护。
- 风险：上游重定向/配置错误时，Bearer 可能被带到非预期主机。验收时应检查所有新增模型请求（OpenCode 模型列表、usage、Chat、Voice、Decisions、Senses 路由）的授权头、重定向与日志脱敏；至少 usage 请求改用显式拒绝重定向的 URLSession delegate，并补测试。

### P2（中）— 自定义端点允许明文 HTTP，凭据可被发往局域网地址

- `native/ios-app/Poki/Chat/ModelCatalog.swift:505-515` 仅要求 scheme 为 `http` 或 `https`，任意主机均可；随后 `:514` 把 Bearer Key 填入请求。
- `native/ios-app/Poki/Chat/CustomProviderViews.swift:246-248,260-261` 编辑页接受并保存这类地址。
- `native/ios-app/project-base.yml:100-108` 已对 `100.64.0.0/10` 与 `ts.net` 开放明文 HTTP，使这两类地址不受 ATS 阻断。
- 风险：用户或备份/插件导入的配置可把模型 Key 经明文发往局域网、Tailscale 或恶意主机。A4 扩大 Chat/Voice/Decisions/Senses 路由后影响面增大。最终需确认新路由不会把 Key 自动发往“自动发现/备份”地址，且在 UI/校验中对明文 HTTP 给出明确限制或警示；`OpenCodeGo` 预设本身固定 HTTPS，这一点正确。

### P2（中）— 品牌迁移残留可能造成 URL 回调与配对文件类型冲突

- 新 Bundle ID 已是 `io.github.stitchcc626.pokimuse`（`project-base.yml:22-24`），但 `project-base.yml:89-122` 仍保留 `CFBundleURLName: nz.zheha.poki`、URL scheme `poki`、`nz.zheha.poki.pairing` 和 `com.apple.property-plist` 文档类型。
- `native/ios-app/Poki/Connect/RelayIdentity.swift:240-242` 的 Keychain service 仍是 `nz.zheha.poki`。
- 风险：与上游 Poki 或其他复用该 scheme 的安装并存时，`poki://` 回调和 `.mobiledevicepairing`/plist 文件可能被路由到非预期应用；迁移后仍使用旧命名空间，后续维护与数据清理易混。是否在本轮改名为新标识需 lead 决定，至少应记录并验证双装、升级路径。

### P2（中）— 文件共享与 Documents 暴露面需要与新增备份/日志统一治理

- `native/ios-app/project-base.yml:85-86` 开启 `UIFileSharingEnabled`，应用 Documents 可在 Finder/Files 访问。
- `native/ios-app/Poki/Setup/PokiHandoff.swift:12-17,63-83` 在 `Documents/PokiSetup/` 写入 `poki-hello.json` 和临时 `model-key.json`（密文密封的模型密钥，导入后随即删除）；`:100-113` 的 hello 包含公钥、版本、更新摘要。
- 风险：现有交接文件本身设计为可公开，但 A11 备份导出、A12 日志导出、A9 上下文摘要如果写入 Documents 或经文件共享暴露，可能把会话、记忆与日志带出应用沙箱。要求 alpha 新产物默认不落 Documents；确需落盘时写入保护目录并明确文件保护等级与导出范围。

### P2（中）— 沙箱路径隔离是本轮最高逻辑风险（待实现）

- 基线无 `Poki/Sandbox` 模块。A7 要求 CLI 限制在沙箱根目录内，且覆盖 `rm`、`cp`、`mv`、`find`、`grep` 等高危命令。
- 待验证的绕过面：`..`、多重编码、绝对路径、`~`、空字节、尾随斜杠、相似前缀目录（`/root` 对 `/root2`）、符号链接/硬链接、`cp`/`mv` 的目标与递归源、`find` 逃逸遍历、TOCTOU、用户自定义沙箱根指向应用数据目录、CLI 参数注入与 shell 展开。
- 验收要求：在每个命令入口做统一 canonical path 解析（含 symlink 解析）与根目录前缀边界判断，而非只靠字符串 `hasPrefix`；对沙箱根自身也必须限制在专用目录；用独立单元测试覆盖上述绕过样例并保留输出。

### P2（中）— 插件导入、备份导入和恢复必须具备不可信输入边界

- 基线无插件或 alpha 备份模块。A8 允许“导入清单、启停、删除并与 Skills 一同注入”，A11 允许导入备份恢复。两者都把外部文件带入应用逻辑与提示词。
- 必须验证：清单解析大小/数量上限、未知字段处理、ID 仅允许安全字符并用作路径前做规范化校验、压缩包条目防 Zip Slip 与 symlink、禁止可执行脚本自动运行、导入失败不留下半配置、删除插件不越界删除；插件提示词注入需有明确启用边界，避免被导入内容静默提升为系统指令。

### P2（中）— Muse Web UI/后端接入的来源与本地服务边界（待实现）

- A2/A3 将新增本地后端与 WebView。必须确认：服务仅绑定回环或明确需要的地址，健康检查/聊天接口具备鉴权与来源校验，WebView 仅允许加载本机同源资源并限制外部导航，桥接 JavaScript 接口最小化，不把模型 Key/系统提示词暴露给页面；Python/Node 启动脚本不使用用户可写目录中的解释器或未固定依赖。

### P3（低-中）— 构建记录真实性与验证证据缺口

- `tools/pokimuse-build/build-ipa.sh:96` 把 `codex_voice` 固定写成 `fallback`，即使真实 `libpoki_codex_voice.a` 已存在，`BUILD-INFO.json` 也不能真实反映产物。
- `tools/pokimuse-build/build-ipa.sh:102-104` 在验证器不存在时跳过校验且脚本仍以成功退出，存在“构建成功即视为已验证”的证据缺口。
- 基线 `docs/merge/IMPLEMENTATION.md:53` 明说 App Intents 元数据被跳过，因此 A1 基线为明确未通过。最终需保存原始 `xcodebuild` 日志、metadata 目录文件与大小、IPA SHA-256、校验输出，不只引用脚本摘要。

### P3（低）— 日志中心落地前需补足脱敏与文件保护

- `native/ios-app/Poki/Runtime/AppLog.swift:5-8` 的保证只覆盖“不记录输入文本与密钥”，`:32-36` 仅经过 `StepLabels.withoutTypedText`，并非通用 secret 扫描器；`:17,63-65` 把日志写入 Caches 普通文本文件。
- A12 扩展日志来源、级别与导出后，应复用 `DebugBundle.swift` 的红线模式（Bearer、token、api_key、cookie、JWT、长随机串），对导出文件先脱敏、默认不写 Documents，并验证轮转不丢关键安全审计记录。

### P3（低）— 并行协作与仓库卫生

- 计划声明 lead + 13 名子代理共 14 并发，小于 15 上限；审计时实见 13 个 running，符合上限。共享任务板为空，写入范围只由计划文档与提示约束，文件冲突检测依赖各代理自律；最终需核对 complete diff 与未归属文件。
- 基线工作树有未跟踪临时目录 `.scratch-backup/`、`muse/.probe.sh` 等；提交前必须清理或明确纳入忽略规则，避免把测试脚本、临时数据带入公开仓库。

## 4. A1–A14 基线状态

| 验收项 | 基线状态 | 证据与缺口 |
| --- | --- | --- |
| A1 App Intents 元数据与 Shortcuts 验证 | 未开始／基线未通过 | `docs/merge/IMPLEMENTATION.md:53` 记录 App Intents 元数据被跳过；构建脚本尚未接入提取修复；没有 `.app/Metadata.appintents` 非空或注册路径验证证据。 |
| A2 Muse 后端组件与基础检查 | 未开始 | 仅有 `third_party/nanoMuse/` 上游快照与刚创建的 `muse/.probe.sh`；仓库根无成品后端入口、README、健康检查记录或测试结果。 |
| A3 首页三模式、自动选择、Muse WebView | 未开始 | `native/ios-app/Poki/Modes` 不存在；未发现模式选择、持久化、自动路由或 WebView 接入代码。 |
| A4 OpenCode Go 多 API 路由与四类用途 | 部分实现／证据不足 | 预设与 usage 卡存在（`OpenCodeGo.swift`、`CustomProviderViews.swift:69-70`），仅有 2 个预设单测（`PokiTests/OpenCodeGoTests.swift`）；无按 API 类型路由、Chat/Voice/Decisions/Senses 全量测试、200 实测原始记录（`IMPLEMENTATION.md:28-31` 为上一轮口头记录）。 |
| A5 Gitee 优先、GitHub 回退、续传、历史回滚 | 未开始 | 未发现更新中心模块或相关测试。 |
| A6 破甲开关、可编辑破甲词与提示词注入 | 未开始 | `Poki/Advanced` 不存在；未发现相关持久化、提示词接线或单测。 |
| A7 文件管理器与受限沙箱 CLI | 未开始 | `Poki/Sandbox` 不存在；`third_party/nanoMuse` 中的 iSH 资料属于上游快照，未接入 App，无命令测试。 |
| A8 插件导入、启停、删除、与 Skills 展示注入 | 未开始 | `Poki/Plugins` 不存在；未发现清单导入或插件提示词注入实现。 |
| A9 会话 token 用量、上下文占用、压缩摘要与恢复 | 未开始 | `Poki/Context` 不存在；现有 `contextWindow` 字段属于模型目录，不是会话页用量/压缩/恢复功能。 |
| A10 权限中心聚合与跳转 | 未开始 | `Poki/Permissions` 不存在；未见统一权限状态页。 |
| A11 不含明文密钥的带版本/校验备份导出与导入恢复 | 未开始 | `Poki/Backup` 不存在；仅有上游 AgentBackup 记忆恢复与 `SettingsVault` 设置镜像，二者都不满足本项；敏感键范围见 P1。 |
| A12 日志筛选、导出、清理与轮转 | 未开始 | `Poki/LogsUI` 不存在；`AppLog` 只有 600 行内存环形日志与 Caches 文件，无级别/来源/轮转/导出。 |
| A13 0.1.0-alpha 构建校验、双远端同提交、文档 | 未开始 | 当前只有 `0.0.1-beta` IPA（`dist/PokiMuse-0.0.1-beta.ipa`）和 beta 文档；无 alpha 产物、校验日志或远端同步证据。 |
| A14 多智能体协作（≤15）与独立审计 | 进行中 | 计划为 14 并发（lead + 13 子代理），审计时 team 列出 13 个 running；独立 auditor 已开始并产出本基线报告，最终复核待完成。共享任务板为空是过程缺口。 |

## 5. 最终复核必须检查项清单

### 5.1 范围、协作与秘密卫生
- [ ] 核对最终 `git diff ae6ad9d..HEAD` 与 `git status`：仅分配范围内文件；清理 `.scratch-backup/`、`muse/.probe.sh` 等临时产物。
- [ ] 扫描新增/修改文件与提交信息：无真实 API Key、Gitee/GitHub 令牌、relay identity、配对文件、测试密钥被提交；日志与构建输出无明文 secret。
- [ ] 核对团队并发峰值 ≤15、独立审计结论已回传 lead；确认无多位代理互相覆盖同一文件造成的丢改动。

### 5.2 A1 App Intents
- [ ] 构建日志全文搜索无 `LM_SKIP_METADATA_EXTRACTION`（含大小写变体/汇总告警）。
- [ ] IPA 内 `Payload/Poki.app/Metadata.appintents` 存在且非空；检查内容不是空壳占位；给出注册验证命令与输出。

### 5.3 A2/A3 Muse 后端与模式
- [ ] 后端脚本可执行、README 可复现；Python 语法检查、relay 健康检查、Web 静态资源、聊天渠道基础测试均有原始输出。
- [ ] 后端绑定地址、鉴权、CORS/来源校验、Key 不落日志；无 shell 注入/路径穿越。
- [ ] 三模式 UI 可切换并持久化；自动模式记录理由并可复现；Muse WebView 加载同源资源，限制外链导航与 JS 桥权限；延期项写入范围文档。

### 5.4 A4 OpenCode Go 多 API 路由
- [ ] 按 API 类型路由的实现与测试；Chat/Voice/Decisions/Senses 四类用途分别有可复现测试或验收证据。
- [ ] 测试 Key 代表模型请求 200 的证据保留状态码、模型、时间与脱敏响应片段；仓库无 Key 字面量。
- [ ] 所有新增请求限制重定向并脱敏错误；usage 请求不含跨源 Bearer。
- [ ] Swift 编译、相关单测运行结果真实记录；不能只引用旧 `IMPLEMENTATION.md`。

### 5.5 A5 更新中心
- [ ] Gitee 主、GitHub 回退顺序与失败类别测试；展示更新说明；进度与续传测试（含服务端不支持 Range、内容变化）。
- [ ] 最终下载文件校验摘要与长度；路径/版本号做白名单；历史版本列表与回滚操作有测试，回滚不改写密钥。

### 5.6 A6 破甲
- [ ] 开关与可编辑破甲词持久化；注入任务/聊天提示词的接线点明确（`Harness`）；单测验证开启、关闭、编辑后提示词变化与转义。

### 5.7 A7 沙箱
- [ ] 文件管理器可浏览应用文档与专用沙箱目录；CLI 帮助列出全部要求命令（pwd/ls/cd/cat/mkdir/touch/rm/cp/mv/echo/find/grep/clear/help）。
- [ ] 逐命令路径逃逸测试：`..`、绝对路径、symlink、硬链接、前缀兄弟目录、`cp/mv` 目标、`find` 递归、空参数、特殊字符；全部被阻断并给出测试输出。

### 5.8 A8 插件
- [ ] 导入清单/启停/删除全流程测试；与现有 Skills 同列展示并注入；禁用后不注入；删除清理彻底且不越界。
- [ ] 清单与压缩包不可信输入测试：超大文件、非法 ID、路径穿越、Zip Slip、符号链接、重复 ID、损坏清单。

### 5.9 A9 上下文用量与压缩
- [ ] 会话页显示 token 估算/用量与上下文占用，明确区分估算与真实计费；压缩摘要可生成、可恢复，原会话不丢。
- [ ] 压缩/恢复测试覆盖空会话、超长会话、失败中止；摘要与恢复文件不泄露密钥。

### 5.10 A10 权限中心
- [ ] 聚合自动化、屏幕历史、通知、麦克风、文件/沙箱等权限状态；状态与系统实际授权一致；跳转链接可用，无权限时如实显示。

### 5.11 A11 备份
- [ ] 导出文件含版本、校验值；导出内容不含 Keychain 密钥、设置保险库、配对/签名资料、日志或会话秘密（用哨兵字符串断言）。
- [ ] 导入校验版本/摘要、处理损坏与截断、路径穿越与任意覆盖；恢复失败可回滚；往返测试通过。

### 5.12 A12 日志中心
- [ ] 按级别/来源筛选、导出、清理、单文件超限自动轮转均有单测；轮转不丢当前(active)日志；导出先脱敏。

### 5.13 A13 构建与交付
- [ ] `xcodebuild` 日志退出码 0 且无 A1 跳过标记；IPA 为 `dist/PokiMuse-0.1.0-alpha.ipa`（或计划命名），`verify-ipa.sh` 输出 `IPA_VERIFY_OK`，Info.plist 版本/build/显示名/扩展正确。
- [ ] `BUILD-INFO.json` 的 `launcher`、`codex_voice` 与实际构建一致；无硬编码不实字段。
- [ ] GitHub 与 Gitee 的 `pokimuse` 分支指向同一提交（提供 `git ls-remote` 结果）；文档更新验证结果与限制（未在真机验证、unsigned、自定义工具链、已知降级）。

### 5.14 A14 协作与最终报告
- [ ] 至少一名独立审计完成最终 diff/安全/交付审计，问题关闭或有明确风险接受记录；本报告更新阶段二结论。

## 6. 阶段二：最终提交前复核（2026-12-19，提交前快照）

- 复核对象：当前未提交工作树（29 个跟踪文件修改 + 新模块 `Advanced/Backup/Context/LogsUI/Modes/Permissions/Plugins/Sandbox/Updates`、OpenCode 新路由文件、`muse/`、`dist/PokiMuse-0.1.0-alpha.ipa`）。
- 独立复核到的产物事实：IPA 大小 77,038,499 字节，自身计算的 SHA-256 为 `fcaa913f678a3af4f1af6ed3c2e1c297bb896c8a02bbff3d31eaee21159cc3cc`；ZIP 共 456 项；`Payload/Poki.app/Info.plist` 为 `PokiMuse` / `io.github.stitchcc626.pokimuse` / `0.1.0` / build `1` / iOS 18.0；含 `Poki.app/Metadata.appintents/{extract.actionsdata,version.json,root.ssu.yaml}`、Widget 的 `extract.actionsdata` 与 `version.json`，以及 `MuseStaticManifest.json` 与扁平化静态资源。
- 构建日志证据：审计在 WSL 路径 `/home/simbox/projects/pokimuse-ios/build/pokimuse-xcodebuild.log` 找到日志（277,340 字节，mtime 2026-12-19 11:36:26 CST），独立核对 `LM_SKIP_METADATA_EXTRACTION` 计数 **0**、`BUILD SUCCEEDED` 计数 **1**。该日志位于 Windows 工作区之外的构建副本；其时间早于 11:39 的 Muse 修改，因此只能证明 11:36 的旧产物通过，最终重建后仍需保留新日志。
- 当前结论：**P0 未发现已证实的远程未授权执行/密钥直泄；但存在必须修复或重跑证据的 P1 阻断项，当前状态不得宣称 A1–A14 全部验收通过。**

### 6.1 P0

- 无已确认 P0。

### 6.2 P1（提交前必须处理）

**P1-1 产物过期：当前 alpha IPA 早于最新 Muse 改动，不能作为最终交付。**
- `dist/BUILD-INFO-0.1.0-alpha.json` 的 `built_at=2026-12-19T11:36:34+08:00`，IPA 修改时间 11:36:49；但 `Modes/MuseWebView.swift`、`Modes/ModeController.swift`、`Modes/MuseModeView.swift` 的修改时间均为 **11:39:29**（新增 relay 同源 UI 加载）。
- 影响：A3 的新行为和 A13 的产物对应关系不成立；当前 SHA-256 只覆盖旧构建。修复下列代码后必须重新构建、重算摘要、重跑 `verify-ipa.sh` 并更新 `BUILD-INFO-*.json` 与文档。

**P1-2 应用文件管理器越过最小范围，暴露/可分享可删除内部敏感文件。**
- `Sandbox/AppFileStore.swift:64-69` 把 `Documents`、整个 `Application Support`、`Caches`、`Temporary` 都列为根；`:117-155` 列出全部条目且无敏感名排除；`:204-208` 可预览任意可读文件；`Sandbox/AppFilesView.swift:289-299` 对任意条目提供 `ShareLink(item: item.url)` 与删除/重命名，保护逻辑只保护容器根与根目录（`AppFileStore.swift:214-219`）。
- 实际敏感目标：`App/SetupState.swift:124-128` 的 `pairing.plist`/`pairing-phone.plist` 位于 Application Support；`Context/ContextArchiveStore.swift:26-29` 的私有上下文归档位于 `Application Support/PokiMuse/ContextArchives`；`Backup/PokiMuseBackupLive.swift:33-37` 的快照位于 `Application Support/Poki/Backups`（含完整会话/记忆/沙箱文件）；日志位于 Caches；更新历史位于 Documents/Updates。
- 违反 A7 的“应用文档与沙箱目录”最小面，并形成配对凭据外带、上下文/备份全量导出和关键数据误删面。提交前必须把根限制为 Documents（且隐藏 `PokiSetup` 等内部项）、专用用户文件目录与 Sandbox；对 `pairing*.plist`、`Backups`、`ContextArchives`、日志、更新目录、偏好/内部目录做列表隐藏与操作拒绝，并补回归测试。

**P1-3 更新中心在无摘要/无 BUILD-INFO 时接受未校验安装包（完整性校验可被空期望绕过）。**
- `Updates/PokimuseUpdateVerification.swift:164-174` 允许 `byteCounts=[]` 且 `sha256Digests=[]`；`:186-194` 只加入实际存在的 size/digest；`:221-239` 在两项都为空时只计算并返回摘要，任何匹配条件都不检查。
- `Updates/PokimuseUpdatesModel.swift:204-218` 仅在 release 自带 `BUILD-INFO.json` 时才强制获取；`Updates/PokimuseUpdateLibrary.swift:247-250` 对空 expectation 直接通过并入历史。Gitee 源可能无 API digest（`PokimuseRelease.swift:17` 注释），因此无 manifest 的 Gitee 发布包会被“校验成功”保存。
- `Updates/PokimuseUpdateVerification.swift:39-48` 还把 manifest 中任意 HTTPS 主机加入允许下载域名；在缺失摘要时信任面进一步扩大。
- 提交前必须：任何 IPA 下载/入历史都必须至少有 1 个规范化 SHA-256（建议同时要求字节数）；校验摘要来自同 source 的 release digest 或同 release `BUILD-INFO.json`，不得为满足校验而从待验包内自取；无摘要时明确拒绝并返回可定位错误，补单测。

**P1-4 A1–A12 的“有单元测试”缺少执行证据。**
- 已确认 10 个新测试文件存在（`ContextUsageTests`、`PokimuseBackupTests`、`PokimuseJailbreakTests`、`PokimuseLogsTests`、`PokimuseModesTests`、`PokimusePermissionsTests`、`PokimusePluginsTests`、`PokimuseSandboxTests`、`PokimuseUpdatesTests`、扩展后的 `OpenCodeGoTests`），但本次证据只有 `xcodebuild build` 编译/打包与 IPA 校验；未看到 `xcodebuild test`/测试报告。
- 提交前须运行相关测试并记录命令、目标、通过/失败数与失败修复记录；若环境限制不能运行，必须在验收表把对应项标为“未验证”，不得宣称通过。

**P1-5 A3 文案/文档与最新行为冲突，且需同步更新范围说明。**
- 最新 `MuseWebView.swift:90-116,124-141` 已在可达 relay 时加载 relay 自身页面并只允许同源（scheme+host+port）顶层导航，未注入 JS bridge；不可达时回退静态预览，安全边界总体成立。
- 但 `Modes/MuseModeView.swift:220-225` 仍写“0.1.0-alpha 离线显示静态 UI，Relay 地址为后续接入保存”；`Modes/ModeModels.swift:45-49` 亦仍称 bundled preview。`docs/merge/MUSE_INTEGRATION.md` 未明确写明 iOS 端现在如何加载、同源限制、持久化 Web 数据与静态回退条件。提交前同步这些文案和 `0.1.0-alpha` 说明，避免验收声明与 App 实际行为矛盾。

### 6.3 P2（强烈建议提交前修复；若保留须记入限制）

- **备份一键替换非原子、无自动回滚**：`Backup/PokiMuseBackupLive.swift:93-100` 在 replace 时先 `clearAll()` 再导入，第二次导入失败会丢当前 Memory（虽有本地快照但不自动恢复）；`Backup/PokiMuseBackupService.swift:154-199` 依次写 Memory/Goals/Sessions/Plugins/Settings/Sandbox，后段失败可能留下半恢复状态。
- **备份沙箱条目 SHA-256 未验证**：`Backup/BackupSandbox.swift:151-176` 只看 Base64 大小/路径，不比较 `entry.sha256`；`PokimuseBackupFormat.swift:72-78` 的字段仅导出。应在恢复前校验并拒绝不一致；注意顶层 SHA-256 本身不是签名。
- **更新续传与回滚文件完整性**：`Updates/PokimuseUpdateVerification.swift:269-281` 与 `PokimuseUpdateDownloader.swift:901-907` 在服务端缺失 ETag/Last-Modified/长度时仍允许续传；最终摘要落地后尚可拦截，但应改为缺验证即重下。`Updates/PokimuseUpdateLibrary.swift:188-195` 回滚/分享旧 IPA 前只检查路径与常规文件，没有按 sidecar `sha256` 复核文件是否被改动。
- **Muse/模式日志与远程 WebView 隐私**：`Modes/ModeController.swift` 会把 relay 地址标签写入 `AppLog`，虽去除凭据/query，仍记录内网主机；远程 WebView 使用默认持久化 `WKWebsiteDataStore`（`MuseWebView.swift:37-42` 未设置 `.nonPersistent()`），relay 登录态/cookie 会落盘。需确认这是预期并记入隐私说明，或改非持久化。
- **Muse 本地登录验证码会进入 relay 日志**：`muse/bin/muse-relay.sh:34-35` 默认 `CODE_SENDER=log`，`docs/merge/MUSE_INTEGRATION.md:141` 已说明；仅回环时可接受，必须确保日志不外传/不入库。`_common.sh` 的日志脱敏只覆盖 `#token=` 与 `Authorization: Bearer`，未覆盖 JSON 字段形式 token。
- **历史品牌/身份残留**：`native/ios-app/project-base.yml:89-122` 仍用 `nz.zheha.poki` URL 类型/配对 UTI 与 `poki` scheme，`Connect/RelayIdentity.swift:240-242` Keychain service 仍为 `nz.zheha.poki`；与上游 Poki 双装时存在回调/文件路由冲突，建议本轮改名或明确兼容限制。
- **ATS/自定义端点明文风险仍在**：`project-base.yml:100-108` 对 `100.64.0.0/10`、`ts.net` 放开明文 HTTP；`Chat/ModelCatalog.swift:505-515` 允许任意 `http://` 自定义端点并发送 Bearer Key。OpenCode Go 新路由已严格钉在 `https://opencode.ai` 且拒绝重定向，风险仅限用户自配端点，但应补明确告警/限制。
- **测试与证据归档**：`build/pokimuse-xcodebuild.log` 不在提交候选工作区；`tools/pokimuse-build/build-ipa.sh:153-155` 在验证脚本缺失时仍成功结束，最终交付至少保存构建日志 grep 摘要、`verify-ipa.sh` 输出、SHA-256；`OpenCodeGo` 的多 API 路由单测需补运行结果，历史 200 实测仅覆盖 `deepseek-v4.1-flash` 与 usage，不代表所有新增 API 路由已实测。

### 6.4 P3（非阻断）

- `muse/.venv` 约 244 MB 被 `muse/.gitignore` 忽略，不会入库，但公开克隆工作区清理可避免误提交；`muse/config/requirements.lock.txt` 只锁版本未锁哈希。
- `Advanced/JailbreakMode.swift:5-8` 注释声称 `.voice` 也接线，但全仓调用只有 `.task`/`.chat`（`Harness.swift:155,299,347`）；A6 只要求任务/聊天，不阻断，但改注释或补 voice 更一致。
- `SandboxPath`/`PathConfinement` 对符号链接、前缀兄弟目录、NUL、硬链接写入有针对性防护，未发现直接逃逸；仍建议在测试报告中保留 `..`、绝对路径、悬空链接、链接指向外部、`cp/mv/find/grep` 用例输出。
- 仓库同时保留 `0.0.1-beta` 与 `0.1.0-alpha` 两个 IPA（约 151 MB），确认是有意发布历史，否则应移出提交。

### 6.5 A1–A14 提交前状态

| 项 | 状态 | 依据/缺口 |
| --- | --- | --- |
| A1 | 旧构建通过；最终需重建归档 | IPA 内 App/Widget 元数据非空，App actions=12、Shortcuts=TalkHereIntent/SendTaskToPokiIntent；WSL 日志 `/home/simbox/projects/pokimuse-ios/build/pokimuse-xcodebuild.log` 独立核对为 skip=0、BUILD SUCCEEDED=1。该日志早于最新 Muse 改动，最终产物需重建并重新取证。 |
| A2 | 实现完成；测试证据待补 | `muse/` 脚本/README/测试与安全闸存在，静态审查通过；未由审计复跑 smoke 输出，需归档 `muse-smoke.sh` 结果。 |
| A3 | 部分完成/需重建产物 | 三模式/持久化/自动理由/同源 relay 加载均已写；最新改动在 11:39 晚于 IPA 11:36，需重建并修正旧文案、更新范围文档。 |
| A4 | 代码/编译通过；实测与单测输出待补 | 新 `OpenCodeGoCatalog.swift`/`OpenCodeGoRouting.swift` 将模型按 API 路由；请求钉死 HTTPS opencode.ai 并拒绝重定向；四用途接入和 200 证据需测试执行确认。 |
| A5 | 实现完成；被 P1-3 阻断 | Gitee→GitHub 回退、说明解析、续传、历史/回滚分享均实现；空校验期望必须修复后再宣称通过。 |
| A6 | 实现完成；跑测证据待补 | `JailbreakMode` 持久化，Harness `.chat` 与 `.task` 注入已接，原生文本框封套；`.voice` 未接非验收要求。 |
| A7 | 实现完成；被 P1-2 阻断 | CLI 命令与路径隔离代码齐备且针对穿越/链接有防护；文件管理器暴露内部敏感目录必须收窄。 |
| A8 | 实现完成；跑测证据待补 | 清单与 ZIP 导入有大小/数量/路径/符号链接/CRC 校验且不执行导入代码；启停/删除/提示词注入接线存在；需测试输出。 |
| A9 | 实现完成；跑测证据待补 | `SessionUsage`/`TokenEstimator`/压缩归档与 `ContextUsageStrip` 已接；压缩种子与恢复路径存在；需运行测试。 |
| A10 | 实现完成；跑测证据待补 | 权限中心读取系统/应用状态并跳转，不申请权限，推断项有说明；需测试输出。 |
| A11 | 实现完成；P2 健壮性未闭环 | 版本/顶层 SHA-256、白名单设置、密钥排除、插件/会话/目标/沙箱恢复均有；优先修文件浏览器暴露，建议补单文件哈希验证与失败回滚。 |
| A12 | 实现完成；跑测证据待补 | 日志分级/筛选/脱敏导出/清理/轮转/审计保留均有代码与测试源；需运行结果。 |
| A13 | 未完成最终交付 | 旧 IPA 产物与本轮源码不一致且无提交/推送；重建、重验并同提交推送 GitHub/Gitee `pokimuse` 后方可判定。 |
| A14 | 进行中 | 计划 14 并发（≤15），独立 auditor 已产出阶段一/二报告；最终提交复核与问题关闭记录待完成。 |

### 6.6 提交前必须完成的顺序

1. 修复 P1-2（文件浏览器最小范围 + 敏感项保护 + 测试）与 P1-3（拒绝空期望更新包 + 摘要/大小强制校验 + 测试）。
2. 统一 P1-5 文案/文档，明确 relay 远程同源加载、静态回退与未验证限制；保留 P2 为已知风险或快速修复。
3. 运行并归档单元测试（至少新增 10 个测试文件与 `OpenCodeGoTests`）和 `muse-smoke.sh`；修复失败或用真实“未验证”状态记录。
4. 重新执行 0.1.0-alpha 构建、`verify-ipa.sh`，确认新 IPA 包含最新源码、元数据非空、日志无 `LM_SKIP_METADATA_EXTRACTION`、哈希与尺寸更新。
5. 提交并推送 GitHub/Gitee `pokimuse` 至同一提交，再通知 auditor 做最终提交终审核对树/远端/产物哈希。


