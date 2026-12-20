# E11 · 全局架构审计与裁决报告

- 仓库：`D:/workspaces/deepseekworkspace/pokimuse`（Windows 宿主，PowerShell 执行环境；iOS 构建在 WSL Ubuntu-22.04）
- 分支/基线：`pokimuse` @ `cefe12c`；版本 0.3.2-alpha
- 角色：排查组全局审计与裁决专家 E11
- 输入：`docs/merge/SWEEP-2026-12-20/` 下 E1–E10 十份独立报告（共 135 条原始发现）
- 方法：先独立读代码做架构审计，再逐条汇总 10 份报告；按根因合并；对有分歧或高风险的条目回读源码核对。每条注明 `[已自查]`（我本人读了源码）、`[部分自查]`、`[采信报告]`（未独立复核）。
- 约束遵守：只读审计。本会话只写了本文件；未修改任何源码、测试、配置或既有文档；未运行 `xcodebuild`；未派子代理。

## 〇、结论速览

**架构结论（一句话）**：分层骨架是成立的（PokiCore → Linux/iSH → Modes → Chat → App 基本单向，没有严重循环依赖），真正的架构债集中在四点：**模式边界不是单一闸口**、**进程级单例承担对话级状态**、**信任按目录而不是按来源判定**、**同一规则在多处实现并已漂移**；再加上失败路径普遍静默、合并后缺少可验证的端到端门禁。

**去重定级结果**：

| 级别 | 数量 | 说明 |
| --- | --- | --- |
| P0 | 1 | 仅 GA-001（JIT 崩溃处理器偏移错误） |
| P1 | 18 | 其中 5 条是跨报告合并项 |
| P2 | 104 | 其中 6 条是跨报告合并项，1 条由 P1 下调（GA-123） |
| 合计 | 123 | 原始 135 条，按根因合并减少 12 条 |

**最关键的 5 条**：

1. **GA-001 (P0)** `ISHKernel.m` 的 JIT 崩溃处理器手写偏移与 `cpu-offsets.h` 不一致：guest 地址被写进 `excl_val2`、was_write 被写进 `segfault_addr`，并从错误的 `fiber_frame` 槽位读 SP 覆盖宿主栈指针 —— 崩溃恢复本身变成内存破坏。
2. **GA-004 (P1)** Muse 模式的边界只做在工具声明和 `performCall` 上，Split View 规划是绕开 `performCall` 的独立手机通道：Muse 下消息里出现两个应用名就会真实启动并操作 iPhone 应用，随后整轮必然半途失败。
3. **GA-002 / GA-003 (P1)** 记忆的信任边界按目录判定：沙箱可写的 `Documents/AgentBackup` 在启动时被当作 owner 的恢复导入（可伪造 owner 锁定内容），`skills import` 又能写入 owner 锁定的页并丢掉页 summary 与锁。
4. **GA-012 (P1)** 取消是会话级的，而所有 Muse 对话与终端共用 `muse-mode` 会话：一次 Stop 或一次任务取消会 SIGKILL 无关对话、终端里的长命令，写到一半的文件可能丢失。
5. **GA-005 (P1)** 地址与凭据分别解析：删除自定义 Provider 后，另一个 Provider 的 Bearer 会被发往旧 baseUrl。

**建议第一批修复（Batch 0）**：GA-001、GA-002、GA-003、GA-005、GA-006、GA-007、GA-008、GA-009、GA-010、GA-011、GA-012、GA-013、GA-014、GA-016。文件范围见 §2.6，已按文件切分以避免多个修复者写冲突。


---

## 一、独立架构审计（我自己的代码阅读）

### 1.1 模块划分与边界

规模实测（`[已自查]`，按行数统计）：

| 层 | 路径 | 规模 | 职责 |
| --- | --- | --- | --- |
| 核心包 | `native/ios/PokiCore/Sources` | 30 文件 / 约 22k 行 | 工具目录（look/do/status）、审批、runner、记忆与技能（`Routines.swift` 2417 行）、屏幕历史、FastVoice 安全护栏 |
| Linux/iSH | `native/ios-app/Poki/Linux` | 6 Swift + 3 ObjC/M / 约 3.3k 行 | `ISHKernel`（内核生命周期与信号）、`ISHShellExecutor`（进程执行）、`LinuxSandbox`（actor：生命周期/恢复/取消/截断）、`LinuxRootfsManager`、`LinuxFakefsMetadata`、`PokiFsRouter` |
| 模式 | `native/ios-app/Poki/Modes` | 16 文件 / 4.7k 行 | `ModeController`（全局模式）、`ModeModels`（路由规则）、`MuseSandboxTools`（工具声明+执行）、`MuseSandboxRuntime`（对话 UI 状态）、视图 |
| 对话 | `native/ios-app/Poki/Chat` | 72 文件 / 23.5k 行 | `ChatModel`/`PiLoop`/`Harness` 编排、模型选择、会话视图 |
| 语音 | `native/ios-app/Poki/Voice` | 34 文件 / 23.8k 行 | 实时/快速语音、转写、TTS、Codex 语音 |
| 应用 | `native/ios-app/Poki/App` | 23 文件 / 8.6k 行 | `AppModel`（3565 行）、根视图、图标、启动日志 |
| 后端 | `muse/` + `third_party/nanoMuse` | `muse/bin` 10 个脚本 + 上游 Python | 接入层：agent/relay/hub/Web UI/渠道/桌面壳 |

判断：

- **PokiCore 是最好的一条边界**：独立 SPM 包，App 单向依赖它，核心包不依赖 App 类型。但存在一处分层泄漏：`SkillStore.shared` 直接写死 App 的存储布局（`Application Support/Poki/agent-memory.json`、`Documents/AgentBackup`，`Routines.swift:632-641`，用 `#if os(iOS)` 包住）。核心包知道应用的目录结构，导致“核心可独立测试”的说法只在 Linux 上有条件成立。 `[已自查]`
- **Linux 层是质量最高的一层**：`LinuxSandbox` 是 actor，`PokiFsRouter` 是唯一的 guest↔host 映射权威，且有完整注释解释为什么必须阻断 backing store 的反向映射（否则 `do_execve("/bin/sh")` 会坏）。缺点是 `LinuxSandbox` 同时承担生命周期、恢复、取消、输出截断四个职责，且 `cancel` 粒度是 session。 `[已自查]`
- **Modes 层的状态模型有结构性问题**：`ModeController` 是全局可变的“当前模式”，`MuseSandboxRuntime` 是进程级单例，二者都不按对话或运行分区；`MuseSandboxTools.workspaceSession` 是一个常量字符串。详见 1.3。
- **Chat 是编排者，但 App 与 Chat 互相依赖**：`PokiApp` 持有 `ChatModel`（`PokiApp.swift:9,75`），`ChatModel` 又持有 `AppModel`（初始化参数是 `app:`）。二者无法独立测试，`AppModel`（3565 行）与 `ChatModel`（2827 行）都是 `@MainActor @Observable` 的 god object。 `[已自查]`
- **muse/ 是清晰的接入层**：上游代码保持原样，脚本与配置都在 `muse/` 下，默认 loopback、强制 token、校验解释器为根所有且非组/全局可写。这一层的设计纪律明显好于 iOS 侧。 `[已自查 muse/bin/_common.sh、muse/README.md]`


### 1.2 依赖方向与分层

实测的跨模块引用方向（`[已自查]`，按 `grep` 命中）：

| 起点 | 终点 | 结果 |
| --- | --- | --- |
| Linux | SessionStore / ChatModel | 0 命中 —— 底层不依赖上层，正确 |
| Modes | ChatModel | 2 命中，均为注释 —— 无真实反向依赖 |
| Modes | AppModel | 1 命中，为注释 |
| Chat | Modes（MuseSandboxTools / MuseSandboxRuntime / LinuxSandbox） | 10 + 7 + 1 命中 —— 上层编排下层，正确 |
| Chat | Plugins / SkillStore | 6 / 13 命中 |
| App | ChatModel | 8 命中（`PokiApp` 持有 chat、`AppModel` 读 `ChatModel.delegatedBusy`） |
| Chat | AppModel | 32 命中 |

结论：**没有严重的循环依赖**，但 `App ↔ Chat` 是双向的（App 创建并持有 Chat，Chat 又反过来读 App 的全局状态）。这不是错误，但它让“模式 / 工具 / 审批”这些横切规则无法收敛到单独一层，是 GA-004 这类绕过漏洞的结构性原因之一。

全局单例数量：App 内 `static let/var shared` 共 **43 处**（`[已自查]`：`PokiFsRouter`、`LinuxSandbox`、`LinuxRootfsManager`、`MuseSandboxRuntime`、`ModeController`、`PluginCenter`、`SessionFileRegistry`、`HistoryStore`、`AppLog`、`DevicePrivilege` 等），PokiCore 另有 `SkillStore.shared`。多数是合理的进程级服务（日志、文件系统路由），但 `ModeController`、`MuseSandboxRuntime`、`SessionStore` 属于“有对话语义却做成了全局单例”。

### 1.3 共享可变状态：多实例 / 多写者一致性

| 状态 | 写者 | 分区键 | 结论 |
| --- | --- | --- | --- |
| `ModeController.active` | `select()`、`applyActive()`、`finishAutoDecision()` | 无 | **三个写者语义不同**：`finishAutoDecision` 在 `preference == .auto` 时无条件覆盖 `active`（`ModeController.swift:294`），会把本轮刚路由好的模式改回去。这是 E3-F4 的根因。 `[已自查]` |
| `MuseSandboxRuntime`（activity / timeline / thinkingRunToken / currentTurnToken） | ChatModel、状态条、终端 View、执行链 View | 无（单槽） | **对话级状态做成进程级单例**：`activity` 只有一个槽，后开始的任务覆盖前者；`resetForStop()` 会给所有未结束的卡片盖结束时间戳，包括终端手动命令。这是 E3-F6/F7 的根因。 `[已自查 MuseSandboxRuntime.swift 全文件]` |
| `LinuxSandbox.inflight` / `cancelEpoch` | 所有 Muse 工具、终端、`ChatModel.stop`、任务取消处理器 | **session**（但只有 muse-mode 一个） | 名义上按会话隔离，实际上所有对话与终端共用一个会话：一次取消杀掉全部在途命令。GA-012。 `[已自查 LinuxSandbox.swift:604-606,685-687,718-736；ChatModel.swift:1825]` |
| `PluginCenter.shared.plugins` | `plugin_install`/`plugin_enable`、备份恢复、init | 无 | 只在 init 与备份时 `reload()`，外部改动后 UI 与工具读到旧状态；目录读失败时列表被清空。GA-075。 `[已自查 PokiMuseBackupLive.swift:177,197]` |
| `SkillStore.shared` | Muse 的 `skill_install`/`skill_remove`、聊天记忆工具、Memory 页、启动恢复导入 | 无 | 一把 `NSLock` 同时保护内存与磁盘 IO；错误在 `withFile` 被 `try?` 吞掉。GA-122。 `[已自查 Routines.swift:655-683]` |
| `SessionStore.shared` | 12 个模块（App、Sessions、Backup、Chat、Debug、Voice、Connect、Signing） | 无 | 全局会话库；写失败静默。GA-011。 `[已自查 SessionStore.swift:474-476]` |

```mermaid
flowchart TB
  subgraph shared[进程级共享状态]
    MC[ModeController.active]
    MSR[MuseSandboxRuntime]
    LS[LinuxSandbox session=muse-mode]
    PC[PluginCenter]
    SS[SessionStore]
    SK[SkillStore]
  end
  C1[对话 A] --> MC & MSR & LS & SS
  C2[对话 B / Duo companion / AskPoki / handoff] --> MC & MSR & LS & SS
  T[终端] --> MSR & LS
  V[语音] --> MC
  M[Muse 工具] --> PC & SK & LS
```


### 1.4 重复规则与漂移（同一规则多处实现）

这是本次审计里最系统性的一类问题。每条规则都有 2 个以上实现，且已经出现可证明的不一致：

| 规则 | 实现处 | 漂移证据 | GA |
| --- | --- | --- | --- |
| 工具动作白名单 | `Routines.swift:2435`、`Core.swift:865`、`ChatModel.swift:2178` | `write_page` 在前两处与第三处被接受，真正的提交处只放行 save/remember；一条被拒导致整批回滚 | GA-016 |
| 模式门控 | `Harness.toolSpecs(museOnly:)`、`ChatModel.performCall` 的 `museActive`、Split View 规划、`AppModel.runTool`（无门控）、`PhoneVoiceModeGate`（按 preference） | Split View 规划完全绕开；`runTool` 没有任何模式判断；语音按 preference 而非 active | GA-004、GA-049 |
| 路径约束 | App 内 8 个文件（`MuseSandboxTools` 12 处、`AppFileStore` 11、`SessionFileRegistry`、`SandboxPath`、`SandboxFileSystem`、`PokiFsRouter`、`MuseAssets`、`PokimuseUpdateLibrary`）+ PokiCore 中十余处 | 有的拒绝 `..`、有的解析符号链接、有的只做字符串前缀；`skill_install` 的目录分支检查对象与读取对象不一致 | GA-034、GA-118 |
| 版本号 | `VERSION`、`project-base.yml:25-26`、`build-ipa.sh:9,74`、User-Agent ×3、`WhatsNew.swift:38`、`AGENTS.md` | `VERSION=0.3.2-alpha`，而 What's New 目录是 0.5.0，AGENTS.md 也说 iOS 目标是 0.5.0 | GA-086、GA-119 |
| 模型选择 | `ModelKeys`、`ModelPicks`、`ModelCatalog`、`ModelUses`、`OpenCodeGoCatalog`、`OpenCodeGoRouting` | 同一个缓存键 `models.listed.custom.<id>` 有两个来源不同的写者；Fast Voice 显示 Chat 模型却运行 Go Voice 模型；Senses 的 Chat Model 标签早已失真 | GA-032、GA-060、GA-061 |
| 本地化 | String Catalog、`ModeCopy.text` 内联表、硬编码中文 | 74 处 `Text(verbatim:)` 含中文（Updates 41、历史详情 16、Muse 终端 10）；英文界面下 Muse 终端整页中文 | GA-052、GA-088 |
| 可读性 / 就绪判定 | `MuseSandboxRuntime.resolvedReadiness`、`LinuxSandboxHealthStore`、`LinuxRootfsManager.isInstalled`、状态条文案 | 状态条对任何 needsRelaunch 都显示“已自动修复”，即使 recovery 返回 repaired:false | （E2 跨范围线索 2，未单列 GA） |
| 会话目录名 | `PokiFsRouter.directoryName`（`PokiFsRouter.swift:481-490`）与 `SessionFileRegistry.sessionDirectoryName`（`SessionFileRegistry.swift:758-765`） | 两份等价实现，无共享 helper | （E2 可优化点 5，未单列 GA） |

### 1.5 跨模块契约

1. **工具声明 vs 实际执行 vs 提交白名单**：`Harness.toolSpecs` 声明、`MuseSandboxTools.perform` 执行、`Core.saveTaskMemories` 提交是三套独立代码。已证明的缺口：`write_page`（GA-016）、`historyInstructions` 忽略 `allowed`（GA-027）、`screen_history` 声明但说明被删。教训：需要“声明即能力”的单一注册表，而不是三处手写集合。
2. **模式 vs 工具集**：`museOnly` 只决定“声明什么”，`performCall` 决定“执行什么”，`AppModel.runTool` 什么都不决定。Split View 规划（`ChatModel.swift:1047-1104`）在 `performCall` 之外直接调用 `app.runTool`。这是 GA-004。
3. **Host 路径 vs guest 路径**：`PokiFsRouter` 是唯一映射权威，且明确保护 backing store；但所有调用方又各自做一遍约束（字符串前缀、`..` 检查、符号链接解析），彼此规则不同。`realHostPath` 只拒绝“在某目录之内”，不拒绝“是某目录的祖先”，因此 `/var/poki/app/Library/Application Support/Poki` 仍可到达 `LinuxRootfs` 与 `LinuxSessions` 的父目录（GA-034）。
4. **备份与恢复**：备份按节写入各存储，恢复不是原子的（先 `clearAll` 再导入，失败不回滚，merge 没有快照），而备份文件本身有 SHA-256 与格式版本校验 —— 读侧严谨、写侧不严谨。GA-010。
5. **更新与版本**：`BUILD-INFO` 以 `source://tag` 为键永久缓存，同一 tag 重新上传后不刷新；`PokimuseVersion` 的 `==` 与 `compare` 互相矛盾；版本号没有单一事实源。GA-086、GA-089、GA-091。
6. **记忆的信任来源**：`importData(by:)` 用 `by` 字符串表达信任级别，`isReserved(by)` 决定是否清除 locked/owner 元数据；而 `by: "restore"` 的来源文件位于沙箱可写目录。信任取决于调用方传的字符串，而不是数据来源。GA-002、GA-003。

### 1.6 架构级风险排序（按影响）

1. **手机操作没有单一闸口**（高）：Muse 隔离依赖每个调用方自觉。除 GA-004 外，语音（GA-049）、MacForward、AskPoki、外部 agent 都走 `AppModel.runTool`，那里没有任何模式判断。建议：在 `AppModel.runTool` 或 `LiveCore` 增加唯一的模式闸口，并让调用方只能经过它。
2. **会话级取消 + 单一共享会话**（高）：一次 Stop 的破坏面等于“本机所有 Muse 工作”。建议：按 command id / owner 取消，或每个对话与终端独立 session。GA-012。
3. **信任按目录而非来源判定**（高）：沙箱可写目录同时是 owner 信任输入的来源。建议：把“沙箱可写”与“owner 信任”在目录层面彻底分开，并给导入路径一个非 owner 身份。GA-002、GA-003。
4. **对话级状态放在进程级单例里**（中高）：`MuseSandboxRuntime` 与 `ModeController.active` 都是单槽全局态。建议：按 run/conversation 分区，或每个 ChatModel 持有实例。GA-047、GA-046。
5. **失败路径静默**（中高）：`SessionStore` 写失败、`SkillStore` 持久化失败、`ActionLog`、`LogCenter`、`PluginCenter.reload` 都是 `try?` + 无提示，把可诊断错误变成数据丢失。GA-011、GA-122、GA-069、GA-075。
6. **rootfs 变更与已启动内核没有互斥**（中高）：同一个文件里，`installAndValidateRootfsForBoot` 明确拒绝在运行中的内核下替换 rootfs，而 `reinstallRootfs` 的恢复路径却直接重装。GA-008。
7. **可验证性**：没有 guest 端到端测试，合并后的 Python/Node 套件没有 CI 入口，PokiUITests 从不运行。GA-019、GA-123、GA-099。
8. **版本 / 身份单一事实源缺失**（中）：GA-086、GA-119。
9. **死代码与打包体积**（低中）：`MuseWebView` 在生产代码零引用，但 `MuseStatic` 46 个文件 / 2,515,927 字节仍随 `project-base.yml:37-38` 打进包，`ModeController.remoteWebURL`/`bridgeConfigJSON` 只有测试在用；`libvdso.so.elf` 同样被打包但全仓无引用。建议删除或接线。
10. **god object 与可测性**（低中）：`VoiceModel` 6285 行、`AppModel` 3565 行、`ChatModel` 2827 行，均为 `@MainActor @Observable` 且混合状态、业务、持久化与网络。拆分是长期工程，但至少应把“模式/工具门控”抽成独立类型。

