# PokiMuse 项目维度审计：中继移除（MCP Relay + Muse Relay）

- 审计者：p1-project-audit（项目维度审计，非逐行代码审计）
- 快照时间：2026-12-21 01:30 (+08:00)
- 仓库：`D:\workspaces\deepseekworkspace\pokimuse`，分支 `pokimuse`，HEAD `f5ffdaf`（0.3.3-alpha 发布文档提交）
- 版本：0.3.3-alpha
- 只读审计：是。本次唯一写入的文件就是本报告。
- 依据：lead 的审计任务消息（中继移除、迁移、架构、验收、交付、风险六个维度）。

## 0. 方法与限制

1. **任务卡 v4 已收到（要点）**：lead 在审计过程中发来 `G1-G8 / C1-C8 / A1-A6` 的确认版要点（不是完整原文）。§5 已按要点补齐逐条矩阵；若要点与原文有差异，以原文为准。
2. **未编译、未跑测试**：本机没有 Swift/Xcode 可执行（WSL `which swift` 无结果），且任务明确要求不跑 `xcodebuild`。所有结论为静态证据（源码、diff、git、文档）；`PokiTests` 未运行。
3. **i1-crossmode-core 正在写文件**：审计期间 `CrossModeAccess.swift`、`CrossModeAccessTests.swift`、`Harness.swift`、`ChatModel.swift`、`AppModel.swift` 在 01:00-01:30 之间出现或变动。对这些文件只做结构记录，不下最终结论（§7）。
4. **工作树是移动目标**：本报告是 01:30 的快照；之后的变化不在审计范围内。

## 1. 结论摘要

- **App 侧的 MCP Relay 与 Muse Relay 已移除**：设置入口、权限行、深链、状态模型、探针、Muse 远程 WebView 加载路径、PokiCore 的 `RelayClient` 都已删除。静态引用检查未发现已删除 API 在 App target 中的残留引用。
- **迁移与数据保留设计合理**：`RelayRemoval` 在 `LiveCore.init` 后台执行，先把旧 `relay.ed25519` 迁移为 `localLink.ed25519`，再清 3 个 defaults 键与 `relay.secrets`；聊天/会话与其他设置不被触碰。幂等，有 4 条单测。
- **仍有 3 个迁移边界问题（P2）**：Keychain 删除失败不可见、迁移失败无恢复路径、`FirstRun` 的旧版本痕迹列表删掉了 relay 键。
- **架构方向变清晰，但留下新的空洞**：PokiCore 从“客户端 + 服务端”变成纯服务端，`LocalLink` 拥有传输；但 `docs/ios-core.md` 仍是完整中继规范，`RelayCheck` 包已不可编译，本地化/注释仍是旧叙事。
- **验收结论（任务卡 v4）**：G1/G5/G8 与 C6 静态通过；G2/G3/G4/G7、C1/C2 待代码审计；G6/A4 项目审计已完成、代码审计未见；C5/A2/A5/A6 的构建、测试、IPA、双远端为“进行中/待证据”；A5 的文档同步未完成（P1-3）。
- **风险计数（快照）**：**P0 = 0**（未发现已确认 P0；未编译，不能排除编译错误），**实质 P1 = 2**（P1-3 文档、P1-4 RelayCheck），**P2 = 12**。提交/构建/测试/双远端、Auto 双向与代码审计按任务卡 v4 标为“进行中/待证据”，不计失败。

## 2. 中继移除完整性

### 2.1 App 内（已移除，静态通过）

