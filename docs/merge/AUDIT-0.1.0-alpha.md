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

## 6. 最终提交终审（08697a1，2026-12-19）

- 终审对象：分支 `pokimuse` 的本地提交 `08697a10475ff01f691e6f5ebd528a768664862f`（`feat: deliver PokiMuse 0.1.0-alpha iteration`）；终审开始时工作树干净。
- 终审结论：**同意提交/推送 `08697a1`；无剩余代码级阻断项。** 阶段性验收按本报告及 `docs/merge/IMPLEMENTATION-0.1.0-alpha.md` 所列“已执行层级”表述，真机未验证项继续如实保留。

### 6.1 最终产物与 App Intents 证据（独立复核）

- 最终 IPA：`dist/PokiMuse-0.1.0-alpha.ipa`，77,048,660 字节；独立计算 SHA-256 = `79d0f9d92dc7d39bd04a001170cd8af4700920adb897b1930de6c39565a11d7a`，与 `dist/BUILD-INFO-0.1.0-alpha.json` 一致（`built_at=2026-12-19T11:53:14+08:00`，`launcher=real`，`codex_voice=fallback`）。
- 最终构建日志：`/home/simbox/projects/pokimuse-ios/build/pokimuse-xcodebuild.log`，mtime 11:53:07、125,997 字节；独立计数 `LM_SKIP_METADATA_EXTRACTION` = 0、`BUILD SUCCEEDED` = 1。日志时间晚于全部 Muse/文件管理器/更新修复，产物与提交源码对应关系成立。
- IPA 独立结构检查：456 个条目；`Info.plist` 为 `PokiMuse` / `io.github.stitchcc626.pokimuse` / `0.1.0` / build `1`；含 `Poki.app` 与 `PokiWidgets.appex` 的 `Metadata.appintents`（`extract.actionsdata`、`version.json`，App 另有 `root.ssu.yaml`）；App actions=12，App Shortcuts=`TalkHereIntent`、`SendTaskToPokiIntent`；Muse 静态资源（manifest、字体、头像媒体等）在包内。lead 报告 `verify-ipa.sh=IPA_VERIFY_OK`。

### 6.2 P0 / P1 关闭情况

- **P0**：无已确认 P0。

| 阶段二 P1 | 终审状态 | 终审证据 |
| --- | --- | --- |
| P1-1 产物过期 | 已关闭 | 11:53 重建产物与日志均晚于 Muse/修复改动；IPA 哈希、结构、元数据已独立核对。 |
| P1-2 文件管理器敏感文件暴露 | 已关闭 | `Sandbox/AppFileStore.swift:32-49,102-134` 仅暴露 Documents 与 `Application Support/PokiMuse/Files`；`canView`/`canModify`/`canCreate`（:168-220）统一按规范路径与敏感名过滤；列表、预览、分享（`AppFilesView.swift` 与 `FilePreviewSheet` 的 `canShare`）均走过滤；隐藏目录/配对/备份/上下文/日志/更新/安装包并保护根目录；sandbox 自测 28 tests 通过、iOS typecheck 0 error。 |
| P1-3 更新空摘要放行 | 已关闭 | `Updates/PokimuseUpdateVerification.swift:186-198` 以 `hasSHA256` 强制可信摘要，`:227-229` 验证入口再次拒绝空期望；模型开始下载前与保存前调用 `PokimuseDownloadPolicy.expectation`（`PokimuseUpdatesModel.swift:204,279`）；`manifestHosts`/`extraHosts` 扩展信任已移除；更新测试 27 passed。 |
| P1-4 测试证据缺失/夸大 | 已关闭（按真实层级记录） | `IMPLEMENTATION-0.1.0-alpha.md:52-69` 明确区分已执行的 Linux XCTest/harness/真实 API 与未执行的 Xcode XCTest、真机渲染/安装；未把未跑 XCTest 写成通过。 |
| P1-5 A3 文案/文档冲突 | 已关闭 | `MUSE_INTEGRATION.md`、README、发布说明与 `MuseModeView`/`ModeModels` 已同步 relay 可达时加载同源 UI、不可达回退静态预览；`MuseWebView.swift:41` 使用非持久化 data store，`:90-141` 仅同 scheme+host+port 顶层导航且远程页面不注入 JS bridge/密钥。 |

### 6.3 P2 残留（不阻断 0.1.0-alpha；已如实记录）