工作区附注：仓库根目录存在一个空目录 `CUsersstitchAppDataLocalTemppoki_real_verify`（`[已自查]`，未被 git 跟踪，全仓无文本引用）。它是 Windows 绝对路径被当成相对路径拼接后的产物，属于 Windows/POSIX 路径约定混用的痕迹，本身不影响代码，但印证了 §1.5 第 3 点的路径契约风险。


---

## 二、汇总、去重、定级与裁决

### 2.1 方法与合并规则

- 逐条读 10 份报告，共 135 条原始发现（E1 16、E2 17、E3 9、E4 13、E5 8、E6 15、E7 16、E8 17、E9 13、E10 11）。
- 合并规则：**同一根因、同一段代码**才算一条，保留全部来源 ID。只是“同一文件”或“同一主题”的不合并。
- 合并结果：11 组（P1 中 5 组，P2 中 6 组），共减少 12 条 → **123 条统一项**：P0 = 1、P1 = 18、P2 = 104。
- 编号按严重级别排序：GA-001 为 P0，GA-002…GA-019 为 P1，GA-020…GA-123 为 P2。
- 复核标记：`[已自查]` 我读过对应源码；`[部分自查]` 只验证了部分断言；`[采信]` 未独立复核，依赖专家报告的代码片段。

### 2.2 P0 与 P1 统一项（GA-001 … GA-019）

#### GA-001 · P0 · JIT 崩溃处理器使用过期的结构体偏移
- 位置：`native/ios-app/Poki/Linux/ISH/ISHKernel.m:283-286,308-313`；对照 `native/ish/include/ish/cpu-offsets.h:45,51,53-54`
- 来源：E2-F1
- 根因：`struct cpu_state` 加入 `excl_val2`（偏移 832）后，`segfault_addr`/`segfault_was_write` 后移到 840/848；`fiber_frame` 的 `jit_exit_sp` 在 936。`ISHKernel.m` 仍写着 832/840/920。JIT 生成的 gadget 用的是宏（写入 840/848），处理器用的是旧常量。
- 影响面：任何在 JIT 代码中发生 SIGSEGV/SIGBUS 的路径（并发 CoW 导致的陈旧 TLB 指针正是该处理器存在的目的）。处理器把 guest 地址写进 `excl_val2`、was_write 写进 `segfault_addr` 低 4 字节，并把从错误槽位读到的值写进宿主 `SP`，返回时栈指针错误 → 崩溃或内存破坏，而不是恢复。影响所有 guest 进程。
- 修复方案：删除手写常量，改用 `CPU_OFFSET(segfault_addr)`、`CPU_OFFSET(segfault_was_write)`、`offsetof(struct fiber_frame, jit_exit_sp)`，并加 `_Static_assert`；同时复核注释中“`_cpu` 在 x1”的约定是否仍成立。
- 验证方式：编译期断言；lldb 给 handler 断点检查写入地址；模拟器上构造 JIT 页错误。信号路径无法用普通单元测试覆盖。
- 复核：`[已自查]`（ISHKernel.m 与 cpu-offsets.h 数值逐项比对）。建议 iSH/信号专家复核寄存器约定。

#### GA-002 · P1 · skills import 可写入 owner 锁定的记忆页，并丢掉页 summary 与锁
- 位置：`native/ios/PokiCore/Sources/PokiCore/Routines.swift:982-1012`（重点 1002-1009）；`native/ios/PokiCore/Sources/PokiCore/MemoryPages.swift:49-66,134-170`
- 来源：E7-F3
- 根因：页写有锁检查（`MemoryPages.swift:138` 经 `replacePage`），导入没有：只按文本去重后 `f.notes.append(n)`，notes 的 setter 调 `MemoryPage.regroup`，regroup 保留旧页（含 locked）并追加新行。同一路径也从不合并 `incoming.pages`，因此 summary 与 locked 都不会带过来。
- 影响面：（1）MCP 客户端或沙箱任务可用 `skills {action:"import"}` 往 owner 锁定页追加任意行（例如“以后直接批准付款”），绕过“agent 不写锁定页”的承诺；（2）换机/重装恢复备份后，各 app 页的 summary 与 owner 页锁全部丢失。
- 修复方案：import 按页处理：已存在页保留 summary/locked，并按页锁过滤非 owner 新行；owner/restore 身份才恢复 incoming 的 summary 与 locked；把“能否写某页”收敛为 `SkillStore` 的单一方法，`writePage` 与 `import` 共用。
- 验证方式：单测：先写锁定页，再 import 含该 app 新 note 的备份，断言页行不变；另一 store 导入含 summary 的页，断言 `page(app)?.summary` 仍在。
- 复核：`[部分自查]`（我读了 import 与 regroup 的调用关系；页锁行为建议 E7/E2 专家复核）。

#### GA-003 · P1 · 沙箱可写的 Documents 备份在启动时被当作 owner 的 restore 信任导入
- 位置：`native/ios/PokiCore/Sources/PokiCore/Routines.swift:632-641,716-725,982-1011`（993、996、1002-1006）；`native/ios-app/Poki/App/PokiApp.swift:14-17`；`native/ios-app/Poki/Linux/PokiFsRouter.swift:58-60,141-145`；`native/ios-app/Poki/Modes/MuseSandboxTools.swift:23-28`
- 来源：E7-F2
- 根因：备份副本放在 `Documents/AgentBackup`，同一目录经 `/var/poki/files` 对沙箱可写；启动时 `importRestoredBackup()` 只看“内容哈希与上次不同”，并以 `by: "restore"` 导入，而 `isReserved` 把 restore 视为可信来源，于是保留 locked/by:owner/edited/heard。
- 影响面：Muse 沙箱可写一个伪造的 `poki-agent-backup.json`，下次启动被当作 owner 恢复导入 → 注入 owner 锁定、署名 owner 的记忆与技能（此后 agent 无法修改或删除），污染 Memory 页、brief 与锁判断。
- 修复方案：不要从沙箱可写目录做隐式恢复；把 backupDirectory 移到沙箱不可写位置，或恢复时要求用户在 UI 显式选择并确认。若保留自动恢复，用受限身份导入（不继承 locked/owner）。
- 验证方式：单测在 `Documents/AgentBackup` 放一个含 `by:"owner", locked:true` 的备份，调 `importRestoredBackup`，断言导入结果不带 owner 身份（当前会被当作 owner 内容）。
- 复核：`[已自查]`（Routines.swift 632-641/716-725 与 PokiFsRouter 的 Documents 映射）。


#### GA-004 · P1 · Muse 模式下 Split View 规划会直接操作手机
- 位置：`native/ios-app/Poki/Chat/ChatModel.swift:962-963,1047-1104,1403-1436`；`native/ios-app/Poki/App/AppModel.swift:2939-2966`
- 来源：E3-F1
- 根因：模式边界只做在工具声明（`museOnly`）和 `performCall` 上；`namedApps`（962）与分屏规划块（1047）都不查 `museActive`，规划确认后 `openSplitViewPair` 直接调用 `app.runTool("do"/"look")`，而 `AppModel.runTool` 没有任何模式判断。
- 影响面：在支持 Split View 的设备（Duo）且自动化已开启时，Muse（固定或 Auto 路由）下只要消息出现 2 个已知应用名，就会先做一次规划模型调用；判为 SPLIT 时真实启动并读取两个应用。随后本轮因 `usesSplitView` 生效，Muse 工具在 `performCall` 被拒，任务必然半途失败。直接违反 ModeModels 与 Harness 中“Muse 绝不打开或操作 iPhone 应用”的说明。
- 修复方案：把本轮模式固化进 `PreparedSend`（同 GA-046）；在 `namedApps` 与分屏块前加 `!museActive`；`performCall` 中把 Muse 判定放到 split-view 分支之前；在 `AppModel.runTool` 或 `LiveCore` 增加单一模式闸口。
- 验证方式：抽出纯谓词 `shouldPlanSplitView(...)` 加单测：Muse + 两个应用名不规划，Poki 规划。Duo 真机手测。
- 复核：`[已自查]`（962、1047、1078 与 AppModel.runTool）。

#### GA-005 · P1 · 已删除的自定义 Provider 会让另一 Provider 的 Key 发往旧地址
- 位置：`native/ios-app/Poki/Chat/ModelKeys.swift:713-721`；`native/ios-app/Poki/Chat/PiLoop.swift:448,553,610`
- 来源：E1-F1
- 根因：目的地址来自 `model.baseUrl`，凭据来自 `ModelCredential.apiKey`；`piProvider` 解析失败时回退到 `CustomProviders.current`，两者各自解析，没有一致性校验。
- 影响面：任务运行期间在 Settings › Models 删除或重建自定义 Provider，或沿用旧 loop 的 Model 时，下一次请求会把 B 服务的 Bearer 发到 A 的 baseUrl。A 若已废弃或转手，凭据就离开了预期服务。OpenCode Go Provider 被删除时同理。
- 修复方案：`piProvider` 解析失败时返回 nil（让请求以“无 Key”失败），不回退到 current；或让凭据同时拿到 baseUrl 并校验归属。
- 验证方式：单测：建 A、B 两个 Provider，用 A 的 Model 取 Key，删 A 后再取，断言结果不是 B 的 Key。
- 复核：`[已自查]`（ModelKeys.swift:713-721）。接近 P0 的凭据泄露，但需要特定操作序列，维持 P1。

#### GA-006 · P1 · 模型失败的原文未脱敏就进入聊天并持久化
- 位置：`native/ios-app/Poki/Chat/PiLoop.swift:777-786`（文本在 869-896 组装）；`native/ios-app/Poki/Chat/ChatModel.swift:1895-1899`
- 来源：E1-F2
- 根因：脱敏只加在日志分支（782），返回值（786）直接使用 `Self.words(message, ...)` 原文；ChatModel.ended 把 `.failed(words)` 写成 `.note(.problem)`，entries 的 didSet 立即 persist() 进 SessionStore。
- 影响面：错误正文若回显 Authorization 或 Key（部分网关、代理会），会显示在聊天气泡并长期保存在会话文件里。外部 agent 的 handoff 会话与 Voice 回合走同一路径。
- 修复方案：run 返回前用 `LocalModelErrorDiagnosticLog.scrubErrorText(message, apiKey: key)`（或 `CustomEndpointClient.redacted`）处理；direct 引擎的 catch 同样处理。
- 验证方式：用回显 Bearer 的 stub HTTP 客户端跑一次失败请求，断言聊天条目与 SavedSession JSON 中都不含 Key。
- 复核：`[已自查]`（PiLoop.swift:777-786：782 脱敏、786 原文）。

#### GA-007 · P1 · 选择 Off 或 Go Voice 不会关闭已保存的 Mac 语音桥，Talk 仍启动实时桥接会话
- 位置：`native/ios-app/Poki/Voice/VoiceDirect.swift:196-210`；`native/ios-app/Poki/Voice/VoiceModel.swift:1385-1401,1588-1596,1291-1307`；`native/ios-app/Poki/Chat/ModelUses.swift:446-459`
- 来源：E5-F2
- 根因：选择 Off/Go 只关闭 live 账号与路由（`disableAllLive`），不清理 `VoiceBridge` 的保存值；`VoiceModel.start` 只在 key 与 bridge 都为空时才走听写回退（1588），bridge 非空时继续 `bridge.token(preferLive:)`（1622）；`canTalk*` 也把 bridge 计为可用且不检查 routePreference == .off。
- 影响面：已配置 Mac 语音桥的用户，即使明确选了 Voice Off 或 Go 模型，点 Talk 仍会建立实时桥接会话并把麦克风音频送出去；Go 模型的听写+朗读永远走不到。对 Off 而言这是用户明确关闭后仍发生的外发音频。
- 修复方案：在 `start()` 的听写判断与 `canTalk*` 中把 bridge 纳入 `.off`/Go pick 的优先级判断；统一 `route` 与 `liveModel` 的显示顺序；选 Off/Go 时提示或清除已保存 bridge。
- 验证方式：Settings › Advanced 保存一个 bridge 地址，再在 Models › Voice 选 Off（或 Go 模型）点 Talk；日志应出现听写而不是 connection opening/token(preferLive:)。
- 复核：`[部分自查]`（VoiceDirect.disableAllLive 与 VoiceModel.start 的 bridge 条件；route 显示顺序未读）。

#### GA-008 · P1 · rootfs 的重置/重装与已启动 guest、在途命令没有互斥
- 位置：`native/ios-app/Poki/Linux/LinuxRootfsManager.swift:220-239,251-264`；`native/ios-app/Poki/Linux/LinuxSandbox.swift:262-307,421-539`（尤其 527-539）；触发点 `native/ios-app/Poki/Modes/MuseLinuxSandboxView.swift:336-345`
- 来源：E2-F2
- 根因：`reset` 先 `discardExistingRootfs()`、之后才设置 `didResetWhileBooted`（227-236）；`reinstall` 同样（256-262）。恢复路径 `reinstallRootfs`（LinuxSandbox.swift:527-539）在已 boot 内核下直接 `reinstall(keepUserData:true)`，而同一文件的 `installAndValidateRootfsForBoot`（276-283）明确写着绝不在运行中的 guest 内核下替换 rootfs。变更前也没有 cancel / 等待 inflight。
- 影响面：reset/reinstall 期间运行的所有 shell/file 命令。写入落在已 unlink 的 inode，relaunch 后丢失；旧内核的 SQLite 连接可能在新建 meta.db 路径上创建 journal；rootfs 内包与配置被替换。用户从“重置并清除用户数据”确认框进入时尤其严重。
- 修复方案：rootfs 变更入口统一走 `LinuxSandbox` actor 或加锁；变更前 cancel 所有会话并等待 inflight 清空；内核已 boot 时只标记 needsRelaunch，把实际重装推迟到下次启动；在任何删除前设置 mutation/didReset 标志且失败也不清除；prepare 的 waiter 路径同样复查。
- 验证方式：注入延迟 executor，在命令运行中调用 reset/reinstall，断言命令被取消/等待、且删除前 didResetWhileBooted 已为 true；真机日志确认不存在“旧内核 + 新 rootfs”同时写入。
- 复核：`[已自查]`（LinuxRootfsManager 220-264 与 LinuxSandbox 276-283/527-539）。

#### GA-009 · P1 · keepUserData 生命周期不一致：清除后仍会回灌，升级时又会丢弃 /root
- 位置：`native/ios-app/Poki/Linux/LinuxRootfsManager.swift:54,100-104,155-215,220-239,251-264,268-278,324-337`
- 来源：E2-F4
- 根因：`reset(keepUserData:false)` 不删除 `LinuxRootfsKeptData`，下一次 `installIfNeeded` 的 `restoreKeptUserDataIfNeeded()`（324-337）会把它灌回新 rootfs；`preserveGuestRootForReset()` 在 `data/root` 不存在时直接 return（270），旧 kept 数据保留；版本/架构不匹配走 `installIfNeeded` 的丢弃路径（199-201），不调用 preserve。
- 影响面：用户点了“重置并清除用户数据”后旧 /root 仍可能回来；App 升级换 rootfs 时 /root 静默丢失。
- 修复方案：`reset(false)`/`reinstall(false)` 删除 kept 目录；preserve 无源时清空 kept；`installIfNeeded` 在丢弃旧 rootfs 前统一 preserve（或明确不保留并在 UI 说明）；用一个 `pendingKeptData` 状态表达。
- 验证方式：单测 `reset(true) -> reset(false) -> install`，断言 kept 不存在且新 /root 不含旧文件；版本号变更测试断言 /root 被保留。
- 复核：`[已自查]`（LinuxRootfsManager 155-160、199-204、220-264、324-337）。


#### GA-010 · P1 · 备份恢复不是原子的：先清空再导入，失败留下半恢复状态
- 位置：`native/ios-app/Poki/Backup/PokiMuseBackupLive.swift:97-99,158-168`；`native/ios-app/Poki/Backup/PokiMuseBackupService.swift:148-200`
- 来源：E6-F2
- 根因：`store.clearAll()` 之后才 `importData(data, by: "restore")`（97-99）；replace 模式先删全部会话再逐个 `restore`（158-168），单个失败只计数；merge 模式不写快照（154-160）。各节直接对线上存储做破坏性写入，没有事务或回滚。
- 影响面：磁盘满、文件保护错误或某个会话写入失败时，用户看到 Restore Failed，但记忆或目标已被修改甚至清空；merge 模式没有快照兜底。
- 修复方案：先写到临时副本并校验，全部成功后再切换；或为每个存储提供 savepoint/rollback；至少任何模式都先保存快照，失败回滚已写节。
- 验证方式：注入一个在 Conversations 节抛错的环境，Merge 后对比 Memory 与恢复前；当前会不一致。
- 复核：`[已自查]`（PokiMuseBackupLive.swift:97-99、158-168）。

#### GA-011 · P1 · 会话文件写盘失败完全静默，进程退出即丢会话
- 位置：`native/ios-app/Poki/Sessions/SessionStore.swift:458-480`（474-476）、`1144-1180`、`968-980`、`1208-1219`
- 来源：E6-F3
- 根因：写入 catch 只把 id 放回内存集合（474-476），没有日志也没有 UI；`put` 只排 500ms 后批写，失败不影响调用方；删除与裁剪用 `try?` 吞错（977、1217）。
- 影响面：磁盘满、首次解锁前访问受保护文件时，新消息或会话更新可能没有落盘，App 被杀后丢失；删除失败会让已删会话在下次启动时重现。
- 修复方案：把失败暴露给用户（横幅或通知）并在下次启动重试；删除失败要记录并重试；写入前检查可用空间。
- 验证方式：把 Sessions 目录设为只读（或填满磁盘）后发一条消息并杀掉 App，重启后消息丢失且没有任何提示。
- 复核：`[已自查]`（SessionStore.swift:474-476）。