| 面 | 证据 | 结论 |
|---|---|---|
| Settings 主页 / Relay 页 / Connector 详情 / QR | `SettingsView.swift` diff：删除 `SettingsRoute.relay`、`.connector`、`RelayView`、`ConnectorDetail`、`QRCode`；Swift 中 `"MCP Relay"`、`"Relay Address"`、`"Agents and Relay"`、`"Use This Relay?"` 引用均为 0 | 已移除 |
| External Connections 页 | `PokiDetailsView.swift:1348-1361` 只剩 `ComputersSection()`；`AgentsAndRelayView` 改名 `ExternalConnectionsView` | 已移除（只剩 Computers） |
| 权限中心 | `PermissionsCenter.swift`：`PermissionsRelay`、`.relay` item 删除；网络分组只剩 `localNetwork`、`loopback`；`r1brelayuiTests.swift:6-15` 断言 | 已移除 |
| 深链 | `AppModel.open(link:)` 删除 `poki://setup?relay=` 分支；`PokiApp.swift` 删除 `poki://connector`；`AppModelTests.swift:2559-2564` 断言 relay 链接不改变状态也不弹窗 | 已移除 |
| 状态 / 探针 / 健康 | `RelayStatus`、`PermissionsRelay`、`Health.relay*`、`SetupIssueHint.relayIssue` 删除；`CoreBridge.ShellEvent.relay` 删除 | 已移除 |
| Muse relay | `ModeController` 删除 `relayURL`、`relayStatus`、`relayInputProblem`、`setRelayURL`、`probeRelay`、`remoteWebURL`；`ModeModels` 删除 `RelayAddressRules/RelayHealth/RelayConnection/RelayProbeOutcome`；`MuseWebView` 删除 `remoteURL` | 已移除 |
| PokiCore | `Relay.swift` 删除（284 行）：`RelayAddress`、`RelayClient`、`URLSessionWebSocketFactory`、`RelayState`；`CoreHost.accessHashes/approveConnection` 删除；`Computer.answerBy/approvalHold` 删除；`RelaySoakTests.swift` 删除 | 已移除 |
| 协议命名（有意保留） | `RelayKey`（`Core.swift:180`）、`RelayRequest`（`Core.swift:372`）、`RelayResponse`（`Core.swift:385`）、`LocalLink.swift:63,87`；lead 明确说明这是有意的命名残留 | 保留，符合预期 |

### 2.2 非 App 范围（保留，符合 lead 范围）

- `deploy/cf-relay/`：Cloudflare Worker 中继服务端仍在。
- `desktop/`：Poki Setup 的 relay 部署/更新代码仍在。
- `third_party/nanoMuse/`：上游 Muse Web/Cloud 代码仍在。
- `muse/`：nanoMuse 的 Python agent/relay/hub/Web 启动脚本仍在（`README.md:36-37,62` 仍宣传 `muse-up.sh relay 8787`）。
- `docs/HANDOFF-standalone.md`、`CHANGELOG.md` 等历史文档仍在描述中继（历史记录，不应改写）。

如果用户说的“彻底移除”是仓库级（包括 Worker、桌面端和 `muse/`），那不在本次 App 范围；需 lead 另立任务。

### 2.3 未清理的 App 侧残留

- **文档**：`docs/ios-core.md` 仍是完整中继规范（§3-5、§37-111、§115-117）；`README.md:11,36-37,62` 仍把 Muse Relay 当功能。
- **本地化**：`Localizable.xcstrings` 有 45 条 relay 相关条目；其中至少 5 条已证明无 Swift 引用（`"MCP Relay"`、`"Relay Address"`、`"Use This Relay?"`、`"Agents and Relay"`、relay footer 文案）。
- **注释/命名**：约 10 处注释仍写“relay”（见 P2-5）。
- **RelayCheck 包**：仍引用已删除 API（P1-4）。

## 3. 迁移与数据安全

### 3.1 实现与调用位置

- `RelayRemoval.run` 只在 `LiveCore.init` 调用：`LiveCore.swift:17-22`（先 `RelayRemoval.run(storage:)`，再 `host.use(storage:)`）。
- `RelayRemoval` 实现在 `RelayIdentity.swift:36-69`：
  - `defaultsKeys = ["relayAddress", "relayEnabled", "pokimuse.muse.relayURL"]`（第 39 行）
  - `keychainAccounts = ["relay.ed25519", "relay.secrets"]`（第 41 行）
  - 串行后台队列 `nz.zheha.poki.relay-removal`（第 42 行）
  - `run`：有旧设置或未 done 才入队（第 46-51 行）
  - `clean`：删除 defaults 键 → 加载/迁移 `LocalLinkKey` → 删除旧 Keychain 项 → 成功后写 `relayRemoval.done`（第 56-69 行）

### 3.2 幂等性与失败处理

- **幂等**：`clean` 不检查 doneKey，重复执行无副作用；`run` 用 `hasSettings || !doneKey` 作为门槛。测试 `r2relaycoreTests.swift:36-47`（连续 clean 两次保留同一 key）、`:49-63`（后台 run 后 doneKey 置位）。
- **失败处理只覆盖一半**：`clean` 只在 `LocalLinkKey.load` 抛错时返回 false；`Keychain.delete` 是 `try?` 最佳努力（`RelayIdentity.swift:114-116`），`Keychain.remove` 的失败被吞掉（第 243-249 行）。因此**即使 `relay.secrets`/`relay.ed25519` 删除失败，`doneKey` 仍会被置 true，下次启动不会再试**。第 54 行的注释“Returns false when the Keychain could not be read or written; the next launch tries again”与实现不完全一致（P2-1）。
- **迁移失败**：若旧 Keychain 项因重签/权限组变化返回 `errSecMissingEntitlement`，或数据损坏，`LocalLinkKey.load` 会一直抛错；`doneKey` 不会置位，但也没有“删除坏项、生成新 key、告知用户”的恢复路径，local link 会一直不可用（P2-2）。