- 备份 replace 仍是多存储非原子操作并依赖本地快照恢复；备份内沙箱单文件 SHA-256 未逐条校验；更新续传在服务端缺失 ETag/Last-Modified 时仍可按 Range/长度续传；历史 IPA 分享前未再次按 sidecar 哈希复核。
- Muse 远程 WebView 使用非持久化数据存储；`CODE_SENDER=log` 的本地登录验证码会进入 relay 日志且仅部分格式脱敏；hub 远端控制沿用上游默认，家庭/公网部署建议显式关闭远程控制。
- `nz.zheha.poki` 的 URL 类型/Keychain service 仍作为兼容命名保留；自定义端点/ATS 的本地明文 HTTP 例外仍在（UI 有明文警示）；`muse/.venv` 依赖锁未附哈希；Electron/DSH 构建、真机安装与交互未验证。
- `IMPLEMENTATION-0.1.0-alpha.md:71-85` 已记录上述残留与真机验证缺口；本版不得把“Linux 测试通过/编译通过”表述为“Xcode 全套通过/真机验证通过”。

### 6.4 A1–A14 最终状态

| 项 | 终审状态 | 证据边界 |
| --- | --- | --- |
| A1 | 通过（构建与产物层） | 最终 WSL 日志 skip=0/BUILD SUCCEEDED；IPA 元数据完整，App 12 actions/2 Shortcuts、Widget 9 actions；真机系统注册未验证。 |
| A2 | 通过（离线 smoke 层） | Muse 脚本/README/测试入库，smoke 6 passed、上游离线单测 44 passed；真实模型/渠道/Electron 未验证且文档已述。 |
| A3 | 通过（alpha 范围、代码/逻辑层） | 三模式与持久化、自动模式理由、relay 可达同源加载/静态回退、同 scheme/host/port 限制、非持久化 WebView；真机渲染未验证，完整原生 Muse/iSH 与执行中往返切换明确延期。 |
| A4 | 通过（代码/API 实测层） | 按 API 路由及四用途接线；“记录中的真实 API 200（Chat/Responses/Messages/Gemini 翻译/Decisions/Senses）”及重定向拒绝单测；真机端到端未验证。 |
| A5 | 通过（代码/Linux XCTest 层） | Gitee→GitHub 回退、更新说明、续传一致性、强制可信 SHA-256、历史/回滚分享；更新 27 tests passed；真机续传/分享面板未验证。 |
| A6 | 通过（代码/逻辑断言层） | 开关、可编辑/恢复 4000 字符上限、任务/聊天注入；104 项逻辑断言；Xcode 模拟器 XCTest 未跑。 |
| A7 | 通过（代码/Linux XCTest+typecheck 层） | 文件浏览器收窄并过滤敏感项；CLI 命令齐备、路径规范化/符号与硬链接约束；28 tests passed、iOS typecheck 0；真机 UI/点击未验证。 |
| A8 | 通过（代码/Linux XCTest 层） | JSON/ZIP 导入限制与安全校验、默认停用、启停/删除、提示词与 activeSkills 注入；32 tests；真机文件提供方未验证。 |
| A9 | 通过（代码/逻辑 harness 层） | 服务端用量与估算区分、占用条、手动/自动压缩、归档/恢复；核心测试通过；Xcode XCTest 未跑。 |
| A10 | 通过（代码/逻辑+typecheck 层） | 四分组权限中心只读聚合与路由/设置跳转；映射/目录测试与 shim typecheck；真机系统权限状态未验证。 |
| A11 | 通过（代码/逻辑 harness 层） | 版本/SHA-256 封装、白名单设置、Keychain/配对/日志排除、会话/记忆/目标/插件/沙箱恢复；88 checks；Xcode XCTest 与文件选择器未跑。 |
| A12 | 通过（代码/Linux driver+typecheck 层） | 级别/来源/日期/搜索、脱敏导出、清理、2MB×5 轮转与审计保留；driver checks 通过；模拟器 XCTest 未跑。 |
| A13 | 通过（提交/推送层） | 最终 IPA、哈希、元数据与 `verify-ipa.sh` 证据齐全；终审核对 GitHub 与 Gitee 的 `refs/heads/pokimuse` 均已指向 `08697a10475ff01f691e6f5ebd528a768664862f`（终审期间先见 GitHub 更新，随后确认 Gitee 同步完成）。真机未验证项继续保留。 |
| A14 | 通过（审计与协作层） | 计划 14 并发（≤15），独立 auditor 完成基线、阶段二与最终提交终审；终审更新后的审计文档需随后续文档提交推送双远端以入库。 |

### 6.5 终审签署与未完成动作

- **可以提交/推送 `08697a1`**；无必须修复的代码问题。必须仍如实保留上列 P2、未执行 XCTest/真机验证与延期范围。
- 终审确认 GitHub 与 Gitee 的 `refs/heads/pokimuse` 均已到达 `08697a10475ff01f691e6f5ebd528a768664862f`，A13 双远端同提交条件满足。
- 终审后仅修改本审计文档，工作树保留一个待提交文件；请将本次审计终审作为后续文档小提交同步到 GitHub 与 Gitee，并把两端 `refs/heads/pokimuse` 再次核对到同一新提交（该提交不改代码与 IPA）。