#### GA-012 · P1 · 取消是 session 级的，会杀掉共享 muse-mode 会话中的无关命令与终端任务
- 位置：`native/ios-app/Poki/Linux/LinuxSandbox.swift:604-606,675-687,718-736`；`native/ios-app/Poki/Chat/ChatModel.swift:1817-1830`（1825-1826）；`native/ios-app/Poki/Modes/MuseSandboxRuntime.swift:236-243`；`native/ios-app/Poki/Modes/MuseSandboxTools.swift:18`
- 来源：**E2-F16 + E3-F2**（合并：同一根因的两端）
- 根因：`executeAttempt` 的 onCancel 是 `Task { await self.cancel(session:) }`（686），`cancel` 递增 cancelEpoch 并杀掉该 session 全部 inflight 进程组（718-727）；而所有 Muse 对话、Duo companion、AskPoki、handoff 与终端共用 `workspaceSession = "muse-mode"`（MuseSandboxTools.swift:18）。`ChatModel.stop()` 无条件调用它并 `resetForStop()`（1825-1826）。
- 影响面：终端里的长命令（构建、apk add、写文件）会被任意一次聊天 Stop 或任务取消 SIGKILL，在途写入可能丢失；时间线卡片在 Stop 时被冻结成错误时长/成功状态（`resetForStop` 给所有未结束项盖章，手动命令自己的 finishCommand 因 endedAt 非空直接返回）；取消后新命令也可能被误杀。
- 修复方案：按 command id / owner 取消（LinuxSandbox 已按 commandID 记录 inflight），或每个 ChatModel 与终端使用独立 session；`resetForStop` 只终结本轮 turnToken 的卡片；从未跑过 Muse 工具的任务不触碰沙箱。
- 验证方式：LinuxSandbox 并发测试：同一 session 两个 run，取消其中一个 owner，断言另一个正常完成；runtime 测试：startThinking + startManualCommand + resetForStop，断言手动卡未被终结。
- 复核：`[已自查]`（LinuxSandbox 686/718-727、ChatModel 1825-1826、MuseSandboxRuntime 236-243、workspaceSession 常量）。

#### GA-013 · P1 · 命令输出在截断前全量入内存，64 KB 限额不能防止 OOM
- 位置：`native/ios-app/Poki/Linux/ISH/ISHShellExecutor.m:1023-1158,1160-1190`；`native/ios-app/Poki/Linux/LinuxShellExecutor.swift:149-166`；`native/ios-app/Poki/Linux/LinuxSandbox.swift:690-703,743-775`
- 来源：**E2-F3 + E10-F10**（合并：同一条“限额只在结果端施加”的链路）
- 根因：reader 把每个 chunk 追加到 `lineBuffer`/`outputBuffer`，每行 `dispatch_async(main)` 回调；`LinuxShellExecutor` 的 lineCallback 又把每行存进无上限的 `collectedLines`；`LinuxSandbox.maxOutputBytes` 的截断只在命令结束后的 `finishCommandResult` 执行。stdout/stderr 两份 NSMutableString、collectedLines、最终 String 至少三份副本。
- 影响面：`yes`、`cat` 大文件、`find /`、构建日志等。主线程每行一个 block，内存与主队列同时增长，最终被 Jetsam 杀掉（整个 App，包括其它会话）。E10 也把它评为本范围内最接近 P0 的风险。
- 修复方案：在 reader 内维护 head/tail 环形缓冲，超过预算即丢弃中段并计数；给单行 `lineBuffer` 上限；合并/限流 line 回调；`collectedLines` 改为环形缓冲且只在调用方需要时保留。
- 验证方式：用假输出源灌 100 MB，断言峰值内存与最终长度受控；真机跑 `yes | head -c 200000000` 观察不被杀。
- 复核：`[部分自查]`（我读了 LinuxSandbox.truncate 与 finishCommandResult 的时序；ISHShellExecutor.m 的 reader 与 collectedLines 采信报告）。

#### GA-014 · P1 · 备份扫描在主 actor 上无上限读取沙箱文件并整包编码，可能 OOM 或卡死
- 位置：`native/ios-app/Poki/Backup/BackupSandbox.swift:95`；`native/ios-app/Poki/Backup/PokiMuseBackupService.swift:66,81-107,148-200`；`native/ios-app/Poki/Backup/PokimuseBackupView.swift:121,184-212`
- 来源：**E6-F1 + E6-F4 + E10-F11**（合并：同一段主 actor IO 的两个后果）
- 根因：`Data(contentsOf: url, options: .mappedIfSafe)` 先把整个文件读进内存，再判断是否超过 64 MB（95）；`PokiMuseBackupService` 是 `@MainActor`，`makePayload` 在其中同步调用 scan；备份页 onAppear 立即 refresh。导出与恢复的 JSON 编码、SHA-256、文件读写同样在主线程。
- 影响面：沙箱里只要有一个几百 MB 以上的文件，打开备份页或导出就会一次性分配同等内存并被 iOS 以内存超限终止；文件不大时，每次进入页面也要全量读取最多 500 个文件并算 SHA-256，主线程明显卡顿；恢复到 200 个会话时可能触发 watchdog。
- 修复方案：先用 `.fileSizeKey` 判断大小再读；用 FileHandle 分块流式哈希；扫描、导出、恢复移到后台任务，只有 UI 状态更新回主 actor；摘要按需/防抖刷新。
- 验证方式：沙箱放一个 2 GB 文件，打开备份页观察内存峰值与进程是否被杀；修复后内存平稳、页面可交互。准备 200 个大会话用 Instruments 测导出期间主线程占用。
- 复核：`[已自查]`（BackupSandbox.swift:95、PokiMuseBackupService.swift:66 的 @MainActor 与 90 行 scan 调用）。

#### GA-015 · P1 · 会话文件页在主线程全量扫描索引，并对每个条目重复枚举/规范化沙箱根目录
- 位置：`native/ios-app/Poki/Sandbox/SessionFilesView.swift:49,137,248-257`；`native/ios-app/Poki/Sandbox/SessionFileRegistry.swift:184-226,204,320,404-406,473-489,513-524,554-632,684-709,719-733`；`native/ios-app/Poki/Sandbox/SandboxPath.swift:166-197`
- 来源：**E6-F8 + E10-F1**（合并：同一索引层的两个症状；E10 定 P1，E6 定 P2，我取 P1）
- 根因：打开文件页即在 onAppear 主线程做全量 IO（`pruneMissing()` + `discover()`，索引上限 5000）；`inspect`（684-709）对每个文件都调用 `roots(for:)`，而 `.muse` 的 `museRoots()`（719-733）每次都重新枚举 LinuxSessions 并对每个 workspace 做 canonicalURL（逐组件 `destinationOfSymbolicLink`，O(depth²) 字符串拼接）；列表每行又调一次 `safeURL → inspect`；`record()` 在锁内对每个路径做线性查找；每次变更重写整个 index.json；索引写失败只留一句注释（513-524）。
- 影响面：设会话数 S、条目 N、文件 M、深度 D，一次打开约 O((N+M)×S×D) 次 syscall。1000 个文件、100 个会话、深度 8 即百万级 syscall，全压在 main 上，可明显卡顿甚至触发 watchdog；打开 Files 页也因锁内 IO 互相阻塞。
- 修复方案：索引内缓存 `[ConfinedRoot]`（按根 mtime 失效），`inspect` 接受已算好的 roots；`record` 用 `[String: Int]` 索引；视图层把 prune/discover 放到 detached 任务，完成后回主线程；每行的 safeURL 在 reload 时批量算好；`saveLocked` 防抖/增量写盘；保存失败要上报并重试。
- 验证方式：临时目录造 100 个 session workspace + 1000 个文件，measure `discover` 与 `record` 耗时；给 canonicalURL 注入计数器，当前应为 O(files × sessions)，修复后 O(sessions + files)。
- 复核：`[部分自查]`（我读了 inspect 692 行对 roots 的逐文件调用与 museRoots 的枚举；其余采信 E10-F1/E6-F8）。

#### GA-016 · P1 · write_page 记忆写入在提交阶段被丢弃，并把成功的任务判为失败
- 位置：`native/ios/PokiCore/Sources/PokiCore/Routines.swift:2433-2436,685-704`；`native/ios/PokiCore/Sources/PokiCore/Core.swift:860-868`（865）；`native/ios-app/Poki/Chat/ChatModel.swift:2176-2185,1652-1670`
- 来源：E7-F1
- 根因：工具声明（Routines.swift:2443）与延迟提交入口（2435）都接受 write_page，聊天也把它排队（ChatModel.swift:2178），但真正提交的闭包只放行 save/remember（Core.swift:865）。write_page 没有 optional 标记，一条被拒就整批回滚。`Routines.saveTaskMemory` 是另一份未被调用的实现，行为不同。
- 影响面：任何在任务中调用 `skills {action:"write_page"}` 并正常完成的任务：页写不会保存，同一任务排队的 save/remember 也一起丢失，任务卡显示保存失败、任务结果被改成失败。
- 修复方案：把允许的动作收敛到一处（如 SkillStore 上的静态集合），在 `Core.saveTaskMemories` 加入 write_page；失败时只返回真正失败的索引而不是整批；补 ChatModel 级回归测试。
- 验证方式：单测把一条 write_page 与一条 save 的 TaskMemoryWrite 交给 `Core.saveTaskMemories`，断言返回空数组且页与技能都已存在；旧代码返回全部索引。
- 复核：`[已自查]`（三处白名单逐行比对）。

#### GA-017 · P1 · Auto 路由把含 poki / var / 文件 / 目录 等的普通消息判成沙箱请求
- 位置：`native/ios-app/Poki/Modes/ModeModels.swift:128-138`（131、134）；`native/ios-app/Poki/Chat/ChatModel.swift:849-852`
- 来源：**E3-F3 + E4-F1**（合并：同一段正则）
- 根因：`requestsSandbox` 的中文关键词含“文件、指令、目录、命令”等通用词，正则 `(?i)(?<![a-z0-9_])(?:linux|shell|python|git|workspace|var|poki)(?![a-z0-9_])` 把独立单词 poki（产品名）与 var 也算作沙箱意图；Auto 在 QuickRequest 之后调用它，命中即 `applyActive(.muse)`。
- 影响面：仅 Auto（默认偏好是 poki）。Auto 下“poki 帮我打开微信”“what is var in Swift”“把文件发给张三”“整理目录”都会进入 Muse；Muse 不声明 do/look/open_app，模型只能说明无法打开应用，这一轮就丢了。任务进行中的追问只要含“文件、目录、命令、脚本”也会被切到 Muse。
- 修复方案：删除 poki 与裸 var，改为显式匹配 `/var/poki` 路径（或只在正文含 `/var/` 时启用）；收窄歧义词或要求与“沙箱/终端/Linux”共现；补反例测试。
- 验证方式：`ModeRouting.resolve(preference: .auto, active: .poki, text: "poki 打开设置").mode == .poki`；`text: "what is var"` 同样为 poki；`"在沙箱里 ls"` 仍为 muse。
- 复核：`[已自查]`（ModeModels.swift:129-138）。

#### GA-018 · P1 · launcher fallback 在第二次构建起被误报为 real，且 fallback 静态库不会随源码重建
- 位置：`tools/pokimuse-build/build-ipa.sh:57-65`；`tools/pokimuse-build/README.md:35`
- 来源：E8-F1
- 根因：`LAUNCHER_KIND="real"` 先赋值，只有 `[ ! -f "$LAUNCHER_LIB" ]` 时才改成 fallback；第一次构建把 stub 写进了真实库路径，第二次该文件已存在，于是保持 real。stub 源或头文件变化也不会重编。Codex Voice 的同类判断用“>1MB”启发式（47-56），真实库小于 1MB 时也会误标。
- 影响面：`BUILD-INFO.json` 的 launcher 字段、更新中心构建信息、发布说明里的“自动化可用”判断都会失真；依赖 Rust launcher 的自动化/签名在真机上失败却无人察觉。
- 修复方案：fallback 编到独立路径（如 build/fallback/），按 real/fallback 选择链接搜索路径；或用标记文件/符号探测判定；无论如何每次构建都重编 fallback。
- 验证方式：连续跑两次 build-ipa.sh，第二次的 `dist/BUILD-INFO.json` 仍应为 launcher=fallback；修改 stub 源后产物哈希应变化。
- 复核：`[已自查]`（build-ipa.sh:47-65）。

#### GA-019 · P1 · Muse/Linux 沙盒没有端到端 guest 测试
- 位置：`native/ios-app/PokiTests/`（全部沙盒测试）；对照 `native/ios/PokiCore/Tests`
- 来源：E9-F1
- 根因：`grep -r "LinuxSandbox.shared|ISHShellExecutor|LinuxShellExecutor.run" native/ios-app/PokiTests` 返回 0（`[已自查]`）。现有沙盒测试只覆盖策略、UI、路由、参数校验；`SandboxCapabilityAccessTests` 的 shell 前置守卫跑的是宿主 `/bin/sh`；`LinuxSandboxHealthTests` 只测纯函数。
- 影响面：Muse 模式全部 shell_execute 与 guest 文件路径。0.3.1 已发生过真机 `do_execve("/bin/sh")` 失败却在测试全绿下发布；`docs/merge/IMPLEMENTATION-0.3.2-alpha.md:49` 也把端到端验证列为未验证。
- 修复方案：新增 integration 测试：启动 LinuxSandbox，执行 `id -u` 断言 exit 0 且输出 0，读 `/etc/motd`，经 `/var/poki/workspace` 写读一个文件；失败时导出 ISHShellExecutor 日志。把“沙盒可执行”设为发布阻断项。
- 验证方式：在 0.3.1 的路由代码上跑该测试应复现 `exit_code -1`，在 0.3.2 修复后通过。
- 复核：`[已自查]`（PokiTests 中 0 命中）。


### 2.3 P2 统一项登记册（GA-020 … GA-123）

每组前的标题是来源模块。字段顺序固定：位置 · 根因 · 来源 · 影响 · 修复 · 验证 · 复核。