### 3.3 数据保留与升级路径

- **会话/聊天保留**：`clean` 只动 3 个 defaults 键与 2 个 Keychain account；不触碰 `SessionStore` 目录或聊天数据。`r2relaycoreTests.swift:27-28` 断言 `chat.provider`、`chat.installationID` 保留。
- **Keychain 处理合理**：旧 relay key 与 local link 是同一个 Ed25519 身份，迁移后已信任的电脑仍认这台手机（`r2relaycoreTests.swift:31-33`）；`relay.secrets` 随中继一起删除。
- **旧备份恢复**：`SettingsVault` 的保留键已去掉 relay（`SettingsVault.swift` 第 12 行附近），`r2relaycoreTests.swift:65-89` 证明旧 backup 里的 relay 键不会写回；`BackupSettingsPolicy` 仍以 `relay` 前缀拒绝整包恢复。即使旧备份把键写回，`RelayRemoval.run` 的 `hasSettings` 会再次触发清理。
- **未发现聊天/会话数据丢失路径**。刻意删除的是 `relay.secrets`（外部 MCP client 的 connector secrets）与旧 relay key 副本；中继已不存在，这些 secrets 已无可用服务，但应在 Release 说明中写明“外部 MCP 连接需要重新建立”。
- **FirstRun 分类**：`FirstRun.swift:12` 从“旧版本痕迹”列表删掉了 `relayAddress`/`relayEnabled`。只靠 relay 设置存在过的旧安装可能被当成全新安装，影响 What's New 与听写按钮默认值（`WhatsNew.swift:264`、`ChatView.swift:2395`），不丢数据（P2-3）。

## 4. 架构影响

### 4.1 变清晰的部分

- `PokiCore` 不再向外拨号：`RelayClient` 删除后，它只保留 MCP `handle` 与 `LocalLink` 服务端；出站 WebSocket 的职责回到传输层。
- `LocalLink` 现在同时定义 `WebSocketConnection`（`LocalLink.swift:7`）与 `base32`（第 14 行），依赖方向更单一。
- App 侧身份与清理集中到 `LocalLinkKey` / `RelayRemoval`；`AppCoreHost.signingKey()` 只从 storage 读 key（`LiveCore.swift:226-233`）。
- 权限模型更准确：Relay 权限行删除后，网络分组只剩“本地网络”和“loopback”，与仅剩的本地连接路径一致。

### 4.2 新的空洞 / 边界

- **文档与实现相反**：`docs/ios-core.md` 的接口 1（Relay frames）已不存在，却仍是 PokiCore 的核心规范；`README.md` 仍把 Muse Relay 当卖点。
- **RelayCheck 成为孤儿**：包依赖 PokiCore，却引用被删的 `RelayAddress`、`CoreEvent.relay`、`core.start(relay:)`、`core.stop()`。
- **命名债**：`RelayKey`/`RelayRequest`/`RelayResponse`（有意保留）、`RelayIdentity.swift` 这个文件名现在装的是 `LocalLinkKey` + `RelayRemoval` + `Keychain` + `PokiStorage`。
- **SessionStore 扩展点**：`connectorAgent`（`SessionStore.swift:517`，使用于 `:993`）在 App 中已没有赋值方，只有测试还设置它。
- **External Connections 页**：只剩 Computers 是合理的（本地 USB/Wi-Fi 是唯一外部路径），但 `ComputersSection` 为空时整页空白，且 Safety & Access 的入口行不再显示任何状态/数量（`PokiDetailsView.swift:140`）。建议加 footer/空态说明（P2-8）。
- **Muse Web 预览栈**：`MuseWebView` 在 App 中已无实例化点（grep 只有定义与测试），`MuseStatic` 资源仍打包，并且其中包含上游 nanoMuse 的 Cloud/Account UI 文案。它是此前退役 Web 预览的遗留，不是本次中继移除造成的，但与“移除 Muse relay”后的产品叙事不一致（P2-11）。
- **`HostTool.timeLeft`**：`answerBy` 删除后，`Core.swift:1073` 固定传 `nil`，该参数已成死扩展点（P2-9）。
- **单例/存储边界**：`ComputerAccess.shared` 与 `LocalComputers.trusted` 仍直接使用 `UserDefaults.standard`，而其他设置走注入的 `PokiStorage`。这是既有的测试隔离问题，中继移除没有改变它，但会让“迁移是否保留数据”的单测覆盖不到 Computers 列表。

## 5. 验收矩阵

### 5.1 任务卡 G1-G8 / C1-C8 / A1-A6（按 v4 要点）

任务卡 v4 的完整原文未下发，以下是 lead 消息中的确认版要点。判定以 01:30 快照证据为准；构建、测试、推送、Auto 双向、代码审计等正在进行的项标为“进行中/待证据”，不据此判失败。

| 项 | 判定 | 证据与说明 |
|---|---|---|
| G1 彻底移除两个中继（入口/开关/权限行/地址身份存储/调用代码/测试） | **App 侧静态满足** | Settings、External Connections、权限行、深链、状态探针、Muse 远程 WebView 均已删；`RelayRemoval` 清 3 个 defaults + 2 个 Keychain account；`Relay.swift` 与 `RelaySoakTests` 已删（§2.1）。仓库级仍保留 `deploy/cf-relay`、`desktop`、`muse/`、`third_party`（按 lead 范围非 App）；`RelayCheck` 已坏（P1-4）。 |
| G2 Auto 下 Muse↔Poki 同轮双向并呈现效果 | **进行中/待证据** | `CrossModeAccess.swift`、`CrossModeAccessTests.swift`、`Harness.swift` 的 `crossMode`、`ChatModel` 的 `turnAccess/loopAccess` 已在工作树出现；i1 仍在运行。本审计不下结论，见 §7。 |
| G3 双向调用、能力进入对方核心 | **进行中/待代码审计** | `Harness.swift:291-325` 在 crossMode 时把 Muse 工具说明并入 Poki 提示；`CrossModeAccess` 按 domain 分类工具；`ChatModel.swift:404-411,877,1004,1214,1552-1560` 固定每轮 access。需验证 Muse 轮也能拿到手机工具、Poki 轮也能拿到沙箱工具，且不止提示词层。 |
| G4 只在 iOS App 的两套工具与执行层之间，不接 Python 后端、不共享上下文 | **进行中/待代码审计** | 结构上只涉及 Swift `Harness`/`ChatModel`/`CrossModeAccess`/`MuseSandboxTools`；未见 Python 后端接线。需验证上下文/会话状态不互通（固定 Muse 仍走 `museSandboxInstructions`）。 |
| G5 迁移清理旧配置、保留聊天会话 | **静态满足** | `RelayRemoval`（`RelayIdentity.swift:36-69`）在 `LiveCore.swift:21` 后台执行；只动 3 defaults + 2 Keychain；`r2relaycoreTests` 4 条；chat 键保留。边界 P2-1/P2-2/P2-3。 |
| G6 多智能体，至少 1 项目审计 + 1 代码审计 | **部分进行中** | 项目审计 = 本报告；代码审计智能体在 01:20 agent 树中不存在，也无 2026-12-21 代码审计产物。需派发或确认由谁承担。 |
| G7 双向渗透核心 | **进行中/待代码审计** | 与 G2/G3 同一批文件；`CrossModeAccess.isCrossMode` 仅 Auto 为 true。需验证工具声明、执行、审批、loop 缓存四层都贯通。 |
| G8 两个中继按彻底移除执行 | **App 侧静态满足** | 同 G1；MCP Relay 与 Muse Relay 的客户端、UI、存储身份均已删除。非 App 的 Worker/桌面/Python 中继按 lead 范围保留。 |
| C1 固定 Poki/Muse 严格隔离，仅 Auto 放开双向 | **待代码审计** | `CrossModeAccess` 值逻辑规定固定 preference 只开自己的域；`Harness` 固定 Muse 仍走 `museSandboxInstructions`；测试存在但未运行。必须审实际执行门控，不能只看值逻辑。 |
| C2 保留审批与执行记录、不得绕过门控 | **部分可核实** | 中继移除未删审批/执行记录；`Computer.act` 仍走 approvals（`answerBy` 删除后回到 `config.approvalWait` 完整等待）；LocalLink 保留 owner consent。Cross-mode 是否绕过门控待代码审计；无测试运行证据。 |
| C3 参考 nanoMuse/poki/现有代码，不做无依据重构 | **基本满足（静态）** | diff 以删除为主（400 insertions / 2611 deletions），保留 `RelayKey/RelayRequest/RelayResponse` 协议名；未见无关模块改写。`RelayCheck` 坏包与文档未同步属收口不完整。 |
| C4 并发≤15、写作用域不重叠 | **部分可核实** | 01:20 agent 树 running=2（≤15）；共享任务板为空，无法核对写作用域分派记录。若 lead 在任务板外分派，本审计看不到。 |
| C5 验证 parse/l10n/WSL 构建/IPA 校验，未验证如实记录 | **进行中/待证据** | 本审计未编译、未跑测试，WSL 无 swift；`dist/` 最新 0.3.3-alpha IPA 早于改动。需构建方补日志；本报告已如实记录未验证项。 |
| C6 不泄露 token、迁移不丢会话 | **静态通过** | `RelayRemoval` 只清 relay 键/Keychain；`NSLog` 不含地址或 secret；`r2` 断言 chat 键保留；备份策略仍拒绝 relay 前缀。边界：Keychain 删除失败不可见（P2-1）；`relay.secrets` 被刻意删除，外部 MCP 连接需重建。 |
| C7 按 Q1 推送双远端 | **进行中/待证据** | Gitee `pokimuse` = `f793231`，本地/GitHub = `f5ffdaf`；Gitee 仓库 1267MB > 1024MB（`IMPLEMENTATION-0.3.3-alpha.md:71`）。本次改动未提交，推送前需 lead 决定配额处理。 |
| C8 (v4 要点未给出) | **无法验证** | lead 的 v4 要点只列到 C7；原任务消息提到 C1-C8。请补 C8 原文。 |
| A1 无中继残留且迁移保留数据 | **App 侧静态满足，待运行证据** | §2.1；`RelayRemoval`；`r2` 测试；非 App 中继与 RelayCheck 例外。未跑 XCTest，IPA 未构建。 |
| A2 Auto 双向有可运行测试/证据 | **进行中/待证据** | `CrossModeAccessTests.swift` 已出现；无运行日志。i1 收口后需给出测试命令与输出。 |
| A3 固定模式隔离回归通过 | **进行中/待证据** | `CrossModeAccess` 值逻辑 + 既有 `ChatModel` 隔离分支；测试未运行。需回归矩阵（Poki 固定 / Muse 固定 / Auto 两方向）。 |
| A4 项目审计与代码审计各至少 1 个独立智能体、终审 P0=0/P1=0 或如实记录 | **部分** | 项目审计完成（本报告）；代码审计未见；本报告 P0=0、实质 P1=2，已如实记录。代码审计后可更新终审。 |
| A5 构建成功、IPA 可校验、文档更新 | **构建/IPA：进行中/待证据；文档：未更新（P1-3）** | 无本次构建日志与新 IPA；无 docs 改动，`docs/ios-core.md` 仍是中继规范。构建进行中，不据此判失败。 |
| A6 提交并推送 GitHub 与 Gitee | **进行中/待证据** | 改动未提交；HEAD 只在 GitHub，Gitee 落后（C7）。 |