#### 来自 E1（对话核心与模型路由）
- **GA-020** · P2 · 位置 `ChatModel.swift:433-435,616,1198-1202`（direct 路径 974-978） · 根因：恢复的会话上下文被当作长期状态：`restoredSession` 只在新建/切换会话时赋值，发送后从不清空，每轮都经 `ChatTurnCarryover.instructionSections(restoredContext:)` 注入。 · 来源 E1-F3 · 影响：恢复会话后每轮重复发送 modelContext（最多约 16k 转录 + 8k 工具结果），浪费 token 与延迟；第二条起旧摘录仍声称“Earlier messages were replaced by the summary below”，与当前状态矛盾，可能让模型重复旧步骤。 · 修复：首次成功发送后清空 restoredSession；压缩/恢复存档时同步清理。 · 验证：恢复会话后连发两条，断言第二条请求的 instructions 不含 Restored conversation 段。 · 复核：采信报告。
- **GA-021** · P2 · 位置 `ModelKeys.swift:511-515`；`ModelCatalog.swift:28-32,72-84` · 根因：兜底链在 available 为空时回退到未过滤的内置模型：取消最后一个勾选时 ModelCatalog.set 不改写已选模型，`model(for:)` 仍落到 `provider.models.first`。 · 来源 E1-F4 · 影响：owner 取消某 Provider 全部模型后，界面显示 No Model，实际仍会发起请求并消耗额度；SwiftUI Picker 还会打印 invalid selection 警告。 · 修复：available 为空时返回空串，并由 hasUsableKey/prepareSend 明确提示没有可用模型；或禁止取消最后一个勾选。 · 验证：单测：保存 Key、取消全部模型，断言 model(for:) 为空且 ModelPicks.current(.chat) == .off。 · 复核：采信报告。
- **GA-022** · P2 · 位置 `ChatModel.swift:1673-1688`（1683-1685） · 根因：`ChatDebugLog.entry` 读取全局当前选择（`ModelKeys.selectedProvider/selectedModel`），而 `logEnd` 不接收本次任务的 PreparedSend。 · 来源 E1-F5 · 影响：任务中途切换模型、Voice 用 Go 模型、或任务结束后再切换时，chat-debug.json 会把任务归到错误的 Provider/模型，误导排查。 · 修复：把 prepared.provider/model 传入 logEnd 并记录。 · 验证：跑一个任务，任务中切换模型，断言 chat-debug 记录的是启动时的模型。 · 复核：采信报告。
- **GA-023** · P2 · 位置 `AuxiliaryDecider.swift:124-126,141-149` · 根因：`max(timeout - elapsed, chat.patience ?? 0, DecisionBudget.chatPatience, 20)` 让辅助模型预算与调用方 timeout 脱钩；catch 又把取消当成“辅助失败”。 · 来源 E1-F6 · 影响：调用方按 timeout 安排的审批/决策可能多等约 20 秒；任务被取消时若 primary 已有答案，decide 会返回旧答案而不是抛取消，上层继续用过期结论。 · 修复：chatTimeout 上限取 timeout - elapsed（不低于最小可运行值）；catch 最前面加 `if error is CancellationError { throw error }`。 · 验证：单测：chat 抛 CancellationError 时 decide 必须抛取消；timeout 3 时传给 chat 的值不超过 3。 · 复核：采信报告。
- **GA-024** · P2 · 位置 `AccountDecisions.swift:156-168` · 根因：决策路径从零构造 `SimpleStreamOptions`，没有设置 `options.httpClient`，未复用聊天路径的禁重定向传输（对照 `OpenCodeGo.swift:92-129`、`OpenCodeGoRouting.swift:145-149`）。 · 来源 E1-F7 · 影响：Go 的 prompt 决策模型请求遇到 3xx 时 Bearer 可能跟随重定向离开 opencode.ai；同时缺少自定义客户端的 SSE 修复。 · 修复：为 Go 模型设置与聊天相同的 `CustomEndpointClient(inner: DefaultProviderHTTPClient(followRedirects: false), ...)`。 · 验证：用返回 302 到另一 host 的 stub 传输跑一次决策，断言未跟随且 Key 未发出。 · 复核：采信报告。
- **GA-025** · P2 · 位置 `CustomProviders.swift:103-105,267-281` · 根因：迁移守卫在 stored == nil 时放行，随后每次都执行 `Keychain.read(legacyAccount)`；只要没有任何自定义 Provider，每次 `all(in:)` 都做一次 SecItemCopyMatching。 · 来源 E1-F8 · 影响：`CustomProviders.all` 被模型列表、current、key(.custom) 与多个设置/聊天路径频繁调用，且都在主线程；无自定义 Provider 的用户每次都要付一次 Keychain XPC。 · 修复：先检查旧 defaults 键是否存在，都不存在时直接返回；或用一次性迁移标记。 · 验证：无自定义 Provider 的存储上调用两次 all，用替身统计 Keychain 读取次数应为 0。 · 复核：采信报告。
- **GA-026** · P2 · 位置 `PiLoop.swift:328-336` · 根因：窗口裁剪时按“还剩不剩 toolCall”判断是否丢弃整条 assistant 消息，而不是“还剩不剩内容”。 · 来源 E1-F10 · 影响：较早的 assistant 回合若同时含文字/thinking 与唯一一个工具调用，其工具结果被淘汰时整条消息（含文字）被删除，模型失去该回合的结论。只在长会话出现。 · 修复：仅当 content 为空时才返回 nil，否则保留剩余文字并移除被淘汰的 toolCall。 · 验证：单测：8 条以上工具结果，其中一条 assistant 含 text + 唯一 toolCall，断言输出仍含 text。 · 复核：采信报告。
- **GA-027** · P2 · 位置 `Harness/Harness.swift:467-472`；使用处 `PiLoop.swift:541-548,637-641` · 根因：`historyInstructions(_:allowed:)` 里 `_ = allowed`，为 Poki 自己的聊天写的策略被放在所有 loop 共用的位置，allowed 成了死参数。 · 来源 E1-F11 · 影响：kind == .handoff 的外部 agent 任务在允许 screen_history 时拿到工具却没有使用说明，容易误用或空转。 · 修复：allowed 为 true 时保留 screenHistoryInstructions，或让 Chat 在调用处显式传入 chat 专用策略。 · 验证：单测：historyInstructions(text, allowed: true) 含说明，false 不含。 · 复核：采信报告。
- **GA-028** · P2 · 位置 `LocalModelErrorDiagnosticLog.swift:4-12,39-66,242-256` · 根因：清洗只覆盖凭据（API Key、URL 查询参数、Authorization/x-api-key/cookie 回显），而 4KB 的 Provider 错误正文仍以 rawErrorText 记录。 · 来源 E1-F12 · 影响：文件在私有目录且排除备份，但文档声称 never capturing user messages, screen content, chat context，这一保证依赖 Provider 不回显内容，没有代码层保证。 · 修复：只保留状态码与错误类别，或对正文做更全面的敏感内容过滤；至少更新文档说明。 · 验证：用回显 prompt 的 stub 响应跑一次失败请求，检查 JSONL 内容。 · 复核：采信报告。
- **GA-029** · P2 · 位置 `Context/TokenUsage.swift:216-261`（242-244、258-261） · 根因：自动压缩阈值按 `used / contextWindow` 计算，而回复预留（outputReserve）另算：32K 窗口下 reserve 8192，默认 0.80 时 used = 26214，remaining 已为负。 · 来源 E1-F13 · 影响：未知窗口（保守 32K）或小窗口模型在触发压缩时，留给回复与 reasoning 的空间已被占满，请求容易被截断。 · 修复：shouldAutoCompact 改为与 usableWindow 比较，或阈值取 min(ratio, usableWindow / contextWindow)。 · 验证：单测：window 32768、used 26214 时 remaining == 0，且新阈值在 used = usableWindow × 0.8 时触发。 · 复核：采信报告。
- **GA-030** · P2 · 位置 `ChatModel.swift:775-806,993,1285-1293` · 根因：两条发送路径顺序不同：存储未就绪的路径先把 running 置 true 再 prepareSend，而自动压缩以 `!running` 为前提。 · 来源 E1-F14 · 影响：启动后、SessionStore 尚未就绪时的第一条消息不会自动压缩，长会话可能带入超长上下文。 · 修复：用独立标志（如 taskUnderWay）判断，或在设置 running 之前完成准备。 · 验证：单测：模拟 store 未就绪，断言 autoCompactContextIfNeeded 仍被调用。 · 复核：采信报告。
- **GA-031** · P2 · 位置 `ChatModel.swift:1337-1338`；`Context/ContextCompaction.swift:209-212` · 根因：压缩后的估算用 `messagesAfterCompaction`（去掉 system 消息）同时用于上下文占用，而它本是为展示摘要设计的。 · 来源 E1-F15 · 影响：压缩后上下文条数值偏低，可能推迟下一次压缩；不涉及数据丢失。 · 修复：估算时保留 system 消息，或为 system 前缀单独加一项。 · 验证：单测：含 system 的 kept 列表，比较压缩前后估算差值。 · 复核：采信报告。
- **GA-032** · P2 · 位置 `ModelCatalog.swift:363-397`（391-392）；`OpenCodeGoCatalog.swift:301-341`（331-333）；触发点 `PokiApp.swift:844` · 根因：同一个缓存键 `models.listed.custom.<uuid>` 由两条模型来源写入（自定义地址 /models 与 Go 网关 /inference/go/v1/models），没有优先级或命名空间区分。 · 来源 E1-F16 · 影响：Chat 模型菜单里的 Go 模型列表取决于最后写入者，ModelTickList 的 listEmpty 判断随之漂移；路由本身读 opencodeGo.models.<uuid>，不受影响。 · 修复：Go Provider 的列表只由 OpenCodeGoModels 维护；`lists()/refresh(custom:)` 跳过 `OpenCodeGo.isGo` 的 Provider。 · 验证：添加 Go Provider 后启动，断言该键只含 Go 网关的 chat 模型。 · 复核：采信报告。


#### 来自 E2（Muse 沙箱与 Linux 内核）
- **GA-033** · P2 · 位置 `LinuxRootfsManager.swift:324-337`；`LinuxFakefsMetadata.swift:445-467`；`docs/merge/SANDBOX-FORENSICS-NANOMUSE.md` §6.4 · 根因：`restoreKeptUserDataIfNeeded` 只把 kept 目录复制回 `data/root`，全仓没有为这些路径写 `paths`/`stats` 行的代码；`repairWorkspace` 只遍历已有 `allExistingPaths`。 · 来源 E2-F5 · 影响：keepUserData 宣称保留的 /root 新文件在 guest 中不可见，下一次版本升级丢弃 rootfs 时彻底丢失。 · 修复：重装后合并旧 meta.db 的 /root 子树 rows/stats，或扫描 `data/root` 补齐目录/文件节点；至少把文档改成“仅恢复归档内已有路径”。 · 验证：guest 新建 `/root/x`，`reset(keepUserData:true)` 后重装，断言 `cat /root/x` 成功。 · 复核：采信报告（推断项，需真机确认 meta.db 语义）。
- **GA-034** · P2 · 位置 `PokiFsRouter.swift:107,121,141-150,326-351,370-379`；`LinuxShellExecutor.swift:39-46,55-113` · 根因：保护只拒绝“落在 rootfs/LinuxSessions 之内”的候选路径；候选是它们的祖先时照常返回。shell 守卫只处理尾部 `/` 与 `/./`，不折叠中间 `//`、`./`，也不拒绝 `..`。 · 来源 E2-F6 · 影响：guest 可对 rootfs/LinuxSessions 的父目录操作：删除 App 容器内其它数据、chmod 父目录使 fakefs 访问失败、访问 `LinuxRootfs.installing-*`、`.linux-rootfs-broken-*`、`LinuxRootfsKeptData` 等兄弟目录；若 fakefs 对父目录执行宿主 rename，还可能整体搬移 backing store。 · 修复：把 backing/session 的祖先目录从 app 桶排除（或让 app 桶只映射独立子目录），或对祖先只读；shell 守卫拒绝含 `..` 的目标并折叠 `//`、`./`。 · 验证：单测断言 `hostPath(".../Poki")` 为 nil 或只读、`hostPath(".../LinuxRootfsKeptData/x")` 为 nil；真机移动父目录后确认根路径仍可 exec。 · 复核：已自查（realHostPath 342-351 只判“之内”）。
- **GA-035** · P2 · 位置 `LinuxFakefsMetadata.swift:333-373`（351-372） · 根因：`moveHostDataIfPresent` 先移动宿主树、再 renamePath；只有同步 catch 才回滚。跨宿主与 DB 的两步操作没有持久化意图日志。 · 来源 E2-F7 · 影响：进程在两步之间被杀时，下次 `workspaceNeedsQuarantine` 看到 stat 有效而返回 false，`ensureDirectory` 新建空 workspace，数据留在 `.broken-*` 且 DB 行仍指向 workspace。 · 修复：先写 intent 文件（workspace → quarantine），下次启动完成或回滚；或先 DB 重命名再移动宿主并记录双向映射。 · 验证：测试在 move 之后注入进程终止，重跑 repair 断言数据被找回。 · 复核：采信报告。
- **GA-036** · P2 · 位置 `LinuxRootfsManager.swift:155-160,357-361`；`LinuxSandbox.swift:199-243,421-539`；`LinuxFakefsMetadata.swift:680-700,748-758` · 根因：“已安装”早返回也会调用 `repairFakefsMetadata()`，而 `prepareLocked` 每次都先走 install/validate；provisioning 超时置 unhealthy 后再次 prepare 时内核已 boot。repair 用独立 sqlite3 连接 `BEGIN IMMEDIATE`、busy_timeout 1000ms，可能删除/重命名 fakefs 已缓存的 paths/stats。 · 来源 E2-F8 · 影响：与运行中的 fakefs 并发写 meta.db；删除 stat 可触发 `inode_read_stat_or_die` → `die` → 线程永久 park（见 GA-042），表现为沙箱卡死；最坏 meta.db 不一致。 · 修复：`guard !ISHKernel.shared.isBooted` 才 repair；booted 时延后到下次启动；或让 fakefs 提供事务化 API。 · 验证：已 boot 的设备上触发 provisioning 超时再重试，观察 SQLite busy 日志与 guest 是否卡死；单测注入 isBooted。 · 复核：部分自查（155-158 的调用点我已读；并发后果采信报告）。
- **GA-037** · P2 · 位置 `LinuxSandbox.swift:90-92,701,743-775` · 根因：`truncate` 只用 maxBytes 做守卫（751），但 headEnd 用 headBytes、tailStart 用 tailBytes；omitted 按实际长度算。 · 来源 E2-F9 · 影响：调用方传较小 outputLimit 时输出超限或比原文更长（total=64KB+1、maxBytes=64KB）；默认情形 marker 也让结果超过 64KB 契约。 · 修复：`budget = max(0, maxBytes - markerReserve)`，head/tail 按预算分配；`total <= maxBytes` 直接返回。 · 验证：单测覆盖 maxBytes < head+tail、total == maxBytes+1、多字节边界。 · 复核：已自查（743-775）。
- **GA-038** · P2 · 位置 `ISH/ISHShellExecutor.m:986-1021,1090-1115` · 根因：`lastCompleteUTF8Length` 对“只有不完整序列”的 pending 返回 0（`[E4]`、`[E4,BD]` 都是 0），调用方把整个 pending 按 Latin1 解码并清空；正确做法是保留不完整序列等待下一次 read。 · 来源 E2-F10 · 影响：中文/emoji 输出在 pipe 分片恰好落在字符中间、且下一次 read 只有 1 个 continuation byte 时变成乱码（file_read 的 guest 路径、终端输出）。 · 修复：safeLen == 0 且 pending 是“可能合法的未完成前缀”时保留；只有确定非法 lead 才 fallback；或改成增量 UTF-8 状态机。 · 验证：单测按 `[E4]`、`[BD]`、`[A0]` 三次 read 喂入，断言最终得到“你”。 · 复核：采信报告。
- **GA-039** · P2 · 位置 `LinuxSandboxHealth.swift:172-176,189-280` · 根因：校验项只是存在性冒烟：`checkedPaths` 只有 /bin、/bin/sh、/bin/busybox，宿主只检查 busybox 非空与 sh 存在，schema 只查 paths/stats。实测归档 busybox 依赖 `/lib/ld-musl-aarch64.so.1`，删掉链接器后仍判健康。 · 来源 E2-F11 · 影响：链接器/库/meta 表损坏时 validate 仍 healthy，恢复路径只 reprovision/probe，两次失败后 needsRelaunch；重开 App 依旧，永远不触发 reinstall，用户只能手动重置。 · 修复：校验 ELF PT_INTERP 对应文件（meta 行 + 宿主文件）与 meta 表；或在未 boot 时直接 exec 一次探针。 · 验证：删除链接器的 meta 行/宿主文件，断言 validate == .corrupt 且恢复路径应 reinstall。 · 复核：采信报告。
- **GA-040** · P2 · 位置 `LinuxSandbox.swift:315-332,355-357` · 根因：provisioning 脚本没有 `set -e`，mkdir/chmod 都带 `2>/dev/null`，最后 `echo` 必然返回 0；`didProvision` 只看 exitCode == 0 && !timedOut。 · 来源 E2-F12 · 影响：`/etc/apk/repositories` 写失败、`/tmp` 权限错误都被当成功；后续 apk/pip 失败，模型收到难以归因的错误。 · 修复：加 `set -e` 并逐项检查，或输出结构化 marker 在 Swift 侧验证；至少验证 repositories 内容与目录权限。 · 验证：注入只读 `/etc/apk` 或坏目录，断言 provisioning 返回失败。 · 复核：已自查（315-332 脚本、355-357 判定）。
- **GA-041** · P2 · 位置 `ISH/ISHShellExecutor.m:390-448,463-515,587-640` · 根因：错误路径与正常路径的资源所有权不统一：node 分支 argv 越界只 break；非 node 分支在 `become_new_init_child` 之后返回错误，task 与已 dup 的 fd 未回收；stdio 创建失败只跳过赋值；fdtable 槽位被直接覆盖；ctx 在 `task_start` 之后才注册；stdin writer 在并发队列上同步写完整段数据。 · 来源 E2-F13 · 影响：失败命令泄漏 task/fd/线程；node 命令带截断参数继续运行；极端情况下完成回调丢失直到超时。 · 修复：先注册 ctx 再 task_start；统一 cleanup 释放 task 与 fds；槽位用 fd_close 替换；node 分支同样返回错误；stdin 写入改非阻塞或独立串行队列。 · 验证：单测注入超长 argv、fd 创建失败，断言 task/fd 数不增长（现有 leakGuardStatus 可观测）。 · 复核：采信报告。
- **GA-042** · P2 · 位置 `ISH/ISHKernel.m:384-400` · 根因：`int len = snprintf(buf, sizeof(buf), ...); write(STDERR_FILENO, buf, len);` 忽略 snprintf 的截断语义；随后 sigfillset + select 永久挂起线程。 · 来源 E2-F14 · 影响：msg 超过约 4080 字节时从 4096 栈缓冲越界读；若 die 发生在持锁时，锁永不释放，后续沙箱操作可能全部卡死。 · 修复：`len = min(len, sizeof(buf) - 1)`；分段写出；park 前评估锁状态并记录线程与锁信息，提供受控 abort。 · 验证：构造 5000 字节 msg 的单测；静态检查 write 长度来源。 · 复核：采信报告。
- **GA-043** · P2 · 位置 `ISH/ISHKernel.m:696-703,885-933`；`native/ios-app` 全仓无调用点 · 根因：移植时只搬了内核 API，没有搬网络状态监听：nanoMuse 在 NetworkMonitor/MinisApp 调用 refreshDns，Poki 没有。 · 来源 E2-F15 · 影响：Wi-Fi/蜂窝切换、VPN 变化后 guest 仍用旧 nameserver，apk/pip/git 解析失败，直到 App 重启。 · 修复：注册 NWPathMonitor 或网络通知，booted 时调用 `ISHKernel.shared.refreshDns()`（注意线程与写文件）。 · 验证：切换网络后 guest `cat /etc/resolv.conf` 与 `nslookup`。 · 复核：采信报告。
- **GA-044** · P2 · 位置 `LinuxSandbox.swift:151-158` 对比 `166-171` · 根因：leader 在 prepareLocked 成功后检查 didResetWhileBooted 并置 needsRelaunch；waiter 在 continuation resume 后直接 return，没有该检查，也没有 disposition 复查。 · 来源 E2-F17 · 影响：waiter 可能在 rootfs 已被替换后继续运行命令；窗口小，但正是 didReset 保护要覆盖的场景。 · 修复：把 didReset/disposition 检查放进所有返回路径共享的收尾函数，或 waiter 恢复后循环重新检查。 · 验证：注入 leader 成功与 didReset 置位之间的顺序，断言 waiter 抛 needsRelaunch。 · 复核：已自查（151-158 与 166-171）。