### 5.2 可核实维度

| 维度 | 证据 | 判定 |
|---|---|---|
| App 内中继入口/存储/权限/深链 | §2.1 的 grep 与 diff；`r1brelayuiTests`、`r3muserelayTests`、`AppModelTests:2559` | **静态通过** |
| 有意的协议命名 | `RelayKey`/`RelayRequest`/`RelayResponse` 仍在 `Core.swift`/`LocalLink.swift` | **通过（按 lead 定义）** |
| 非 App 范围 | `deploy/cf-relay`、`desktop`、`third_party`、`muse/` 仍有 relay | **保留，符合 lead 范围** |
| 旧配置迁移清理 | `RelayRemoval` + `r2relaycoreTests` | **静态通过，有 P2 边界** |
| 保留会话/聊天 | 清理只动 3 defaults + 2 Keychain account；测试断言 chat 键保留 | **通过（静态）** |
| 旧安装升级路径 | 幂等、doneKey、旧备份不回写 | **静态通过，有 P2 风险** |
| 模块边界/依赖方向 | `RelayClient` 删除；`LocalLink` 拥有传输 | **改善** |
| 单例/权限模型 | 权限行删除；`ComputerAccess.shared`/standard defaults 仍在 | **部分** |
| External Connections 只剩 Computers | `PokiDetailsView.swift:1348-1361` | **合理，但缺空态/状态（P2）** |
| 文档/README/AGENTS 同步 | 无任何 docs 改动；`docs/ios-core.md` 仍是中继规范 | **未满足（P1）** |
| Auto 双向调用 | i1 正在实现；`CrossModeAccess.swift`/`CrossModeAccessTests.swift` 已出现 | **无法验证（待代码审计）** |
| 固定模式严格隔离 | i1 正在实现；`Harness` 已有 crossMode 分支 | **无法验证（待代码审计）** |
| 多智能体（项目+代码审计） | 项目审计=本报告；agent 树中没有代码审计智能体，也无代码审计产物 | **部分进行中（G6/A4，待证据）** |
| 测试证据 | 新增 `r1b/r2/r3`、`CrossModeAccessTests`；无运行记录 | **进行中/待证据（A2/A3/C5）** |
| 构建证据 | `dist/` 最新是 `PokiMuse-0.3.3-alpha.ipa`（21:34），早于本次改动；无新日志 | **进行中/待证据（A5）** |
| 双远端推送 | Gitee `pokimuse` = `f793231`，本地/GitHub = `f5ffdaf` | **进行中/待证据（C7/A6）** |
| Gitee 配额 | `1267MB > 1024MB`（`IMPLEMENTATION-0.3.3-alpha.md:71`） | **外部限制，需决策** |

## 6. P0 / P1 / P2 清单

### P0（0）

- 未发现已确认的 P0。**边界**：本环境不能编译，若 `xcodebuild` 后发现编译错误或启动崩溃，应升级为 P0。

### P1（2）

**P1-3 文档未同步，且与实现矛盾**
- 证据：本次无任何 docs 改动；`docs/ios-core.md:3-5,8,25,37-111,115-117` 仍是完整中继规范；`README.md:11,36-37,62` 仍宣传 Muse Relay；`AGENTS.md:12,18,80,88` 仍列 RelayCheck 和 `deploy/cf-relay` 测试；`docs/device-test-checklist.md:72-86` 仍有中继测试步骤；`docs/agent-install.md:59-60` 仍有 Relay 安装步骤。
- 影响：后续开发者/测试会按已不存在的架构工作。
- 建议：把 `docs/ios-core.md` 的第 1 节标为历史并重写为 LocalLink/本地连接规范；README 去掉 Muse Relay；AGENTS/device-test/agent-install 同步；在新版本说明中记录中继移除。

**P1-4 RelayCheck 包已不可编译**
- 证据：`native/ios/RelayCheck/Sources/relay-check/main.swift:10` 使用 `RelayAddress`，`:30` 实现 `accessHashes()`，`:45` 匹配 `CoreEvent.relay`，`:54-59` 调用 `core.start(relay:)`/`core.stop()`；`Package.swift:10` 依赖本地 `PokiCore`。这些 API 已在本次移除中删除（`Relay.swift` 删除、`Core.swift` diff）。
- 影响：`swift build --package-path native/ios/RelayCheck` 必失败；`AGENTS.md:12` 仍把它列为仓库的 Swift 包。
- 建议：删除 RelayCheck，或改写为 LocalLink 检查工具（连本机 iPhone 的 `_poki._tcp`），并同步 AGENTS。

### 进行中 / 待证据（任务卡 v4，不计失败）

| 项 | 当前证据 | 下一步 |
|---|---|---|
| 提交/构建/测试（C5、A2、A5） | 54 paths 未提交；HEAD `f5ffdaf`；`dist/` 最新 0.3.3-alpha（21:34）；无本次 XCTest/构建日志 | 构建方跑 WSL 构建与 `PokiTests` 并保存日志；提交 |
| 双远端推送（C7、A6） | Gitee `f793231` vs 本地/GitHub `f5ffdaf`；Gitee 1267MB>1024MB | lead 决定配额处理后再推 |
| Auto 双向（G2/G3/G7、C1、A2/A3） | i1 正在实现；`CrossModeAccess`/`Harness`/`ChatModel` 在工作树变化 | i1 收口后由代码审计验证 |
| 代码审计智能体（G6、A4） | 01:20 agent 树无代码审计智能体；无 2026-12-21 代码审计产物 | lead 派发 |
| IPA/文档（A5） | 无新 IPA；docs 未改 | 构建 + 文档同步 |

### P2（12）

**P2-1 Keychain 删除失败不可见，doneKey 仍会置位**
- 证据：`RelayIdentity.swift:61-66`（clean 只看 `complete`）、`:114-116`（`Keychain.delete` 用 `try?`）、`:243-249`（`remove` 会抛错）。
- 建议：让 `Keychain.remove` 的返回值参与 `complete`；失败时不写 doneKey，并在日志里记录 account（不含 secret）。