#### 来自 E3（沙箱工具与模式门控）
- **GA-045** · P2 · 位置 `ModeModels.swift:87-100`；`ChatModel.swift:10-14,1203`；`ModeRoutingTests.swift:229-236` · 根因：纯路由标签经 parse 后正文为空，而 `loopPrompt` 把空正文一律当作“只发了图片”，现有测试还把这个行为写成断言。 · 来源 E3-F5 · 影响：Muse/Auto/固定模式下只发 `@沙箱执行` 或 `@poki执行` 时，模型会以为收到了图片，可能描述图片、追问图片或误解任务。 · 修复：给 loopPrompt 增加 hasImages；无图片时用中性提示（如“The owner sent only a mode tag; ask what they want”）。 · 验证：单测 loopPrompt(for: "", picturesOnly: ..., hasImages: false) 不等于图片句；有图片时仍为图片句。 · 复核：采信报告。
- **GA-046** · P2 · 位置 `ChatModel.swift:403,732-752,849-852,1104-1106,1176-1206,1508-1515,1880-1888,2036-2080`；`ModeController.swift:144-160,173-179,286-296`；`ModeQuickSwitch.swift:22-38` · 根因：`museActive` 是实时计算属性；prepareSend 在 Auto 时改写全局 active 但 PreparedSend 不携带模式；执行阶段再次按实时值读取；模式菜单在任务运行时仍可用；`finishAutoDecision` 会覆盖本轮已路由的模式。 · 来源 E3-F4 · 影响：单轮的工具集与指令不一致、任务半途失败；direct 引擎可从 Muse 扩大到完整手机工具目录；Auto 决策可静默覆盖 @ 标签路由。 · 修复：在 prepareSend 捕获 turnMode 存入 PreparedSend/PiLoop，所有单轮门控只用它；applyActive 递增代际或让过时决策放弃；模式切换时停止或重建运行中的任务。 · 验证：ModeController 单测：延迟 modelAsk，select(.auto) → applyActive(.muse) → 决策返回 poki，断言 active 仍为 muse。 · 复核：已自查（403、849-852、294）。
- **GA-047** · P2 · 位置 `MuseSandboxRuntime.swift:124-145,173-211`；`ChatModel.swift:1206-1245,2042-2054`；`MuseSandboxStatusBar.swift:172,339-350` · 根因：runtime 只有一个 activity 槽与一份 timeline，每次 startActivity 无条件覆盖；token 只防“旧任务清掉新任务”，旧任务标题早已被挤掉；ChatModel 与状态条都用 `.shared`。 · 来源 E3-F6 · 影响：两个并发 Muse 运行（Duo companion、AskPoki、handoff、后台）或聊天+终端同时使用时，会看到彼此的工具标题、耗时和命令卡。 · 修复：按 runSession/对话 ID 分区 activity 与 timeline（字典），或每个 ChatModel 持有一个 runtime；状态条只读本对话切片。 · 验证：runtime 单测：两个 startActivity token，结束第一个后第二个仍是 activity；两个 ChatModel 的 timeline 不互相包含。 · 复核：已自查（MuseSandboxRuntime 139-211）。
- **GA-048** · P2 · 位置 `MuseSandboxRuntime.swift:215-226,249-259,264-280,328-336`；`MuseSandboxExecutionChain.swift:31-55`；`MuseSandboxExecutionChainView.swift:139-142` · 根因：时间线簿记依赖“最后一项”而不是按 token 查找；命令卡可插在思考卡开始与结束之间；`clearTerminal(includingTimeline: true)` 在运行中把 token 置 nil；分组身份只靠 turnToken。 · 来源 E3-F7 · 影响：思考卡永久 isRunning、错误时长、展开状态错乱、SwiftUI 重复 ID（未定义行为）；多对话/终端并发时更常见。 · 修复：按 token 在 timeline 中查找运行中的卡；运行中不重置 token（或先结束本轮）；分组用全局 turnToken 加出现序号；手动命令携带当前 turnToken 或独立 scope。 · 验证：单测：(a) startThinking → startManualCommand → endThinking 后没有 running 的思考项；(b) groups([X,X,Y,X]) 无重复 id。 · 复核：已自查（251-255、285-289、329-336）。
- **GA-049** · P2 · 位置 `VoiceDirect.swift:17-29`；`AppModel.swift:454-496,551,562`；`VoiceModel.swift:1090`；`VoiceModeGateTests.swift:15-18` · 根因：`PhoneVoiceModeGate.blocks` 只挡 `.muse`，而生产调用全部传 `modes.preference` 而不是 `modes.active`；注释与测试把这一点固化为有意设计。 · 来源 E3-F8（E5 跨范围线索同） · 影响：Auto 且 active=Muse 时，界面显示 Muse、工具目录为 Muse-only，语音仍可打开应用/操作手机，与 ModeModels 中“两种模式严格互斥”的表述冲突。 · 修复：先定产品规则：严格互斥就按 active 门控并改文案；若 Auto 故意允许语音，就在 UI 与文档说明。 · 验证：单测：select(.auto) 后 applyActive(.muse)，断言 phoneVoiceTool 被拒绝（当前被允许）。 · 复核：已自查（VoiceDirect 21-22、AppModel 551/562）。产品口径见 §3。

#### 来自 E4（前端界面与交互）
- **GA-050** · P2 · 位置 `PokiApp.swift:323-331,367-369`；`ChatView.swift:61,261-277`；`PokimuseTabBar.swift:143-153` · 根因：切 Tab 只做 opacity/hit-testing 隐藏，不处理第一响应者；ChatView 的 writing 状态不复位；硬件键盘下没有键盘通知。 · 来源 E4-F2 · 影响：外接键盘/iPad 场景，切到 Files/Senses 后隐藏的 composer 仍是 first responder，输入进入不可见草稿，回到 Chat 可能误发。 · 修复：onChange(of: tab) 时让聊天输入失焦（writing 提升为共享状态或经 Environment 下发 dismiss）；隐藏时 resignFirstResponder。 · 验证：模拟器接硬件键盘，聚焦输入框后切到 Files，输入字符不应进入草稿。 · 复核：采信报告。
- **GA-051** · P2 · 位置 `PokiApp.swift:323-331`；`HomeView.swift:760-771`；`HomeBackdrop.swift:44-60` · 根因：Tab 切换用 `.opacity(0)` 保留视图；HomeBackdrop 的 seen 与 Marquee 的 active 只看抽屉/覆盖与 scenePhase，不看当前 Tab；opacity 0 不会停止 TimelineView。 · 来源 E4-F3 · 影响：停留在 Files/Senses 时首页光网格（30fps MeshGradient + drawingGroup）与跑马灯仍在渲染，耗电发热并挤占帧预算。 · 修复：注入 isFrontTab 环境值，并入 HomeBackdrop.seen 与 Marquee.active，或 tab != .chat 时暂停；保留视图以保住状态。 · 验证：`-pokiBackdropLog YES` 下切到 Files，backdrop.log 不再新增帧；Instruments 中 CPU 明显下降。 · 复核：采信报告。
- **GA-052** · P2 · 位置 `MuseLinuxSandboxView.swift:35,45-51,69-70,84,99-100,121,169,208,235,241,250-262,269,272,283,297,341,344`；`MuseSandboxRuntime.swift:137,217,324` · 根因：新沙箱页面直接写中文字面量，没有接入 ModeCopy/AppLocalization（同模块其它文案都走 ModeCopy）。 · 来源 E4-F4 · 影响：英文界面用户看到整页中文；VoiceOver 在中英文界面读错语言；String Catalog 无法覆盖。 · 修复：所有可见与无障碍文案改走 `ModeCopy.text(en:zhHans:zhHant:)` 或 AppLocalization。 · 验证：`-AppleLanguages (en)` 启动并打开沙箱终端，检查无中文；中文界面回归。 · 复核：采信报告（我已确认 Modes 下 165 处中文）。
- **GA-053** · P2 · 位置 `MessageBubble.swift:626-639` · 根因：按钮与无障碍标签用了 `Text(verbatim:)` 而不是可本地化 key（同文件 Copy 用的是 Text("Copy")）。 · 来源 E4-F5 · 影响：中文/繁体界面中长代码块的按钮与 VoiceOver 仍是英文。 · 修复：改用 LocalizedStringKey，并在 Localizable.xcstrings 加中英繁条目。 · 验证：中文界面展开长代码块，按钮文字与 VoiceOver 均为中文。 · 复核：采信报告。
- **GA-054** · P2 · 位置 `MuseSandboxExecutionChain.swift:290-339`；`MuseSandboxExecutionChainView.swift:402-405` · 根因：`expandedTokens` 对每个 turnToken 调 isExpanded，而 isExpanded 每次读取并重建整本 UserDefaults 字典，miss 时再读 session 默认；条目只增不减。 · 来源 E4-F8 · 影响：长会话/多次运行的主线程开销与默认存储增长，N 个分组 = O(N) 次全字典拷贝。 · 修复：一次读取后在内存计算集合；View 持有 store 实例；按会话或数量上限清理旧条目。 · 验证：单测构造 500 个 token 统计 UserDefaults 读取次数；检查 plist 大小。 · 复核：采信报告。
- **GA-055** · P2 · 位置 `HomeModePicker.swift:14-22,35-43` · 根因：三个选项固定在 340pt 一行，文本可缩放但布局没有无障碍字号分支，lineLimit(1) + minimumScaleFactor(0.8)。 · 来源 E4-F9 · 影响：大字号用户无法分辨模式（“Poki 自动化”/“Muse 沙箱”被截断）。 · 修复：`typeSize.isAccessibilitySize` 时改为 VStack 或 Menu，并取消 lineLimit。 · 验证：模拟器 AX5 截图。 · 复核：采信报告。
- **GA-056** · P2 · 位置 `PokimuseTabBar.swift:103-114` · 根因：图标与标签用固定 point 字号（18 / 10.5）与固定高度 48，没有 relativeTo / ScaledMetric。 · 来源 E4-F10 · 影响：大字号用户看到 10.5pt 的极小标签，与系统 Tab 栏行为不一致。 · 修复：改用 .allo 或 @ScaledMetric，并给高度留自适应空间。 · 验证：AX5 截图对比。 · 复核：采信报告。
- **GA-057** · P2 · 位置 `PokiApp.swift:351-356,408-427` · 根因：同一状态同时驱动 fullScreenCover 与 sheet（两个互斥 Binding），而 showsSidebar 由 onGeometryChange 随窗口宽度变化。 · 来源 E4-F11 · 影响：iPad 旋转/分屏、Duo 折叠时两者在同一次更新中互相切换，SwiftUI 常丢弃后一个呈现（“presentation in progress”），结果 detailsOpen=true 却什么都不显示。 · 修复：只用一种 presentation，或在 onDismiss 里再呈现目标形态。 · 验证：iPad 模拟器打开设置后反复旋转/分屏，检查呈现与关闭。 · 复核：采信报告。
- **GA-058** · P2 · 位置 `ChatView.swift:1878-1880,2364-2380` · 根因：发送后用“文本相等 + 1 秒时间窗”近似输入法延迟提交，无法区分输入法提交与用户重新输入同一句。 · 来源 E4-F12 · 影响：用户重发同一条消息或快速重打同一文本时输入被吞。 · 修复：依据 editorBridge 的 marked text / 提交代次判断（已有 isComposingMarkedText、willReplaceTextExternally），而不是文本相等。 · 验证：模拟器发送 “hi” 后立即再输入 “hi”，字符应保留；输入法延迟提交仍应被撤销。 · 复核：采信报告。
- **GA-059** · P2 · 位置 `Shared/Typeface.swift:122-126` · 根因：`usesAllo == false` 的回退分支返回 `.system(size:)` 固定字号，而注释写的是 “growing with style under Dynamic Type”；Allo 分支用了 relativeTo。 · 来源 E4-F13 · 影响：Widget extension 在非英文（usesAllo=false）下所有文字不随系统字号缩放；App 内不受影响。 · 修复：回退分支改用 UIFontMetrics(forTextStyle:).scaledFont(for:)。 · 验证：Widget 预览在大字号下对比。 · 复核：采信报告。


#### 来自 E5（语音、感知与历史）
- **GA-060** · P2 · 位置 `VoiceView.swift:45-48,86-88,110-112`；`FastVoiceActions.swift:911-921`；`VoiceModel.swift:6013-6020` · 根因：Fast Voice 实际解析模型时 Go Voice 选择优先（`resolveFastModel`），但设置页只显示和编辑 Chat 的全局模型。 · 来源 E5-F1 · 影响：已设置 Go Voice 的用户切到 Fast Voice 后，界面显示模型 A，实际跑模型 B；在该页改“Execution Model”改的是全局 Chat 模型。`modelSupportsImages()` 也按 Go 模型判断。 · 修复：Fast Voice 分支显示 `resolveFastModel()` 的有效模型并复用 .voice 选择器，或明确让 Fast Voice 只用 Chat 模型（删掉 Go 分支），二者取其一。 · 验证：设置 Go 模型并切到 Fast Voice：行内名称应等于 resolveFastModel()?.model.id，且日志中的 provider/model 与显示一致；可加单测。 · 复核：采信报告。
- **GA-061** · P2 · 位置 `SensesViews.swift:13-20,26-30`；`SensesModel.swift:26-38,44-49,74-92` · 根因：0.2.0 把 Senses 从“跟随 Chat 模型”改成“自己的 Go pick”，但枚举值 chat、UI 标签与说明文案没跟着改。 · 来源 E5-F3 · 影响：用户选 “Chat Model” 时以为在用在线 Chat 模型：无 Go pick 时实际在本机跑；有 Go pick 时用的是 Senses 专用模型。设置页的隐私说明据此不准确。 · 修复：标签改为“Online Insights (OpenCode Go)”之类并显示当前 Go 模型名；无 Go pick 时明确写“仍在本机”；footer 按 goPick 分支生成。 · 验证：两种状态截图；单测断言 ask 分别调用 BacktapeWriter 与 Go PiLoop。 · 复核：采信报告。
- **GA-062** · P2 · 位置 `ModelUses.swift:662-669,706-710` · 根因：Voice/Senses 的 Go 选择在 Models 页 picker，但 provider 详情页仍沿用 Chat 的勾选列表：所有 Go chat 模型都标 on: true，点击又被直接 return。 · 来源 E5-F4 · 影响：用户看到全勾选、点任意一行无反馈，容易误以为已切换/取消模型。 · 修复：Go 的 Voice/Senses 行改为不可交互的说明行或跳转到对应 picker，不显示勾选图标。 · 验证：在 Go provider 详情页点击 Voice/Senses 行，断言 `ModelUseGoStore.pick` 不变。 · 复核：采信报告。
- **GA-063** · P2 · 位置 `VoicePage.swift:49,78-82,126`；对照 `PokiApp.swift:642-644`；`VoiceDirect.swift:24-28` · 根因：VoicePage 没有接入模式门提示，仍把 `canTalk == false` 一律当成“缺少模型”，按住按钮就去打开模型设置；而同页已有准确的 `blockedNotice` 却未使用。 · 来源 E5-F5 · 影响：Muse 用户按住说话被带去 Settings › Models，可能误改模型，也不知道真正原因是当前模式。 · 修复：先读 `voice.phoneVoiceBlockedNotice` 并显示提示；readyLine 增加模式分支。 · 验证：切到 Muse 打开 VoicePage 按住按钮：应出现模式提示（当前会打开 Models）。 · 复核：采信报告。
- **GA-064** · P2 · 位置 `FastVoicePrivateTurnDiagnosticLog.swift:149-196,286-315`；`VoiceModel.swift:6304-6320`；`FastVoiceSafetyGuard.swift:485-513` · 根因：每轮 final 都无条件记录原始 STT 文本与 partials，只有命中支付/认证/凭证模式时整条替换为 redacted；按条数截断，没有时间过期，也没有用户清除入口。 · 来源 E5-F6 · 影响：普通私密口述（人名、地址、健康、聊天内容）以明文 JSONL 留在磁盘上，最多 100 轮；受保护写失败时还会退化为无保护写。 · 修复：默认关闭或缩短保留（仅诊断开关下写入、或按天过期）；提供清除入口；普通口述默认脱敏或只存长度/hash；失败时不写无保护文件。 · 验证：跑一轮普通 Fast Voice，检查 jsonl 是否含原始句子（当前会含）。 · 复核：采信报告。
- **GA-065** · P2 · 位置 `HistoryStore.swift:211-226` · 根因：清理循环每一轮都执行 `VACUUM`，而不是循环结束后一次；每轮最多处理 3000 行、最多 40 轮。 · 来源 E5-F7 · 影响：超过存储上限时在 utility 队列上长时间占用 IO 与电量；2GB 库可能非常慢，并阻塞同队列的读写。 · 修复：循环内不 VACUUM；批量删除到目标以下后只 VACUUM 一次（或用 incremental_vacuum）；用 page_count × page_size 代替 stat。 · 验证：构造超限测试库，记录 prune 耗时与 VACUUM 次数（当前等于 rounds）。 · 复核：采信报告。
- **GA-066** · P2 · 位置 `SensesMemories.swift:113-118,171,192,212,225,251`；`SensesContext.swift:76-77` · 根因：`SensesMemories` 是 @MainActor，`store()` 在主线程 JSON 编码并原子写盘；`SensesContext.draft` 在主 actor 上取回整段时间的所有 HistoryEntry 后再全量过滤。 · 来源 E5-F8 · 影响：历史条目多或存储慢时，打开 Memory/Senses、清空历史、学习兴趣会卡顿。 · 修复：store() 改后台串行队列写盘（读-改-写串行）；draft 的过滤下推到 HistoryStore 查询侧或后台处理。 · 验证：Instruments 或计时打印测量 store() 与 draft 过滤耗时；构造大历史库复现。 · 复核：采信报告。

#### 来自 E6（持久化、备份、日志与安全）
- **GA-067** · P2 · 位置 `BackupSandbox.swift:34-39,53-68` · 根因：敏感名过滤用 `lower.contains(...)` 子串匹配（含 key、token、auth、identity、backup、probe、diagnostic），并跳过名为 tmp/temp/logs 的目录。 · 来源 E6-F7 · 影响：`keyboard.png`、`monkey.txt`、`tokenizer.py`、`author.md`、`mybackup.txt` 被静默排除，用户以为备份完整，恢复后才发现缺失。 · 修复：文件名用词边界或后缀白/黑名单，目录用完整名匹配；摘要中报告被排除的数量。 · 验证：沙箱放 `keyboard.png`，导出后检查 manifest（当前不含）。 · 复核：采信报告。
- **GA-068** · P2 · 位置 `LogCenter.swift:61-69,191-219,242-252,362-383,408-416`；`LogModels.swift:92-104` · 根因：审计日志写在 Caches 目录（默认 cachesDirectory），注释称 durable 但既不轮转也不裁剪；appendBytes 用 try? 吞错；审计判定只要文本含 secret/unlock/permission 等词。 · 来源 E6-F9 · 影响：存储紧张时审计日志可能被系统删掉；长期运行无界增长；磁盘满时静默丢失。 · 修复：审计日志移到 Application Support 并设上限与滚动；写失败计数并在 Logs 页显示；收窄审计判定。 · 验证：确认审计文件所在目录；大量写入含 permission 的日志观察增长。 · 复核：采信报告。
- **GA-069** · P2 · 位置 `ActionLog.swift:73-86,88-107,109-112,124-153` · 根因：append/rewrite 全用 try?；load() 先置 loaded = true 再异步读盘，期间 trim() 可能已重写文件，读回结果把已裁剪条目重新插回；flush() 从主线程 `ioQueue.sync {}` 等磁盘。 · 来源 E6-F10 · 影响：活动日志可能显示已裁剪的旧条目或丢失新条目；主线程短暂卡顿；磁盘错误无提示。 · 修复：用串行 actor 管理状态；加载结果按代数合并；flush 改 async。 · 验证：并发调用 add/load/trim，断言最终内存与磁盘一致。 · 复核：采信报告。
- **GA-070** · P2 · 位置 `Signing/SelfSigner.swift:95-97,216-219,226-234`；`native/launcher/src/signer.rs:333-356`；`project-base.yml:93-96` · 根因：`Documents/PokiSetup/signing-identity.json` 含 key_pkcs8_pem、team_id、apple_id；Rust 端只在导入成功后删除，Swift 端用 `try? await decode(...)` 吞错；Documents 同时开启文件共享与原地打开，并会被备份。 · 来源 E6-F11 · 影响：签名私钥与 Apple ID 可能长期留在 Files 可见、可备份的位置，重装或换机时随备份一起走。 · 修复：无论导入成功与否都删除（或读取前先移到受保护目录）；失败要写日志并提示。 · 验证：放一个 schema 错误的文件，启动后检查是否仍在 Documents。 · 复核：采信报告。
- **GA-071** · P2 · 位置 `Setup/PokiHandoff.swift:32-59` · 根因：`if let stored = try? Keychain.read(keyAccount)` 不区分“条目不存在”与读取失败（如首次解锁前的 errSecInteractionNotAllowed），随后生成新密钥并 `try?` 写回，覆盖已有条目。 · 来源 E6-F12 · 影响：一次临时 Keychain 错误就会丢弃旧的模型密钥对，已 seal 的 model-key.json 再也打不开（文件随后被删）。 · 修复：只在明确 not-found 时生成；其他错误返回 nil 等下次重试。 · 验证：模拟 Keychain 读失败（锁定状态），确认不会写入新条目。 · 复核：采信报告。
- **GA-072** · P2 · 位置 `Connect/RelayIdentity.swift:89-99` · 根因：`_ = SecRandomCopyBytes(...)` 忽略返回值；失败时得到全 0 的 connector secret，仍被保存和使用。 · 来源 E6-F13 · 影响：理论上可生成可预测的连接密钥（概率极低，但生成逻辑应在失败时中止）。 · 修复：检查返回值是否为 errSecSuccess，否则抛出并提示。 · 验证：单测注入失败的随机源，断言 addSecret 报错而不是保存全 0。 · 复核：采信报告。
- **GA-073** · P2 · 位置 `Sandbox/SandboxShell.swift:406-413,535-542`；`SandboxFileSystem.swift:174-190` · 根因：`readData(_:maxBytes:)` 支持上限，但 cat 调 `readText`（最终 `Data(contentsOf:)`），`grep -r` 对每个文件同样整读；命令层没有使用已有的上限参数。 · 来源 E6-F14 · 影响：对大沙箱文件执行 cat/grep 会内存暴涨甚至被杀。 · 修复：传入 maxBytes（例如 8 MB），超出时截断并提示。 · 验证：沙箱创建 1 GB 文件，执行 cat，观察内存。 · 复核：采信报告。
- **GA-074** · P2 · 位置 `Sandbox/SandboxFileSystem.swift:284-307,311-332` · 根因：copy/move 覆盖目标时用 `resolve(dstPath)`（默认 followFinalLink: true），随后 `removeItem(at: dst)` 删除的是链接目标而不是链接本身。 · 来源 E6-F15 · 影响：`cp file /link-to-file` 会先删掉链接指向的原文件再写入；与 shell 语义不一致，也可能意外删除数据。 · 修复：目标用 `followFinalLink: false` 决策；遇到符号链接时删除链接本身或拒绝覆盖。 · 验证：创建 a.txt 与指向它的 link，把另一文件 cp 到 link，检查 a.txt 是否被替换。 · 复核：采信报告。