**P2-2 旧 key 不可读/损坏时没有恢复路径**
- 证据：`RelayIdentity.swift:14-29`（`load` 直接抛）、`:60-63`（catch 后仅不置 doneKey）。
- 建议：区分 `errSecMissingEntitlement`/数据损坏：保留备份、删除坏项、生成新 key，并在 UI/日志告知需要重新信任电脑。

**P2-3 FirstRun 旧版本痕迹列表删掉了 relay 键**
- 证据：`FirstRun.swift:12`；使用点 `WhatsNew.swift:264`、`ChatView.swift:2395`。
- 影响：只靠 relay 设置存在过的旧安装可能被误判为全新安装（What's New 跳过、听写按钮默认隐藏），不丢数据。
- 建议：保留 `relayRemoval.done` 或旧 relay 键之一作为“曾经安装过”的痕迹，或在 `RelayRemoval` 运行时写一个迁移标记。

**P2-4 本地化目录残留 45 条 relay 条目**
- 证据：`Localizable.xcstrings` 中 45 个 relay 相关 key；至少 5 条已证明无 Swift 引用：`"MCP Relay"`（:23975）、`"Relay Address"`（:37882）、`"Use This Relay?"`（:53085）、`"Agents and Relay"`（:5526）、`"Relay"`（:37866）。
- 建议：用 `xcstrings` 工具或脚本扫一遍未引用 key，删除中继专属文案；保留 Backup 说明中仍有意义的“relay identity”措辞或改写。

**P2-5 注释与文件名仍是旧中继叙事**
- 证据：`BackgroundKeeper.swift:5`、`ComputerAccess.swift:9,77`、`ApprovalNotice.swift:126`、`ModelKeys.swift:328`、`QuickFixes.swift:8`、`VoiceModel.swift:9,1024`、`PokiSettingsKit.swift:73,211`、`project-base.yml:85`、`PokiCore/JSON.swift:6`、`PokiCore/Routines.swift:7`；`RelayIdentity.swift` 文件名已不匹配内容；`HealthRelayLoopbackTests.swift` 文件名仍含 Relay（类已改名 HealthLoopbackTests）；`r1b/r2/r3` 测试文件名全小写，与仓库 PascalCase 不一致。
- 建议：一次机械清理；`RelayIdentity.swift` 可改名为 `LocalLinkIdentity.swift` 或 `Keychain.swift`。

**P2-6 SessionStore.connectorAgent 在 App 中已成死扩展点**
- 证据：`SessionStore.swift:517` 定义、`:993` 使用；`AppModel` 中原来的赋值已删除；只有 `AgentConversationTests.swift:194` 还设置它。
- 建议：删除该闭包，或改为由 LocalLink 提供 computer 名称。

**P2-7 askToConnect 的 connector 参数现在总是显示“a connector”**
- 证据：`AppModel.swift:1338-1340` 接收 `connector` 但固定 `name = "a connector"`；`PokiApp.swift:478` 把它显示给用户；`ApprovalNotice.swift:132` 同样使用。
- 建议：显示 `local:<computer id>` 对应的电脑名（`LocalComputers.trusted`），或删除该参数并简化文案。

**P2-8 External Connections 页缺少空态与状态**
- 证据：`PokiDetailsView.swift:1348-1361` 只有 `ComputersSection()`；`ComputerAccess.swift:78-101` 在列表为空时不渲染任何 Section；`:140` 的入口行不再显示 value。
- 建议：加 footer（“Computers running Poki MCP connect over USB or Wi-Fi…”）与空态；入口行显示计算机数量或“None yet”。

**P2-9 删除后的死代码：accessHashes 与 timeLeft**
- 证据：`accessHashes()` 仍在 `poki-core-mac/main.swift:28`、`poki-sim-check/main.swift:16`、`ios-gym/check/main.swift:72`、`Fakes.swift:166` 等实现（协议已不要求）；`HostTool.timeLeft`（`Core.swift:306,316-317`）唯一调用点 `Core.swift:1073` 固定传 `nil`。
- 建议：删除多余实现；timeLeft 要么删除，要么在 LocalLink 请求截止时间里恢复语义。

**P2-10 Auto 的启发式在模型不可用时永远选 Poki**
- 证据：`ModeModels.swift:189-207` `heuristic()` 固定 `.poki`；`PokimuseModesTests` 已改为断言 Poki。
- 影响：没有模型时 Auto 永远不会进入 Muse；对偏好 Muse 的用户是体验回退。
- 建议：把 Muse 沙箱就绪/已安装作为确定性信号，或在 UI 说明“模型不可用时回退 Poki”。