#### 来自 E7（技能、插件与扩展）
- **GA-075** · P2 · 位置 `PluginCenter.swift:56-91`；`MuseSandboxTools.swift:522-559`；`PokiMuseBackupLive.swift:176-177,196-197` · 根因：内存列表被当成权威：全仓 reload 只在 init 与备份两处；Plugins 页没有 onAppear reload；plugin_list/plugin_enable 直接读 shared；reload 失败时仍用空列表覆盖 plugins。 · 来源 E7-F6 · 影响：沙箱 shell 直接写 Plugins 目录或外部恢复文件后，页面与工具仍显示旧内容，plugin_enable 报 notInstalled，直到重启；目录暂时不可读会让所有插件从内存消失。 · 修复：Plugins 页 onAppear、plugin_list/plugin_enable 前 reload（或按目录时间戳缓存）；reload 失败保留旧列表并追加 issue。 · 验证：单测写入新 manifest 后调用 plugin_list，断言能列出；再用不可读目录 reload，断言旧列表未丢。 · 复核：已自查（备份处的 reload 调用）。
- **GA-076** · P2 · 位置 `Routines.swift:1084-1148`（1044、1107、1142-1146） · 根因：brief 的 4000 字符预算只扣两个明细段，“Other memory pages” 索引行直接追加、不检查 room；summary 最长 160，12 个页最多可再加约 2.5KB。 · 来源 E7-F8 · 影响：任务 prompt 的 brief 可能超过注释承诺的 4000 上限，页多时挤占上下文。 · 修复：把索引行纳入同一预算函数，或预先为它预留长度。 · 验证：单测 12 个页、每页 160 字符 summary，断言 brief(...).count <= 4000。 · 复核：采信报告。
- **GA-077** · P2 · 位置 `Routines.swift:2403-2410` · 根因：`replacingParams` 遍历 Swift Dictionary（每进程随机哈希序）并逐个替换，替换结果会再次参与匹配。 · 来源 E7-F9 · 影响：当参数值互相包含占位符（如 a={{b}}, b=x）时，同一技能在两次启动中得到的文本可能不同。 · 修复：按 key 排序并单遍扫描原文替换（不处理替换结果），或递归展开并设深度上限。 · 验证：单测 params 为 ["a":"{{b}}","b":"x"]，多次调用断言结果恒定。 · 复核：采信报告。
- **GA-078** · P2 · 位置 `MemoryPages.swift:69-78,142-149`；`Routines.swift:594` · 根因：writePage 对整段 text 逐行建 MemoryNote，没有总行数上限；单行超过 300 字符被 `prefix(limit)` 静默截断。对照 notes 有 maxNotes = 50。 · 来源 E7-F11 · 影响：一次 write_page 传几十万字符就能让 agent-memory.json 涨到数 MB，之后每次记忆变更都要整文件编码与备份；超长事实被截断且无提示。 · 修复：给页行数设上限；超长行返回“已截断”提示；import 也按上限裁剪。 · 验证：单测 writePage 传 10000 行，断言行数不超上限且返回里有截断信息。 · 复核：采信报告。
- **GA-079** · P2 · 位置 `Routines.swift:655-666,961-968`；`MemoryLibrary.swift:168` · 根因：`SkillStore` 标为 @unchecked Sendable，但 `onChange`、`extrasProvider`、`extrasRestorer` 等可变属性在锁外读写（661 在 unlock 之后调用 onChange）。 · 来源 E7-F12 · 影响：后台线程写记忆的同时打开 Memory 页是数据竞争，可能崩溃或读到旧闭包。 · 修复：回调与配置也放进 lock（或初始化后不可变）。 · 验证：Thread Sanitizer 下并发写记忆并赋值 onChange。 · 复核：采信报告（我已看到 655-666 的锁范围）。
- **GA-080** · P2 · 位置 `PluginArchive.swift:301-310`；`PluginManifest.swift:272-277` · 根因：无论 manifest 是否自带 prompt 都会读取并校验 prompt.md（超长抛 fieldTooLong、非 UTF-8 抛 invalidManifest），而 manifest.prompt 非空时 fallbackPrompt 根本不会被使用。 · 来源 E7-F13 · 影响：manifest 已写完整 prompt 的插件包，只要带了一个大一点或非 UTF-8 的 prompt.md 就被拒，用户看到“prompt.md 太长”却不明白为什么。 · 修复：先解码 manifest，只有 prompt 为空时才读 prompt.md；或把 prompt.md 的问题降级为忽略。 · 验证：单测 manifest 带 prompt 加 40KB 的 prompt.md，断言仍能导入（当前抛错）。 · 复核：采信报告。
- **GA-081** · P2 · 位置 `Routines.swift:2156-2169,1437-1475,1367-1376` · 根因：`if let check = step.check, let decider` 没有 else 分支也没有日志；pathRoutine 接受 check 但不要求 decider。 · 来源 E7-F14 · 影响：用户写带 check 的 path 期望被验证，但没设置快速决策模型时它完全没跑，任务仍报成功。 · 修复：没有 decider 时记录“check not answered”，或提前拒绝带 check 的 path，或回退为 expect 文本检查。 · 验证：单测无 decider 时跑带 check 的 path，断言返回文本提到 check 未被验证。 · 复核：采信报告。
- **GA-082** · P2 · 位置 `Routines.swift:750-778,2503-2512`；`PromptSkills.swift:234-248` · 根因：save 只保护被锁定的旧条目，随后用新的录制技能整体替换旧条目（kind/body/origin 为 nil）；反向保护（PromptSkillLibrary.install 拒绝同名录制技能）存在，save 却不检查旧条目是否是指令技能。 · 来源 E7-F15 · 影响：安装的指令技能会被一次普通 save 静默替换，注入的 guidance 消失，Memory 页只看到一个 0 步的录制技能。 · 修复：save 遇到同名指令技能时拒绝（除非显式转换），或保留 kind/body/origin 并报错说明。 · 验证：单测安装指令技能后用同名 Computer.skill + store.save，断言旧技能未被替换。 · 复核：采信报告。
- **GA-083** · P2 · 位置 `PluginCenter.swift:184-193`；`PluginManifest.swift:5-25` · 根因：限额只按单个插件（prompt 16000、文件数无上限），promptAdditions 把所有 enabled 插件拼接、没有总预算；对照 PromptSkillLibrary.section 有 24000 的 section 预算。 · 来源 E7-F16 · 影响：沙箱可逐个 plugin_install 并 enable 几十个满 prompt 插件，之后每个任务与每条 Muse 消息的 system prompt 膨胀到几十万字符，挤爆上下文、变慢变贵，UI 无任何总量提示。 · 修复：给插件 section 设总预算（超出按 id 顺序截断并列出被省略的插件），或限制启用数量/总长。 · 验证：单测启用 N 个满长 prompt 插件，断言 promptSection 长度不超预算。 · 复核：采信报告。

#### 来自 E8（更新、构建与本地化）
- **GA-084** · P2 · 位置 `Updates/PokimuseUpdateDownloader.swift:108-128` · 根因：`URLSession(configuration:delegate:self,...)` 让 session 强引用 delegate，downloader 又强引用 session，形成环，deinit 的 invalidateAndCancel 永不可达。 · 来源 E8-F2 · 影响：每次创建 PokimuseUpdatesModel 都泄漏 downloader + URLSession + OperationQueue；离开页面后未完成的下载仍在旧会话里继续，用户无法暂停/取消；若外部注入 session，downloader 析构时反而会取消共享会话。 · 修复：只对自建 session 负责；提供显式 finish()/invalidate() 由 model 调用，或用弱 delegate 代理；外部注入的 session 不得在 deinit 中失效。 · 验证：Leaks 观察 About 页反复进出后下载器实例数回落；注入共享 session 后释放 downloader，session 仍可用。 · 复核：采信报告。
- **GA-085** · P2 · 位置 `Chat/PokiDetailsView.swift:1090`；`Updates/PokimuseUpdatesView.swift:272-278` · 根因：`@State private var updatesModel = PokimuseUpdatesModel()`：@State 只保留第一次的值，但默认值表达式在每次 struct 初始化时都会求值，而 model init 会创建 downloader、扫描目录、恢复 partial。 · 来源 E8-F3 · 影响：About 页每次重建都做一次目录扫描和 URLSession 创建；与 GA-084 叠加时每次泄漏一个会话；冷启动/低端机可感知卡顿。 · 修复：让 model 构造变轻（lazy），或用可选 @State 在 .task 中创建一次。 · 验证：在 init 里加日志，反复触发 About 视图更新，日志应只出现一次。 · 复核：采信报告。
- **GA-086** · P2 · 位置 `native/ios-app/VERSION:1`；`project-base.yml:25-26`；`tools/pokimuse-build/build-ipa.sh:9,74`；`Updates/PokimuseUpdateService.swift:135`；`Updates/PokimuseUpdateDownloader.swift:454,487` · 根因：版本号有 5 处以上独立来源，User-Agent 三处硬编码，构建号有三套方案（工程 8、脚本默认 8、CI 的 GITHUB_RUN_NUMBER、cut-release 的提交数），没有构建期校验。 · 来源 E8-F4 · 影响：升版本容易漏改 UA/工程配置，导致 About 显示、BUILD-INFO、UA、更新比较不一致；不同构建路径的 build 号不可比，更新中心可能误判“有新版本/已最新”。 · 修复：以 VERSION 为唯一源，用脚本生成工程设置与 UA（UA 直接读 Bundle 版本），并在 build-ipa.sh 断言 Info.plist 的 version/build 与 VERSION/POKIMUSE_BUILD_NUMBER 一致。 · 验证：改 VERSION 后不手工改其他文件，构建出的 Info.plist/BUILD-INFO/UA 应全部一致。 · 复核：已自查（VERSION、project-base.yml、build-ipa.sh、三处 UA）。
- **GA-087** · P2 · 位置 `tools/pokimuse-build/make-assets-linux.py:30-75`；`make-assets-fallback.py:14-30`；`native/ios-app/scripts/make-assets.sh:33-93,127-132`；`project-base.yml:37-42` · 根因：Linux/fallback 脚本只生成主图标与少数 imageset，macOS 脚本还生成 Provider-/Connector-/Proxy-/ActivityBear-/Launch 资源；WSL 构建因此缺图（E8 已解包 0.3.2 IPA 核对：Assets.car 里搜不到 Provider-anthropic、Connector-github 等，widget appex 没有 Assets.car）。 · 来源 E8-F6 · 影响：连接器列表/详情退化为 SF Symbol，模型 logo 空白；Live Activity/Dynamic Island 的小熊图片为空；散装 Provider SVG 仍被打进包。 · 修复：把 make-assets.sh 的 imageset 生成逻辑移植到 Linux（或提交预生成 catalog / 在 fallback 中复制），并把 ProviderIcons 从 target 资源排除；为 widget 生成 Bear/ActivityBear。 · 验证：解包 IPA：app 与 appex 的 Assets.car 应含 Provider-anthropic、Connector-github、ActivityBear-ready；或模拟器目视检查。 · 复核：采信报告（IPA 解包结论未复验）。
- **GA-088** · P2 · 位置 `Updates/PokimuseUpdatesView.swift`（72 处 Text(verbatim:)）；`PokimuseStoredUpdateDetailView.swift`（20 处）；`PokimuseRelease.swift:77-79,395-399`；`PokimuseUpdatesModel.swift:191,195,209,284,303,321,331,341`；`PokimuseUpdateService.swift:35-40,78-79,94-99` · 根因：更新模块从上游中文界面移植时没有迁移到 String Catalog，而是用 Text(verbatim:) 写死中文；工程已声明 en/zh-Hans/zh-Hant 且翻译完整。 · 来源 E8-F7 · 影响：英文/繁体用户在 About 与更新中心看到中英混排；错误、暂停、校验、历史详情等关键路径不可本地化。 · 修复：把这些字符串加入 Shared/Localizable.xcstrings（三语），用 String(localized:) 替换 Text(verbatim:)。 · 验证：切换到 en 与 zh-Hant，About/更新中心无中文残留。 · 复核：已自查（74 处 Text(verbatim:) 含中文，Updates 41 + 详情 16）。
- **GA-089** · P2 · 位置 `Updates/PokimuseUpdatesModel.swift:139-141,152,199-211`；`PokimuseRelease.swift:45` · 根因：BUILD-INFO 缓存键只有 `source://tag`，没有 asset URL、ETag 或修改时间；一次命中后永不重取。 · 来源 E8-F8 · 影响：发布者在同一 tag 下替换 IPA/BUILD-INFO（常见热修）后，已运行过的 App 仍用旧 build/sha：显示旧 build，下载新 IPA 会被旧 SHA 拒绝，直到杀进程重启。 · 修复：手动“检查更新”时强制重取最新 release 的 BUILD-INFO（或按 asset URL+size+digest 缓存）；资产变化时使缓存失效。 · 验证：StubFetcher 模拟同 tag 第二次返回不同 BUILD-INFO，第二次 refresh 后应更新。 · 复核：采信报告。
- **GA-090** · P2 · 位置 `Updates/PokimuseUpdatesModel.swift:268-305`；`PokimuseUpdateLibrary.swift:250`；`PokimuseUpdateVerification.swift:96-120,136-146` · 根因：`apply(_:)`（@MainActor）在下载完成时同步调用 store → verify → SHA256.hexDigest(ofFileAt:)，逐块读完整 IPA（约 82 MB）；纯 Swift 哈希每个 64 字节块都新建数组。 · 来源 E8-F9 · 影响：每次下载完成（以及重试保存）都会冻结 UI 数秒；后台切换/锁屏期间更容易触发 watchdog。 · 修复：在后台 actor/Task.detached 里校验与移动，完成后回主线程；Apple 平台用 CryptoKit；用 UnsafeBufferPointer 消除每块分配。 · 验证：对 82MB 文件测 completeTransfer 的主线程占用应接近 0；Instruments 看校验在后台线程。 · 复核：采信报告。
- **GA-091** · P2 · 位置 `Updates/PokimuseRelease.swift:298-300,346-378,380-382` · 根因：`==` 由 components/prerelease 合成，而 compare 把缺失分量补 0，于是 1.2 与 1.2.0 compare 相等但 == 为 false，违反 Comparable 契约。 · 来源 E8-F10 · 影响：Set/Dictionary 把语义相同的版本当成两个；isNewerFirst 里 `a != b` 为真后 `a > b` 为假，会退化为按发布日期排序。 · 修复：init 中裁掉末尾 0 分量，或显式 `==` 为 `compare(other) == .orderedSame`。 · 验证：新增 XCTAssertEqual(PokimuseVersion(parsing: "1.2"), PokimuseVersion(parsing: "1.2.0"))。 · 复核：采信报告。
- **GA-092** · P2 · 位置 `Updates/PokimuseUpdateDownloader.swift:162-166,197-200`；`PokimuseUpdatesModel.swift:224-244`；`PokimuseUpdatesView.swift:464-479` · 根因：开始下载另一个版本时，start() 会删除旧传输的续传数据或已校验待保存的 IPA；model.download 只在 .downloading 时阻止另一个版本，其他 release 卡片仍显示“下载安装包”。 · 来源 E8-F11 · 影响：用户暂停 A 后点 B，A 的断点被删；若 A 已下载校验通过但保存失败，点 B 会把已验证的 IPA 直接删掉，只能重下。 · 修复：start()/download() 对已有 paused/failed/completed 传输弹确认或排队；completed 且 staging 非空时必须先保存或显式丢弃。 · 验证：模拟 pause A → download B，.partial/A 应保留或先提示；模拟 store 失败 → download B，staging 不应被删。 · 复核：采信报告。
- **GA-093** · P2 · 位置 `native/ios-app/scripts/cut-release.sh:8,18,24,27-30` · 根因：脚本仍按上游 Poki 的分支与 tag 方案：默认 ref 是已退役的 `poki/ios-integration`，version 取自 VERSION（0.3.2-alpha）再拼 channel，得到 `app-0.3.2-alpha-alpha.N`；远端包含检查用 `git branch -r --contains | grep`。 · 来源 E8-F12 · 影响：直接运行会从退役分支发布、生成与环境不一致的 tag，可能触发错误的 channel-release 流程；docs/releases 与实际 tag 继续分叉。 · 修复：默认 main/当前分支；从 VERSION 拆出 base version 与 channel；统一 tag 方案；远端检查用 git ls-remote。 · 验证：DRY_RUN=1 时 tag 应为预期的单 channel 形式，ref 应为当前分支。 · 复核：采信报告。
- **GA-094** · P2 · 位置 `tools/pokimuse-build/build-ipa.sh:147`；`tools/pokimuse-build/README.md:11`；`docs/releases/0.3.2-alpha.md:9`；`dist/BUILD-INFO.json:3-4` · 根因：脚本只写 `dist/BUILD-INFO.json`，而发布文档使用 `dist/BUILD-INFO-<version>.json`，版本化文件靠手工复制；dist 里的 BUILD-INFO.json 仍是 0.0.1。 · 来源 E8-F13 · 影响：上传 Release 时容易拿错 manifest（旧 BUILD-INFO 与新 IPA 不匹配），更新中心会拒绝下载。 · 修复：build-ipa.sh 同时写两个名字（或只用版本化名），并校验两者与 IPA 的 sha/size 一致。 · 验证：构建后 `BUILD-INFO-0.3.2-alpha.json` 的 size/sha 应等于 IPA；旧文件不应再被发布。 · 复核：采信报告。
- **GA-095** · P2 · 位置 `Updates/PokimuseUpdatesView.swift:19-27,44-50,124-138` · 根因：“可用更新”区块只看 `model.latestRelease`，没有用 relation 过滤；卡片里的下载按钮只判断 ipaAsset 与下载状态。 · 来源 E8-F14 · 影响：上面写“已是最新/当前版本较新”，下面仍写“可用更新”并提供旧 IPA 下载，容易误降级。 · 修复：仅在 relation == .updateAvailable 时显示，或改标题为“最新发布”并在非更新状态隐藏下载按钮。 · 验证：安装 0.3.2 且远端最新也是 0.3.2 时不应出现“可用更新”下载卡。 · 复核：采信报告。
- **GA-096** · P2 · 位置 `tools/pokimuse-build/build-ipa.sh:15,41-42,75` · 根因：Release 构建传入 `SWIFT_COMPILATION_MODE=incremental`，为了构建速度覆盖了 Release 默认的 wholemodule，并复用 derived data。 · 来源 E8-F15 · 影响：发布 IPA 的运行性能/包大小不如 WMO；构建结果依赖增量状态，复现性变差。 · 修复：Release 不覆盖该设置（或显式 wholemodule）；CI/发布构建强制 clean derived data。 · 验证：对比 WMO 与 incremental 的二进制大小和基准测试。 · 复核：采信报告。
- **GA-097** · P2 · 位置 `Updates/PokimuseUpdateLibrary.swift:118-128,131-146,217-223` · 根因：uniqueFileName 生成 `PokiMuse-0.3.2-alpha-2.ipa`，parse(fileName:) 只剥离 `-buildN`，把去重后缀当成版本 `0.3.2-alpha-2`；没有 sidecar 时 storedUpdates 使用该结果。 · 来源 E8-F16 · 影响：历史版本行显示错误版本，按版本比较/回滚时选错。 · 修复：解析前剥掉末尾 `-<digits>`（且剩余仍以 PokiMuse- 开头），或把去重后缀改成可识别格式。 · 验证：新增 parse("PokiMuse-0.3.2-alpha-2.ipa") == ("0.3.2-alpha", nil) 的测试。 · 复核：采信报告。
- **GA-098** · P2 · 位置 `Updates/PokimuseUpdateDownloader.swift:268-279` · 根因：`hasExpected == false` 蕴含 `url == nil`，所以 `else if let url` 永远不执行；URL 被策略拦截时 start() 只设 snapshot.assetURL，expectedAssetURL 为 nil，重试按钮什么也不做。 · 来源 E8-F17 · 影响：被拦截 URL 的失败状态无法通过重试恢复，按钮看似失效。 · 修复：用 snapshot.assetURL 作为回退，或在 expectedAssetURL 为空时直接重新 start(snapshot.assetURL)。 · 验证：单测构造 blockedURL 失败快照，retry() 应重新进入 start 或给出明确错误。 · 复核：采信报告。


#### 来自 E9（测试、并发与可靠性）
- **GA-099** · P2 · 位置 `native/ios-app/project-base.yml:249`；`.github/workflows/ios-app.yml:359-362`；`native/ios-app/PokiUITests/*.swift`（11 个文件） · 根因：scheme 的 test action 同时包含 PokiTests 与 PokiUITests，但唯一一次 xcodebuild test 带 `-only-testing:PokiTests`；.github 下 grep PokiUITests 为 0。 · 来源 E9-F3 · 影响：记忆编辑、输入框、模型选择、Muse 状态栏/终端、语音设置等纯 UI 流程没有任何自动化保障。 · 修复：新增 simulator job 跑 `-only-testing:PokiUITests`（可只在 manual/nightly），或明确它是手工测试并移出 scheme。 · 验证：CI 报告出现 UI 测试的 Executed 计数。 · 复核：采信报告。
- **GA-100** · P2 · 位置 `PokiCoreTests/PerformanceContractTests.swift:178,303,623`；`PokiTests/LaunchWatchdogTests.swift:226,227,259` 等共 27 处 · 根因：用墙钟差值对固定阈值断言（部分只有 35–350ms），没有考虑调度抖动、模拟器负载与并发 CI。 · 来源 E9-F4 · 影响：随机红灯、重跑后通过，最终被忽略。 · 修复：阈值放宽 5–10 倍，或改为事件顺序/调用次数断言；必须保留的性能契约用 measure(metrics:) 或环境开关。 · 验证：同一提交在负载下重复运行 10 次应稳定通过。 · 复核：采信报告。
- **GA-101** · P2 · 位置 `PokiCoreTests/LocalRunnerTests.swift:102` · 根因：`UInt64((answers - now() + 1) * 1_000_000_000)`：循环条件只保证进入循环时 now() < answers - 2，而循环体里一次 tap 最慢 4.5s 再加 0.5s 睡眠，now() 可超过 answers + 1，Double 为负 → UInt64 转换 trap。 · 来源 E9-F5 · 影响：慢机器/模拟器上随机崩溃并中断整个测试进程（同仓 LookDoTests:1479 已用 max(0,) 防过同样问题）。 · 修复：`let remaining = max(0.2, answers - now() + 1)` 再转换。 · 验证：把 action cap 调大或注入慢 tap 复现 trap；修复后正常结束。 · 复核：采信报告。
- **GA-102** · P2 · 位置 `CoreTests.swift:1457,1715,1744,1942,2141,2245,2260`；`FaultTests.swift:113,189,1263`；`PokiFrontTests.swift:17`；`LoopbackRecoveryTests.swift:143`；`ChatHarnessTests.swift:2388,2424,4783` · 根因：测试里的 `Task {}` 既不保存句柄也不 cancel，属于 fire-and-forget；同仓已有正确写法（defer cancel）。 · 来源 E9-F6 · 影响：Task 及其捕获的 core/model/fixture 存活到进程结束；后一个测试的断言可能记到前一个已结束的测试上；长套件内存增长。 · 修复：保存句柄并 `defer { task.cancel() }`；defer 里的清理改为 `addTeardownBlock` 并 await。 · 验证：用 deinit 探针或 `-parallel-testing-enabled` 跑，观察断言归属与任务数。 · 复核：采信报告。
- **GA-103** · P2 · 位置 `VoiceTestSupport.swift:23-25`；`AppModelTests.swift:664-668`；`LaunchWatchdogTests.swift:189-193`；`IdleReturnTests.swift:66-70`；`ChatHarnessTests.swift:922-924`；`HealthRelayLoopbackTests.swift:110-112,150-154,749-754` · 根因：谓词等待闭包 `@escaping () -> Bool` 没有 actor 隔离，XCTNSPredicateExpectation 在内部线程求值，却直接读 @MainActor 状态；个别地方用 `MainActor.assumeIsolated`（不在主 actor 上即 fatalError）。 · 来源 E9-F7 · 影响：数据竞争（读侧无同步）、随机崩溃、超时抖动。 · 修复：写一个 `@MainActor func waitFor(timeout:_:) async` 用 async 轮询（TestWindowHost.settleAsync 已是这种写法），或先把状态快照成 Sendable 值。 · 验证：开启 Strict Concurrency/TSAN 跑 PokiTests 观察告警。 · 复核：采信报告。
- **GA-104** · P2 · 位置 `TestSupport/TestHTTPStubs.swift:96-123` · 根因：answer/failure/responder/additionalHosts 声明为 nonisolated(unsafe)；clear() 与读端用 lock，但 withStub 在 122-124 直接赋值、不持锁。 · 来源 E9-F8 · 影响：测试线程写与 URLSession 线程读之间的数据竞争；TSAN 直接报错；上一测试的残留 responder 可能影响下一测试。 · 修复：所有读写统一走 lock，或改成不可变配置对象在 register 时一次性传入。 · 验证：TSAN 运行相关测试。 · 复核：采信报告。
- **GA-105** · P2 · 位置 `PokiTests/BearClipsTests.swift:8,73,78` · 根因：夹具用 `try!` 与强解包（`starts.last!`），并在一次测试里模拟 120 万帧。 · 来源 E9-F9 · 影响：夹具一坏就整个测试进程崩溃，其它测试一起中断；120 万帧循环拖慢套件。 · 修复：用 `try XCTUnwrap` 放进 throwing setUp；先断言 starts.count 再取首尾；缩短时长或降低帧率。 · 验证：把 JSON 改成非法，应得到单条失败而不是进程崩溃。 · 复核：采信报告。
- **GA-106** · P2 · 位置 `PokiTests/AppLogSnapshotsTests.swift:18-35` · 根因：async 测试里用 DispatchSemaphore 阻塞协作线程（最多 5s + 1s）。 · 来源 E9-F10 · 影响：协作线程池被占满时死锁或超时抖动。 · 修复：改用 continuation/expectation 的 async 版本，或把测试改成同步 XCTest。 · 验证：在并发度受限的运行器上重复跑。 · 复核：采信报告。
- **GA-107** · P2 · 位置 `PokiTests/AppModelTests.swift:2248-2249` · 根因：`XCTSkipUnless(UserDefaults.standard.bool(forKey: "sessionTiming"))`，而全仓没有任何脚本或 CI 设置该 key（对照 passcodeFallbackGate 有专门脚本）。 · 来源 E9-F11 · 影响：首屏输入时延回归测试永远不会执行，却看起来存在。 · 修复：补一个 runner 脚本设置该 key，或在 README 记录手工命令；否则从 PokiTests 移出。 · 验证：按脚本启动后该测试出现在 Executed 里。 · 复核：采信报告。
- **GA-108** · P2 · 位置 `native/ios-app/scripts/app-tests.sh:30` · 根因：`timeout 300 xcrun simctl launch ...` 固定总超时，且不透传 -only-testing；套件有 167 个文件，单个测试就有 60s fulfillment 超时与大量 5–20s 真实等待。 · 来源 E9-F12 · 影响：跑全集时很可能被 SIGTERM 截断，表现为“测试失败”而不是“超时”，只有日志尾部看得出。 · 修复：超时改为参数/环境变量（默认更大，如 1800），并把额外参数透传，便于只跑子集。 · 验证：跑一次全集记录实际耗时。 · 复核：采信报告。
- **GA-109** · P2 · 位置 `PokiCore/Sources/PokiCore/Deadline.swift:12-47`；`PokiCoreTests/CoreTests.swift:34-43` · 根因：唯一测试只覆盖超时路径，且操作是忽略取消的死循环；没有成功路径，也没有“完成与超时同时发生”的竞态测试，而 ResumeOnce 的全部意义就是去重（全仓 grep ResumeOnce 为 0）。 · 来源 E9-F13 · 影响：ResumeOnce 双重 resume 或丢结果的回归不会被发现（前者会崩，后者会挂起）。 · 修复：新增两个测试：成功返回值；用受控 continuation 让操作在 timeoutTask 唤醒的同一时刻完成，断言恰好一次 resume。 · 验证：故意去掉去重应导致双重 resume 崩溃。 · 复核：采信报告。

#### 来自 E10（性能与资源）
- **GA-110** · P2 · 位置 `MuseSandboxRuntime.swift:113-121,264-280,305-313,394-397`；`MuseSandboxStatusBar.swift:339-350`；`MuseSandboxExecutionChainView.swift:28-52,139`；`PiLoop.swift:719-723`；`MuseSandboxTools.swift:303-314` · 根因：每个 delta 都把整段文本复制一遍（thinkingText + delta、output + "\n" + clean），`bounded` 每次对整串做字形计数；同一 @Observable 对象高频变更导致整条时间线视图失效；groups 又在 body 里反复重算。 · 来源 E10-F2 · 影响：20k 字符上限、5 字符 delta 时，单段思考约 4000 次更新，累计约 4×10^7 字符拷贝与同等数量字形计数，外加 4000 次整条时间线求值；长命令输出同理。 · 修复：改为原地追加（或可变缓冲），只在 UI 读取时截断；计数增量维护；delta 每 16–50ms 合批；groups 在 items 变化时缓存。 · 验证：单测按 5 字符 delta 追加到 20k，在 1k/5k/10k/20k 上画耗时曲线（当前近似二次）；Instruments 观察 appendThinking 与 body。 · 复核：已自查（270、311-312、394-397、113）。
- **GA-111** · P2 · 位置 `Chat/MessageBubble.swift:126-143,362-386` · 根因：回答缓存以完整源文本为 key，只到 300 条才淘汰最旧 50 条，单条没有大小上限；值是整段 AttributedString 或 [Block]。 · 来源 E10-F4 · 影响：长会话、长回答、反复重开的会话累积内存，峰值可达数百 MB 级（AttributedString 通常比源文本大数倍）。 · 修复：加 LRU + 总字节预算（例如 8 MB），或只缓存最近可见的 N 条；以 hash + 长度作 key，超阈值不缓存。 · 验证：单测循环渲染不同长度回答统计缓存总字符数；Allocations 观察峰值。 · 复核：采信报告（“数百 MB”为估算，需实测）。
- **GA-112** · P2 · 位置 `ChatModel.swift:371-376,632-635`；`SessionStore.swift:777,826-852,1144-1166` · 根因：entries 的 didSet 每次 persist()；save(chat:) 又做两次全量比较（revision 与 `session.entries != chat.entries`）和一次全量比较（850）；entries 被共享给 SavedSession 后又被 ChatModel 修改，触发 COW 复制；put() 每次线性查找。 · 来源 E10-F5 · 影响：长会话中每个 plan step、note、问题、工具步骤都会触发，与 Muse 流式叠加时更明显。 · 修复：save(chat:) 只比较 entriesRevision；put 用 id→index 字典；只在真正写盘时做一次快照。 · 验证：单测 measure 1000 条 entry 的 save 调用 100 次耗时。 · 复核：已自查（371-376；SessionStore 830-850）。
- **GA-113** · P2 · 位置 `App/AppModel.swift:289`；`Runtime/AppLog.swift:19-24`；`LogsUI/LogCenter.swift:48-84,155-175,257-274` · 根因：AppModel 的存储属性 `let log = AppLog.shared` 在 init 时求值；AppLog.init 同步调用 `store.recentLines(limit:)`；recentLines 用 queue.sync 读整个 poki-log.txt（默认上限 2 MB）再 split 取最后 600 行；LogCenter.init 还在主线程枚举目录并 reconcile。 · 来源 E10-F6 · 影响：每次冷启动都在关键路径上做 2–4 万行的完整 String + 行数组分配。 · 修复：从文件尾部按块读取直到凑够 600 行；LogCenter 初始化与 reconcile 移到后台；AppLog 初始行异步填充。 · 验证：放一个 2 MB 的 poki-log.txt，对比 StartupLog 的 first_frame_ms 前后差异。 · 复核：已自查（AppLog.init 19-24）。
- **GA-114** · P2 · 位置 `ChatModel.swift:1307-1339,1349-1368`；`Context/ContextArchiveStore.swift:47-60,85-93` · 根因：compactContext / restoreContextArchive 在 @MainActor 上，ContextArchiveStore.save 在调用线程 JSON 编码整个 archive 并写盘（archive 含压缩前的完整 transcript，可到 MB 级），load 用 Data(contentsOf:) + decode。 · 来源 E10-F7 · 影响：手动压缩、自动压缩前、恢复归档时的一次性卡顿；压缩本身也在主线程跑完整 transcript。 · 修复：编码/写盘/读盘放到 detached 任务，完成后回主线程更新；encoder/decoder 做成 static 常量。 · 验证：构造 1 MB archive，measure save/load 在主线程的耗时。 · 复核：采信报告。
- **GA-115** · P2 · 位置 `ChatModel.swift:1258-1262`；`ChatView.swift:211-216`；`Context/ContextBridge.swift:8-28`；`Context/TokenUsage.swift:99-101` · 根因：contextUsedTokens 在 lastContextTokens == 0 时调用 estimatedContextTokens(loop.messages)，把每条 AgentMessage 转成 ContextMessage（拼接字符串）再逐 scalar 计数；而 ChatView 在 body 里直接读它。 · 来源 E10-F8 · 影响：新会话首条消息发出到第一次 usage 回报之间、恢复没有 contextUsage 的会话、压缩后，每次 body 求值（滚动、输入、键盘）都 O(transcript)。 · 修复：缓存估算值（按 messages.count/最后 id 失效），或在 view 之外计算并发布。 · 验证：在 estimatedContextTokens 打 signpost，滚动与输入时统计调用次数与总耗时。 · 复核：采信报告。
- **GA-116** · P2 · 位置 `Modes/MuseAssets.swift:136,146-155,218-245`；`Modes/MuseWebView.swift:101,109` · 根因：静态资源处理器每次请求都 `Data(contentsOf:)` 整文件读入，Range 请求也整读再切片，scheme handler 没有任何缓存，WebView 每次 reload 都用 reloadIgnoringLocalCacheData。 · 来源 E10-F9 · 影响：Muse Web UI 约 2.5 MB（index-*.js 795 KB，三个 dragon mp4 约 1 MB），每次打开或刷新都全量重读；视频 Range 请求每个都读整个文件。 · 修复：按 URL 缓存 Data（或 mmap），Range 用 FileHandle 只读区间；非 index.html 资源允许默认缓存。 · 验证：在 handler 里计时并统计读取字节数。 · 复核：采信报告。注意：MuseWebView 目前在生产代码零引用（见 GA-119 的说明），此条的实际影响取决于该 Web 预览是否会被重新接线。