**P2-11 Muse Web 预览栈是死代码，且仍打包上游 Cloud/Account UI**
- 证据：`MuseWebView` 在 App 中无实例化点（grep 只有定义与测试）；`MuseStatic/assets/*.js` 含 nanoMuse Cloud/Account/relay 文案；`MuseModeView` 已是原生 iSH 沙箱。
- 建议：确认是否还需要静态预览；若不需要，删除 `MuseWebView`/`MuseAssets`/`MuseStatic` 与相关测试，减小包体。若保留，加说明“上游 UI，仅离线展示”。

**P2-12 测试覆盖与稳定性缺口**
- 证据：`r1brelayuiTests.swift` 名为 relay UI，但只测 `PermissionsCatalog`，没有测 Settings/External Connections 页；`r2relaycoreTests` 未覆盖 Keychain 删除失败、并发 run、真实会话文件保留；`RelayRemoval.run` 在 `LiveCore.init` 异步入队，任何创建 `AppModel` 的测试都可能在队列完成前 `tearDown` 掉 isolated storage（潜在 flaky）。
- 建议：增加失败注入（mock Keychain）、并发/等待、会话目录保留用例；为 `RelayRemoval` 注入队列或提供 `runAndWait` 供测试。

## 7. 待代码审计（i1-crossmode-core）

以下只记录 01:30 的结构，不判正确性：

- 变动文件：`Poki/Modes/CrossModeAccess.swift`（新）、`PokiTests/CrossModeAccessTests.swift`（新）、`Poki/Chat/Harness/Harness.swift`、`Poki/Chat/ChatModel.swift`、`Poki/App/AppModel.swift`；`MuseSandboxTools.swift` 在快照时未变。
- `CrossModeAccess`：由 `preference`（保存的首页选择）与 `active`（本轮实际模式）推导 `allowsPhoneTools`/`allowsSandboxTools`；固定模式只开自己的域，Auto 两个域都开；`allows(toolName:)` 用 `MuseSandboxTools.handles` 分类。
- `Harness.swift:291-325`：`prompt(... crossMode: Bool = false)` 在 crossMode 时追加 Muse 沙箱工具说明，并保留 Poki 身份；固定 Muse 走 `museSandboxInstructions`。
- `ChatModel`：`turnAccess`/`loopAccess` 把一轮的工具域固定下来（`ChatModel.swift:404-411`），`prepareSend` 构造 `CrossModeAccess`（:877），提示词传 `crossMode`（:1004/:1214），`modelLoop` 以 `access` 作为缓存键的一部分（:1552-1560）。
- 代码审计应验证：固定 Poki 不得声明/执行沙箱工具；固定 Muse 不得声明/执行手机工具；Auto 必须支持先 Poki 后 Muse 与先 Muse 后 Poki；模式切换不得在轮中扩大权限；提示词身份不得混淆；loop 缓存不得复用另一 access 的工具集；测试矩阵是否覆盖四种组合；`CrossModeAccessTests` 是否真的断言工具声明与执行两层而不只是值逻辑。

## 8. 需要 lead 决策

1. 任务卡 v4 已收到；若能把完整原文补发，我可核对矩阵编号语义（当前按要点判定）。
2. Gitee：是否推送 `f5ffdaf`、如何处理 1267MB > 1024MB 配额，或接受 Gitee 暂时落后。
3. RelayCheck：删除还是改写为 LocalLink 检查工具。
4. 文档同步的范围与负责人（`docs/ios-core.md`、README、AGENTS、device-test-checklist、agent-install）。
5. 代码审计智能体何时派发、审 §7 的哪些点。
6. 用户说的“彻底移除”是否仅 App；若要仓库级移除 `deploy/cf-relay`、`desktop`、`muse/`，另立任务。
7. 是否在 0.3.3-alpha 发布说明之外新开版本说明/CHANGELOG 记录这次中继移除与外部 MCP 连接需重建。

## 9. 快照证据

```
HEAD                  f5ffdaf docs: record 0.3.3-alpha release assets and live update verification
branch                pokimuse
origin/pokimuse       f5ffdaf
gitee/pokimuse        f793231
working tree          54 paths = 48 tracked changes + 6 untracked
diff stat             48 files changed, 400 insertions(+), 2611 deletions(-)
dist latest           PokiMuse-0.3.3-alpha.ipa  82,049,837 B  2026-12-20 21:34
swift                 not found in WSL Ubuntu-22.04
```

未运行：`xcodebuild`、`swift test`、`npm test`、任何会写工作区的命令。