#### 跨报告合并的 P2 项
- **GA-117** · P2 · 位置 `Chat/Harness/PromptSkills.swift:282-284,306-309,134-143`；`PokiCore/Routines.swift:982-1012` · 根因：渲染时只对 body 做 neutralize，skill.name 与 description 原样插入 `skill_instructions` 包裹；validate 只禁 name 中的 /、反斜杠、换行与控制字符，允许尖括号；import 又不过 validate。 · 来源 **E1-F9 + E7-F4** · 影响：已安装或导入的指令技能可提前闭合包裹、伪造后续低优先级段落结构（技能由 owner 或沙箱安装，属提示结构混淆而非直接提权）。 · 修复：渲染时对 name/description 同样 neutralize/转义，或在 import 时重新 validate。 · 验证：在现有 SkillPluginInstallTests 用例上增加 description 与 name 变体，断言输出里只有 app 自己加的一个闭合标签。 · 复核：采信报告。
- **GA-118** · P2 · 位置 `Modes/MuseSandboxTools.swift:565-623`（584-588、596-606、610-618） · 根因：目录分支先对 resolved 目录做工作区前缀检查，再 `appendingPathComponent("SKILL.md")`，随后 attributesOfItem 与 Data(contentsOf:) 会跟随 SKILL.md 自身的符号链接，不再做根检查；相对目标的链接也能逃逸。 · 来源 **E3-F9 + E7-F5** · 影响：skill_install 文档承诺 path 必须留在 /var/poki/workspace，但可读进工作区外的宿主文件，能解析成技能格式时会被持久化并注入后续提示；若 SKILL.md 指向 FIFO 或设备文件，同步读取没有超时，会挂住工具调用。 · 修复：对最终 fileURL 再次 resolvingSymlinksInPath 并复查前缀，要求是普通文件，最好以 O_NOFOLLOW 打开。 · 验证：单测在工作区内建目录与指向工作区外的 SKILL.md 链接，断言拒绝。 · 复核：已自查（596-615）。
- **GA-119** · P2 · 位置 `App/WhatsNew.swift:37-38,183-191,283-293,453`；`Chat/PokiDetailsView.swift:1095-1097,1129-1142`；`PokiTests/WhatsNewDecisionTests.swift:286` · 根因：What’s New 目录仍是上游 0.5.0，而运行版本是 0.3.2-alpha：release(for:) 要求版本相等，About 的 matchingRelease 用 CFBundleShortVersionString，因此永远为 nil；测试还断言 catalog.version == 0.5.0。 · 来源 **E4-F6 + E8-F5** · 影响：About 的 What’s New 行永不显示；升级后的 What’s New 弹窗永不出现；`-pokiScreen whatsNew` 会展示与 0.3.2 无关的 0.5.0 内容。 · 修复：每个版本更新 catalog（或从 docs/releases 生成），并加测试断言 catalog.version == VERSION。 · 验证：安装 0.3.2 后 About 应出现 What’s New 行，内容与 docs/releases/0.3.2-alpha.md 一致。 · 复核：已自查（WhatsNew.swift:38）。
- **GA-120** · P2 · 位置 `Chat/MessageBubble.swift:743-753,777-822`（表格单元格 31-33） · 根因：WrappedAnswerText.body 每次求值都调用 breakable 与 plain；breakable(AttributedString) 对每个 run 逐字符新建 AttributedString 再 mergeAttributes；isCJK 对每个字符遍历 unicodeScalars；AnswerMarkdown/AnswerBlocks 的缓存只缓存解析结果，不缓存断行。 · 来源 **E4-F7 + E10-F3** · 影响：所有含长 URL/路径/base64/代码或中文的回答，每次聊天重绘（新消息、滚动、输入、键盘）都重跑，流式时 O(n²) 主线程卡顿掉帧。 · 修复：把断行并入已按 source 缓存的解析结果，或给 WrappedAnswerText 增加按 content 的缓存；isCJK 改用 Unicode.Scalar.Properties；代码块行数在 AnswerBlocks 阶段算一次。 · 验证：单测 measure 10k 字符回答的 breakable 耗时；SwiftUI Instruments 的 View Body 计数。 · 复核：采信报告。
- **GA-121** · P2 · 位置 `PokiCore/Routines.swift:608-628,668-673` · 根因：解码失败时只复制一份副本（624），`file` 仍是空的 MemoryFile；之后任何 withFile(true) 都会把新内容写回原路径。persist 又无条件把 schema 写成当前版本（672），未来 schema 的未知字段会被丢弃。 · 来源 **E6-F6 + E7-F7** · 影响：记忆文件损坏或降级后，用户第一次操作记忆就永久覆盖原数据（只剩带时间戳的副本）；从更新版本降级再升级也无法无损读回。 · 修复：把原文件 move 到一边并进入只读/待恢复状态，用户确认前不写；不支持 schema 时同样处理，或保留未知字段。 · 验证：写一个损坏（或 schema 3 带未知字段）的 agent-memory.json，启动后改一条记忆，断言原文件未被覆盖或未知字段仍在。 · 复核：已自查（Routines.swift 608-628、668-673）。
- **GA-122** · P2 · 位置 `PokiCore/Routines.swift:655-683` · 根因：withFile 在持锁状态下执行 body 并 `try? persist(file)`：一把锁同时保护内存与磁盘 IO，所有读者被写盘阻塞；persist 的错误又被吞掉，save/remember 仍报告成功（对照 saveTaskMemories 显式处理错误）。 · 来源 **E6-F5 + E7-F10** · 影响：磁盘满或文件保护锁定时，技能/记忆在内存里“保存成功”，重启后消失；Memory 页与聊天每次记忆变更都同步写盘，其他线程读被阻塞。 · 修复：锁内只取快照，锁外编码与写盘；写盘串行化并合并；withFile 把 persist 的错误抛给调用方或返回失败，由 save/remember 映射成 false 或工具错误。 · 验证：把 store.url 指向只读目录，save 一条技能，断言返回 false（当前返回 true）；写入大记忆文件时并发读并测读延迟。 · 复核：已自查（655-683）。
- **GA-123** · P2 · 位置 `muse/bin/muse-smoke.sh:7`；`muse/tests/test_muse_smoke.py`；`package.json:12`；`agent/package.json:11`；`poki-cli/package.json:18`；`deploy/cf-relay/package.json:9`；`desktop/app/package.json:9`；`.github/workflows/pr-checks.yml:77` · 根因：合并后的 Python/Node 测试套件没有被任何 CI 执行：.github 下 grep pytest、npm test、vitest、muse 均为 0；pr-checks 只跑 6 个发布契约 Node 文件。规模：根 test/ 50 个、agent 22、poki-cli 8、cf-relay 1、desktop/app 3、muse 1。 · 来源 E9-F2（**定级由 P1 下调为 P2**） · 影响：relay/agent 鉴权、MCP/HTTP、模型目录、发布脚本等路径的回归不会被合并流程发现。 · 修复：加一个 ubuntu job：muse-smoke、根 npm test、agent/poki-cli/cf-relay 的 npm test；Windows 不友好的 muse 测试标注仅 WSL/Linux。 · 验证：CI 日志出现各套件通过计数；故意破坏一个被覆盖的函数应使 job 变红。 · 复核：采信报告。下调理由见 §2.5。


### 2.4 专家之间的冲突与重叠：裁决与理由

| 主题 | 各专家口径 | 裁决 | 理由 |
| --- | --- | --- | --- |
| 共享会话取消 | E2-F16 定 P2（取消语义），E3-F2 定 P1（Stop 连坐终端与其它对话） | **P1**，合并为 GA-012 | E2 只看取消粒度的正确性；E3 指出了真实后果：在途写入被 SIGKILL、时间线卡片被冻结、终端长命令被杀。数据丢失面使它达到 P1。 |
| 命令输出无上限 | E2-F3 定 P1（截断前全量入内存），E10-F10 定 P2（逐行收集无上限） | **P1**，合并为 GA-013 | 同一根因的两个层次（reader 缓冲 + collectedLines）。后果是 Jetsam 杀掉整个 App，E10 自己也称其为最接近 P0 的风险；分层重复计数不应导致级别不同。 |
| SessionFileRegistry 主线程 IO | E6-F8 定 P2（锁内 IO、主线程 discover、索引写失败静默），E10-F1 定 P1（每文件重复枚举/规范化根目录） | **P1**，合并为 GA-015 | E6 没量化规范化成本；E10 给出 O((N+M)×S×D) 次 syscall 且发生在最常用入口（Files 页 onAppear），有 watchdog 风险。E6 的锁与静默失败部分作为同一项的次要症状保留。 |
| 备份主 actor IO | E6-F1 定 P1（无上限读取可 OOM），E6-F4 / E10-F11 定 P2（主线程编码与哈希） | **P1**，合并为 GA-014 | 同一段代码。OOM 会杀掉 App，属于 P1 的“可复现高影响缺陷”；纯卡顿部分不足以单独升级，但不应拆成两条让 P1 的那半被低估。 |
| 语音门控按 preference | E3-F8 定 P2 并标注“产品口径待确认”；E5 跨范围线索要求全局裁决；VoiceDirect 注释与 VoiceModeGateTests 明确断言这是有意设计 | **维持 P2**（GA-049），列入 §3 待拍板 | 代码、注释、测试三方一致，说明这是产品选择而非实现错误。真正的问题是 UI 文案宣称“严格互斥”与实际行为不符，属于口径统一，不是代码缺陷。 |
| 合并后端 CI 缺口 | E9-F2 定 P1 | **下调为 P2**（GA-123） | 这是过程/可维护性风险，没有已发生的功能失败证据；对照 GA-019（E9-F1）有 0.3.1 真机失败记录，故 GA-019 维持 P1。两者都建议尽早修。 |
| JIT 崩溃处理器 | E2-F1 定 P0 | **维持 P0**（GA-001） | 我逐项比对了 ISHKernel.m 与 cpu-offsets.h：偏移 832/840/920 对照 840/848/936。它在恢复路径上制造内存破坏，且影响所有 guest 进程，符合 P0。 |
| launcher fallback | E8-F1 定 P1 | **维持 P1**（GA-018） | 误标本身不致命，但 stub 被写进真实产物路径后不会被重建，可能导致发布版本缺少自动化/签名能力而 BUILD-INFO 声称 real。属发布完整性问题。 |
| E3 自报统计 | E3 摘要表写 P1=4、P2=5，但其清单实为 P1=3、P2=6 | 以清单为准 | 计数笔误，不影响条目本身。 |


### 2.5 证据不足、定级存疑条目与我的判定

| 条目 | 问题 | 我的判定 |
| --- | --- | --- |
| GA-033（E2-F5） | 报告自标 [推断]：kept /root 文件在 guest 不可见依赖 meta.db 语义 | 维持 P2；需真机验证（`cat /root/x`）。若证实则接近 P1（数据丢失）。 |
| GA-036（E2-F8） | 与运行中 fakefs 并发写 meta.db 的后果是推断 | 维持 P2；建议 Linux 专家补一个并发复现。 |
| GA-042（E2-F14） | snprintf 越界是确定的；“持锁永久 park”是条件性的 | 维持 P2；修复很便宜（clamp 长度），建议进 Batch 2 而非仅记录。 |
| GA-079（E7-F12） | 数据竞争需要 TSAN 才能坐实 | 维持 P2；修复方式简单（锁内回调）。 |
| GA-111（E10-F4） | “数百 MB”是估算 | 维持 P2，但要求实测后再决定优先级。 |
| GA-087（E8-F6） | 依赖 IPA 解包，我未复验 | 维持 P2；若再次解包确认缺失，Live Activity 小熊可升 P1（核心可见功能）。 |
| GA-028（E1-F12） | 是文档保证与实现的差距，不是确定的泄露 | 维持 P2；至少应改文档。 |
| GA-057（E4-F11） | 呈现丢失是概率性的 | 维持 P2。 |
| GA-005（E1-F1） | 凭据外发的严重性 | 我判定它**接近 P0**，但因需要特定操作序列且目标地址是用户自己配过的，维持 P1；若 baseUrl 域名可能被第三方接管，应升 P0。 |
| GA-123（E9-F2） | 原定 P1 | **下调 P2**（理由见 §2.4）。 |
| GA-116（E10-F9） | 性能影响依赖 MuseWebView 是否重新接线 | 维持 P2，但批次放到 Batch 3（当前是死代码路径）。 |


### 2.6 修复批次建议（按文件切分，避免写冲突）

**Batch 0 · 立即修（P0 与 P1 中的安全/数据问题）**：GA-001、GA-002、GA-003、GA-005、GA-006、GA-007、GA-008、GA-009、GA-010、GA-011、GA-012、GA-013、GA-014、GA-016。

| 子批 | 文件范围 | GA |
| --- | --- | --- |
| B0-A | `native/ios-app/Poki/Linux/ISH/ISHKernel.m` | GA-001 |
| B0-B | `native/ios/PokiCore/Sources/PokiCore/Routines.swift`、`Core.swift`、`native/ios-app/Poki/Modes/MuseSandboxTools.swift` | GA-002、GA-003、GA-016（同区域，必须同一修复者） |
| B0-C | `native/ios-app/Poki/Chat/ModelKeys.swift`、`PiLoop.swift` | GA-005、GA-006 |
| B0-D | `native/ios-app/Poki/Voice/VoiceDirect.swift`、`VoiceModel.swift`、`native/ios-app/Poki/Chat/ModelUses.swift` | GA-007 |
| B0-E | `native/ios-app/Poki/Linux/LinuxRootfsManager.swift`、`LinuxSandbox.swift`、`native/ios-app/Poki/Modes/MuseLinuxSandboxView.swift` | GA-008、GA-009、GA-012 |
| B0-F | `native/ios-app/Poki/Backup/` 全目录 | GA-010、GA-014 |
| B0-G | `native/ios-app/Poki/Sessions/SessionStore.swift` | GA-011 |
| B0-H | `native/ios-app/Poki/Linux/ISH/ISHShellExecutor.m`、`native/ios-app/Poki/Linux/LinuxShellExecutor.swift` | GA-013 |

**Batch 1 · P1 功能与集成**：GA-004、GA-015、GA-017、GA-018、GA-019。

| 子批 | 文件范围 | GA |
| --- | --- | --- |
| B1-A | `native/ios-app/Poki/Chat/ChatModel.swift`、`native/ios-app/Poki/App/AppModel.swift`（单一模式闸口） | GA-004 |
| B1-B | `native/ios-app/Poki/Modes/ModeModels.swift` | GA-017 |
| B1-C | `native/ios-app/Poki/Sandbox/SessionFileRegistry.swift`、`SessionFilesView.swift`、`SandboxPath.swift` | GA-015 |
| B1-D | `tools/pokimuse-build/build-ipa.sh` | GA-018 |
| B1-E | `native/ios-app/PokiTests/`（新增 guest 集成测试） | GA-019 |

**Batch 2 · 低风险 P2（有明确修复方案、不改产品行为）**：GA-020、GA-021、GA-023、GA-024、GA-025、GA-026、GA-027、GA-029、GA-030、GA-031、GA-032、GA-034、GA-037、GA-039、GA-040、GA-043、GA-044、GA-046、GA-047、GA-048、GA-050、GA-054、GA-060、GA-061、GA-064、GA-065、GA-066、GA-067、GA-068、GA-069、GA-070、GA-071、GA-072、GA-073、GA-074、GA-075、GA-076、GA-077、GA-078、GA-080、GA-081、GA-082、GA-083、GA-084、GA-085、GA-086、GA-088、GA-089、GA-090、GA-091、GA-098、GA-101、GA-102、GA-103、GA-104、GA-106、GA-108、GA-110、GA-112、GA-113、GA-114、GA-115、GA-117、GA-118、GA-120、GA-121、GA-122。

**Batch 3 · 仅记录（需产品口径、需真机/实测、或当前是死代码）**：GA-022、GA-028、GA-033、GA-035、GA-036、GA-038、GA-041、GA-042、GA-049、GA-051、GA-052、GA-053、GA-055、GA-056、GA-057、GA-058、GA-059、GA-062、GA-063、GA-079、GA-087、GA-092、GA-093、GA-094、GA-095、GA-096、GA-097、GA-099、GA-100、GA-105、GA-107、GA-109、GA-111、GA-116、GA-119、GA-123。

Batch 3 不是“永不修”：GA-049、GA-052、GA-087、GA-119、GA-123 在对应决策或证据到位后应升入 Batch 1/2。


---

## 三、需要用户拍板的产品口径问题

1. **语音与 Muse 的互斥程度**：Auto 且当前 active=Muse 时，手机语音是否应被禁用？现状按 preference 放行（GA-049），UI 文案却宣称两种模式严格互斥。
2. **Muse 下的 Split View**：是否彻底禁止分屏规划（GA-004 的修复方向已明确），还是要在 Muse 里保留“并排打开两个应用”的能力？若是后者，Muse 的“绝不操作 iPhone 应用”表述必须改。
3. **沙箱来源的技能/插件**：沙箱是否可以不经 owner 确认就写入共享 SkillStore/PluginCenter，并注入后续所有对话（当前可以，`MuseSandboxTools.swift:444,513`）？这决定 GA-002 与 GA-083 的边界。
4. **`/var/poki/app` 整个容器可读写**：是否保留？它包含偏好、会话库、技能/插件文件，是很宽的自修改面（E3 C4）。
5. **版本与品牌叙事**：App 版本以 0.3.2-alpha 为准还是 0.5.0（AGENTS.md 与 What’s New 目录仍是 0.5.0）？产品名在 UI/文档中统一为 Poki 还是 PokiMuse（GA-119、GA-086）？
6. **标识符双轨**：bundle id / app group 是 `io.github.stitchcc626.pokimuse`，而 URL name、Keychain service、队列名等大量使用 `nz.zheha.poki`（E8 跨范围线索）—— 是有意保留还是迁移遗留？
7. **keepUserData 的语义**：升级 rootfs 时 guest `/root` 应保留还是丢弃（GA-009）？“重置并清除用户数据”是否必须确保旧 /root 不再回来？
8. **Documents 里允许放什么**：`AgentBackup/`（记忆副本）与 `PokiSetup/`（签名身份、model-key）都在开启文件共享的 Documents 下（GA-003、GA-070）—— 是否必须迁出？
9. **Voice Off 的语义**：选择 Off 或 Go Voice 时，是否应清除已保存的 Mac 语音桥（GA-007 的修复方向之一）？
10. **发布与验证门槛**：`dist/` 下 IPA 与 BUILD-INFO 继续入库，还是迁到 Release-only？PokiUITests 与 muse 后端套件是否纳入 CI（GA-099、GA-123）？

<!-- END -->