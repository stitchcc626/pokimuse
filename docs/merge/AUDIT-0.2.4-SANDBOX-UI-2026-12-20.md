# 审计报告：PokiMuse 0.2.4-alpha 沙箱/权限/时间线/气泡（静态阶段）

- 审计者：auditor-r5（独立只读审计）
- 日期：2026-12-20
- 范围：工作区 `D:\workspaces\deepseekworkspace\pokimuse` 当前 git diff + 未跟踪文件（task-24..27），对应 v8 需求四块 + 多智能体/独立审计。
- 约束：只读审计，唯一写入本文件；未改源码、未 commit。
- 结论口径：**P0 无；P1 见下（需主控处置/补证）；P2 为规格偏差、可维护性与测试质量问题**。静态结论与待验证证据分开列出，最终验收 verdict 待主控补齐构建/IPA/Release/真机证据后再定。

## 0. 结论摘要

### P1（需在发布前处置或由主控明确接受并记录）

1. **Fakefs 事务/改名修复没有接入生产路径，运行时缺陷未被修复**
   - `LinuxFakefsMetadata.ensureDirectory/renamePath/removePath` 全仓库仅 `native/ios-app/PokiTests/LinuxFakefsRepairTests.swift` 调用；生产只有 `LinuxRootfsManager.installIfNeeded()` 里的 `repairWorkspace()`（`Poki/Linux/LinuxRootfsManager.swift:158,205,315-319`）。
   - `native/ish/libs/libfakefs.a`、`libish.a`、`native/ish/patches/*` 本版无任何改动；boot 之后 guest 的 mkdir/rename/remove 仍走旧 iSH kernel，故“建目录几处记录同事务、改名改原记录、改名成空壳删不掉”的运行时行为没有被这份改动改变，只能等下次启动 `repairWorkspace` 自愈。需求原文要求的是运行期同事务与改名保留原记录，当前实现最多覆盖“开机自检修孤儿”。
   - 即便日后接线，`renamePath` 只重写 `meta.db` 的 paths 行，不移动 `rootfs/data/<old>` 宿主数据（测试 `LinuxFakefsRepairTests.swift:239-241` 还断言目标宿主目录不存在）；作为生产改名路径会把内容留在旧路径、新路径呈空壳。
   - `repairWorkspace` 的 `orphanPathsRemoved` 直接删除缺 `stats` 行的所有 paths（含 `/var/poki/workspace` 下用户内容），会让宿主上仍有文件的条目在 guest 中消失（可恢复但用户可见数据丢失）。

2. **越狱高权限只有 API/展示，没有任何执行入口；而且 `/var/poki/system` 的文件工具路径在生产默认系统根下不可用**
   - 全仓库生产代码没有 `runRootCommand`/`systemProcessList`/`systemTools`/`launchDaemon` 的调用（仅 `DevicePrivilege.swift` 自身与 `DevicePrivilegeTests.swift`）；`DevicePrivilegeView` 只有刷新按钮与只读能力列表。需求 3 的“脱沙盒/root/系统目录读写/系统进程/系统工具/守护进程”除了 `/var/poki/system` 文件映射之外没有接入会话/工具/UI 执行路径。
   - 唯一接线的 `/var/poki/system` 读写走 iSH 进程自身权限（App 仍是 mobile uid，不是 root shell）；普通越狱设备上 App 进程并不因 elevated 模式变成 root，系统目录写权限实际上取决于签名 entitlement/越狱环境，需真机证明。
   - `MuseSandboxTools.fileURL`（`Poki/Modes/MuseSandboxTools.swift:265-286`）的包含判断为 `checked == rootPath || checked.hasPrefix(rootPath + '/' )`。生产默认 `systemRoot` 为 `/`（`DevicePrivilegeConfiguration.systemRoot`），`rootPath` 解析为 `/`，`rootPath + '/'` 变成 `//`，任何 `/var/poki/system/...` 文件路径都会判定越界并报错；该分支只在测试里用 `/opt/poki-system` 验证过（`SandboxCapabilityAccessTests.swift`），生产默认值下不可用。

3. **entitlements 受限键带来的安装/启动风险未验证**
   - `native/ios-app/project-base.yml:137-151` 给 `Poki` target 写入 `platform-application`、`com.apple.private.security.no-sandbox`、`com.apple.private.security.container-required=false`、`com.apple.private.skip-library-validation`、`com.apple.developer.kernel.increased-memory-limit`、`com.apple.developer.kernel.extended-virtual-addressing`、`com.apple.developer.networking.multicast`、`get-task-allow`。IPA 构建用 `project-external.yml`（仅 include project-base），因此这些键会进入外部 IPA 工程的 entitlements。
   - 受限 entitlement 不在签名描述文件授权范围时，iOS 可能在安装/启动阶段拒绝（不是运行时自动 fallback 到 basic）；注释中“普通签名器会忽略/剥离、App 自动回退”的假设未经证据验证。多播 entitlement 还会与现有多播用途叠加，需要 Provisioning 支持。
   - 必须对最终 IPA 实测提取的 entitlements（`ldid -e` / `codesign -d --entitlements :-`）并在非越狱设备完成安装+启动验证；若失败需要提供不含受限键的默认可安装构建。

### P2（规格偏差 / 质量与测试 / 文档）

1. 时间线：思考卡图标用橙色 `lightbulb.fill`（背景淡蓝满足）；命令卡图标是绿色 `terminal` SF Symbol，不是需求示意的 `>_` 文本；`appendThinking` 聚合时不更新“最后卡片 id”，流式增长期间不触发自动滚底；思考/命令卡片展开详情把输出与命令放在同一层，未做到“输出默认收起”的二级折叠（如需求本意如此）。
2. 时间线与代码块的新增用户可见文案硬编码（`深度思考`、`手动命令`、`（无输出）`、`收起详情`、`原始输出`、`已重置 Alpine rootfs…`、`Copy`/`Show all`/`Collapse`/`CODE` 等），未走 `ModeCopy.text`/xcstrings；`DevicePrivilegeSnapshot` 的能力 detail 为英文硬编码并在中文设置页原样显示。因此“l10n 0 gap”只表示 catalog 无缺失键，不代表新增 UI 已三语本地化。
3. 气泡：`AnswerBlocks` 只有 text/table/code，没有“图片块级满宽独立+横向滚动”的实现；`MessageBubbleLayout.tablePinsHeaderRow = true` 但视图没有任何表头吸顶逻辑（常量被测试断言 true，形成虚假覆盖），首列固定同样未做；助手气泡左右边距 10pt（row inset 0）与用户/其他行 16pt 不同，与“上限屏宽减边距与用户气泡同级”中的“同级”存在 6pt 差异需产品确认；fenced code 的语言标签/按钮未本地化。
4. 测试：全部新 XCTest 未实际运行（主控已说明未跑 XCTest/真机）；Fakefs 单测自建与假设一致的 schema（真实 rootfs 副本验证是 worker 汇报，未作为可复现脚本入库）；`LinuxFakefsRepairTests` 的 rename 测试断言“目标宿主数据目录不创建”，固化了不完整语义；时间线只测模型 helper，无 SwiftUI 展开/滚动/计时器测试、无 PiLoop/ChatModel 集成测试；`testTableAndCodeScrollConfigurationIsAlwaysHorizontal` 只断言常量。
5. 工程：`docs/releases/0.2.4-alpha.md` 尚不存在；`docs/merge/IMPLEMENTATION-0.2.4-alpha.md` 亦无；`AnswerBlocks` 解析 fenced code 时对未闭合围栏回退为文本（流式行为合理），但 `split` 只在源码含 `|`/```/~~~ 时才进入拆分，纯 text 路径不经 code 检查符合预期，可接受。

## A. Fakefs 审计

### A1 静态核对（通过项）

- 用本仓库 `native/ish/resources/alpine-rootfs.zip` 内 `alpine-rootfs/meta.db` 实际提取核对：schema 为 `CREATE TABLE meta (id integer unique default 0, db_inode integer)`、`CREATE TABLE stats (inode integer primary key, stat blob)`、`CREATE TABLE paths (path blob primary key, inode integer references stats(inode))`、索引 `inode_to_path on paths (inode, path)`，与 `LinuxFakefsMetadata` 注释/测试 fixture 一致；520 stats/520 paths，无孤儿/悬空；path 全部为 blob；根路径为零长 blob（inode 1）；stat 为 16 字节 blob，根与 `/var` 的 mode = 16877 (0o040755, little-endian)；`/var/poki`、`/var/poki/workspace` 在根包中缺失，正是 repair 需要补齐的场景。
- 事务实现：`inTransaction` = `BEGIN IMMEDIATE` + 成功 `COMMIT` + 异常 `ROLLBACK`（`LinuxFakefsMetadata.swift:449-459`）；`ensureDirectory`/`renamePath`/`removePath`/`repairWorkspace` 均整体在一个事务中；`openDatabase` 以只读校验 schema、不创建库，缺库/损坏/表不对返回 nil 或抛错；`busy_timeout=1000ms`。
- `renamePath`：canonical 拒绝相对路径、`..`、NUL；拒绝 `from=='/'`/`to=='/'`、移入自身子树、目标是源祖先；先查源存在与目标子树为空，冲突抛 `destinationExists` 并回滚；逐行 UPDATE 校验 `changes==1`；保留 inode/stats；`removePath` 只删无 paths 引用的 stats（硬链接共享 inode 保留，测试覆盖）；`repairWorkspace` 幂等（第二次 totalRepairs=0，测试覆盖）。
- 启动顺序：`LinuxSandbox.prepare()` 先 `guard !didResetWhileBooted`，随后 `installIfNeeded()`（内部在 `isInstalled` 早返回与 fresh install/`restoreKeptUserDataIfNeeded` 之后调用 `repairWorkspace`），之后才 `kernel.boot`、`PokiFsRouter.shared.install()`、`provisionGuest()`（`LinuxSandbox.swift:103-150`）。repair 在 kernel 打开 meta.db 之前，且处于路由 hook 安装之前，不会误走宿主映射；`didResetWhileBooted` 路径正确跳过。

### A2 问题

- **P1：运行期事务/改名未修复**（见摘要 P1-1）。生产只跑 `repairWorkspace`；`ensureDirectory/renamePath/removePath` 是测试专用死代码。绑定在 `native/ish/libs/libfakefs.a` 的 iSH kernel 仍是旧实现，boot 后用户/模型在 `/var/poki/workspace` 执行的 mkdir/rename/rm 行为与 0.2.3 相同；原缺陷（ls 报不是目录、改名空壳删不掉）在本次运行期间仍可能出现，重启才由 repair 清孤儿/补父链。
- **P1（设计，若接线即事故）：`renamePath` 不迁移宿主 `data/` 内容**，仅改 paths 行；制造“新路径空壳、旧路径残留”。
- **P2（数据可见性）：`orphanPathsRemoved` 删除缺 stats 的路径行**。`.workspace` 下真实用户文件若仅因 stats 丢失而悬空，节点对 guest 消失；建议改为按需补 stats（区分“缺 stats”与“确认孤儿”）或至少把被删路径记入日志/隔离清单。
- **P2（性能）：repair 每次冷启动对全部 paths 做祖先逐条 `lookupInode`（520 基线可忽略，数万文件时 O(N×depth) 在 boot 前同步执行，需真机大工作区冷启动实测）。
- **P2（边界）：`ensureHostDirectory` 基于 `FileManager.createDirectory(withIntermediateDirectories:)`，若 `rootfs/data` 下存在指向外部的宿主 symlink（guest 无法直接创建宿主 symlink，但宿主目录可被其他手段污染），会沿链接在外部建目录；生产 repair 路径固定且输入主要来自 meta.db，风险低，记录即可。另若某祖先宿主路径是普通文件，`ensureHostDirectory` 抛 `.ioFailure` 会使整次 repair 回滚并返回 nil（日志后继续 boot），不会半修复，属安全失败。
- **待验证**：worker 声称用临时 modulemap 跑 6 组 + 真实 rootfs meta.db 副本修复 PASS，但仓库只有 fixture 测试（`LinuxFakefsRepairTests.swift:371-380` 自建相同 schema）；真实副本验证不可复现，请主控提供命令/日志或补为脚本。真实 boot 后 rename/mkdir 的运行时行为本次无改动，需真机实测；若无法真机，需在 Release 说明中明示“仅开机自检修复孤儿，运行期由 iSH 原生实现决定，必要时重启复原”。

## B. 时间线审计

### B1 静态结论（满足项）

- 模型：`MuseSandboxTimelineItem`（id/token/kind/title/toolName/command/arguments/output/thinkingText/failed/startedAt/endedAt），`timeline[200]` 上限；`duration(now:)` 运行中随 now 增长、`endedAt` 后固定，`displayDuration` 秒级向下取整；`formatCount` 0..999 精确、≥1000 为 `nK`（测试覆盖 499/999/1000/1499/2000/负数）。
- 顺序：`startThinking` 注册 token；`appendThinking` 仅当最后一项是“同 token 且未结束的 thinking”时合并，否则在末尾追加新卡（命令卡之后的新 delta 自动插入到命令卡后），token 不匹配忽略；`endThinking` 仅结束同 token 末尾运行中的 thinking；`startThinking` 会关闭上一段未结束 thinking 卡；`resetForStop` 清 `activity`/`thinkingRunToken` 并给所有未结束卡打 `endedAt`；`finishCommand` 按 token 找最后一个匹配命令卡且只结束一次（重复/过期 finish 不重写）；`appendOutput/appendCommand` 只追加到对应 token 卡（按 token 定位）。跨 run 由 ChatModel 的 `runToken + sessionID` guard 与 runtime `thinkingRunToken` 双层隔离；`clearTerminal(includingTimeline:)` 默认保留 timeline，显式清空后旧 token 不能复活卡片（测试覆盖）。
- 耗时与命令：`startActivity(title:toolName:command:arguments:at:)` 立即插入运行中命令卡；ChatModel `performCall` 用 `MuseSandboxRuntime.commandCardContent(toolName:arguments:)` 提取 `command`（shell_execute 取原始命令；其他工具为 `toolName key=value…`）与完整 pretty JSON arguments；`LinuxSandbox` 执行完成经 `finishActivity(failed:)` 固定耗时；手动终端命令 `startManualCommand` + `finishCommand` 也生成卡片。
- 事件接线：`PiLoop.run` 新增默认参数 `onThinkingDelta/onThinkingEnded`（对现有调用源兼容），订阅回调在 `thinkingDelta` 时 `await MainActor.run` 转发、`toolCallStart`/`messageEnd(.assistant)` 调用结束、`prompt` 结束后再兜底结束一次（中断/错误不遗留运行卡）；订阅闭包本身是 async（既有 `await MainActor.run` 用法），不会因新增 await 破坏。`ChatModel.runModel` 仅在 `museActive` 时启动 thinking token；`ChatModel.performCall` 仅在 `MuseSandboxTools.handles` 且 `museActive` 时创建命令卡与 `finishActivity`，`defer clearActivity`。
- UI：`MuseSandboxTimelineView` 竖排圆角卡片（淡蓝底 0.12 + 灯泡图标；命令浅灰底 + 绿色 terminal 图标 + tool_title + 右侧耗时），思考卡显示标题+数量，命令卡运行中用 `TimelineView(.periodic(... by:1))` 每秒刷新，结束显示固定耗时（失败红色），默认收起、点击整卡展开、箭头旋转、`expandedIDs` 独立维护、LazyVStack 滚动、底部锚点自动滚底、`muse.timeline*` accessibility id 齐备；`MuseLinuxSandboxView` 以时间线为主视图，原始输出默认收起为 190pt 折叠区，清空按钮同时清时间线/终端；`MuseSandboxStatusBar` 在 `modes.active == .muse` 时才显示（`MuseSandboxStatusBar.swift:135-141`），内嵌精简时间线面板（最大 190pt、最近 60 条），0.2.3 模式门控未被破坏；终端入口/状态条标识符保留。

### B2 风险/偏差

- **P2 视觉细节**：思考卡图标为橙色 `lightbulb.fill` 而非蓝色系；命令卡用 `terminal` 图标而非 `>_` 字面；需求“淡蓝+灯泡”是否要求图标也为蓝需确认。
- **P2 自动滚动**：`onChange(of: items.last?.id)` 只在新增卡片时滚底，思考 delta 合并增长、命令输出增长不触发滚底；长命令运行中用户可能看不到最新行。
- **P2 展开语义**：命令卡展开内容 = `$ command` +（非 shell 工具）arguments + output 一次全展示；没有“输出默认收起”的独立折叠层。
- **P2 多会话并发**：`MuseSandboxRuntime.shared` 是全局单例，`thinkingRunToken` 单值，`startThinking` 会覆盖前一个 token；若同一进程两个 Muse 会话同时运行模型，先启动者后续思考 delta 会被丢弃（当前 ChatModel 单活跃会话假设下不触发）。
- **待验证**：`PiLoop`/`ChatModel` 新增回调未跑 XCTest，也无覆盖“delta→toolCallStart→startActivity→finish→下一段 thinking”的集成测试；仅有模型层单测（`MuseSandboxTimelineTests.swift` 15 个用例，覆盖顺序/token/耗时/边界/手动命令/兼容旧 API）。真机 UI（展开、滚动、计时跳秒、状态条 190pt 是否挤压 0.2.3 布局、键盘与输入栏）均无截图证据。

## C. 权限审计

### C1 静态结论（满足/安全项）

- `DevicePrivilege`：basic 初始 snapshot、`refreshAtLaunch` 用 `Task.detached(.utility)` 不阻塞调用并只调度一次；`refresh()` 在 detached 任务中执行；`performRefresh` 用注入 probes（默认只读 stat/access、URL scheme）收集越狱证据；命中后依次验证 root `id -u == 0`、系统目录读+写探针、ps、系统工具、launchctl，任一失败即回 basic、记录 `fallbackReason`、`router.setSystemRoot(nil)`；`runRootCommand` 等在 basic 返回 `.unsupported` 不伪造输出；`LaunchDaemonAction load/unload` 校验绝对路径+NUL 并 `shellQuote`；`spawnAndWait` 使用 posix_spawn 重定向 /dev/null 输出到私有 0600 临时文件、轮询 waitpid 超时 SIGKILL、清理临时文件、读文件后删除；root 候选按 `geteuid()==0` 与 `/var/jb/{sudo,su,sh}` 顺序，`access(X_OK)` 过滤。
- 越狱检测：设备路径列表 `/var/jb`、Cydia、sshd、MobileSubstrate 等 + 可写路径 + `cydia/sileo/zebra` scheme；`#if targetEnvironment(simulator)` 过滤 `/usr/sbin/sshd` 且不追加 `/bin/bash`，避免普通模拟器误报；模拟器上写路径 `/usr/bin` 等通常也不可写。普通设备理论上 `/bin/bash` 不存在（但非绝对，见风险）。scheme 查询依赖 `project-base.yml` 新增 `LSApplicationQueriesSchemes: cydia,sileo,zebra`。
- `PokiFsRouter`：basic 真实 bucket `/var/poki/app`→app 容器、`/var/poki/files`→Documents、`/var/poki/shared`→`SharedContainer.url`（回退 App Support/Poki/Shared）；`hostPath/translate` 先拒绝 `..` 组件，session bucket→real→system 顺序，边界用 `matches` 防止 `/var/poki/apple` 误匹配；`reverse` 先 session（仅 knownSessionDirs）、再 real 中按 host base 最长前缀（Documents 嵌套在 app 容器内时胜出，测试覆盖）、最后 system；`setSystemRoot(nil)` 清空且测试覆盖；`prepareDirectories` 不删除/不改真实 bucket 内容（测试覆盖）；`MuseSandboxTools.fileURL` 在 Swift 侧解析 symlink 并校验 root 包含、拒绝 `..`、只允许 basic roots（elevated 时追加 system），写文件根路径本身被拒。
- 并发/限制：移除 `LinuxSandbox` 的 3 并发 gate，改为无上限（`concurrentCommandLimit=nil` 文档/测试）；`prepare` 改为 `preparing + prepareWaiters` 单次准备，错误会 resume(throwing:) 给等待者；每个命令仍独立 `commandID`、epoch 取消检查、`withTaskCancellationHandler` 取消、记录 pid 防竞态杀进程组；`ISHKernel` fork guard 默认 `NO` 并提供运行时开关 `setForkGuardEnabled:`（boot 时不再安装 guard、运行时启用才启动 pressure source）；`ISHShellExecutor` 增加 `USER=root`/`LOGNAME=root`；`LinuxShellExecutor.script` 增加 `HOME=/root USER=root LOGNAME=root`、标准 PATH、`umask 022`；`provisioningScript` 生成带单引号 URL 的 apk main+community repo、创建/修正目录权限、空 repositories 写入/非空逐条 grep 追加，未改宿主文件；失败仅日志不阻断 prepare。
- `DevicePrivilege` 硬件/网络探测使用 ProcessInfo/getifaddrs/resolv.conf/volume resource values，无硬编码上限；只在设置页展示 summary，无网络发送。

### C2 风险/问题

- **P1 高权限未接线 + system 文件工具默认不可用**：见摘要 P1-2（含 `MuseSandboxTools.swift:280-283` 根路径 `/` 拼接 bug）。
- **P1 entitlements 签名风险**：见摘要 P1-3。补充：`project.yml`（完整工程）的 entitlements 段覆盖为仅 networkextension 属性，而 IPA 用 `project-external.yml` include base 会带上全部受限键，两个工程行为不一致；`get-task-allow:true` 与私有限制键不适合作为对普通分发/签名器“无害”的默认真值。
- **P2 根 shell 超时只杀直接子进程**：`spawnAndWait` 超时 `kill(pid, SIGKILL)` 后仅等待直接子进程，`sudo/su/sh -c` 派生的孙进程可能存活；探针命令短小风险有限，但作为通用 `runRootCommand` 入口建议使用进程组/`setpgid`+`kill(-pgid)`。另 `waitpid` 返回 -1（如 EINTR）会直接视为退出且不 kill 子进程。
- **P2 响应属性误报风险**：`defaultFileExists('/bin/bash')` 在非越狱设备若因系统未来变化/某些环境存在会误报；`isWritable` 用 App 自身权限。方案是失败自动回退 basic 不崩溃（满足需求 3），但会把原本 basic 可用的用户标记为 jailbreakDetected，UI 需准确说明“检测到但未提权”。
- **P2 并发安全待实测**：移除 gate 后 iSH 内核/壳执行器在多命令并发（尤其同 session 多个 shell_execute + 手动终端）下的线程安全、取消杀进程组、prepare 等待者取消语义只做了静态审查；原 3 并发上限可能本来是为稳定性设置，去掉后需压力/长时真机验证（同时注意 `withTaskCancellationHandler` 的 `onCancel` 会取消该 session 所有 in-flight 命令，这是既有语义，并发增大后影响面变大）。fork guard 默认关闭意味着 guest fork 炸弹可直接把 App/设备拖入 Jetsam，符合“去人为上限”需求但需要在 Release 说明风险边界。
- **P2 观测/刷新**：`DevicePrivilege.performRefresh` 与 `refreshNow`/`refreshAtLaunch` 并发可能各自 setSystemRoot 后快照后写覆盖；建议串行化刷新。`refreshAtLaunch` 使用 `[self]`（单例无泄漏）。
- **待验证**：`provisioningScript` 在真实 rootfs `/etc/apk/repositories` 现有内容下的行为（是否已有不可达源）、`apk add build-base git` 网络可达性、`ensureBuildTools` 无任何调用者（只是 API，模型用 shell apk 直接安装即可）；真机越狱检测 false positive（普通设备 + 模拟器）、root shell 超时清理、/var/poki/{app,files,shared} 在 Files 的读写、App 容器写权限、`SharedContainer.url` 是否存在 entitlement 回退、移除并发 gate 后的稳定性，均需真机/日志证据。

## D. 气泡审计

### D1 静态结论（满足项）

- 宽度：`MessageBubble` incoming 从 `HStack + 60pt Spacer` 改为满宽 `VStack`，内部 text 块 `frame(maxWidth:.infinity)` + 水平 18pt 内边距 + `pokiBubble`，外层 `.padding(.horizontal, 10)`；`ChatTranscript` 对 `.poki` 行取消 16pt row inset（`ChatView.swift:851,973-977`），仅 `.poki` 助手回答受影响，user/request/guest/question 行保持 16pt；outgoing/guest 分支原样保留（320 上限、气泡背景、clipShape、contextMenu 复制、accessibilityLabel、tail 逻辑不变）。会话列仍 `frame(maxWidth: 720)`。手算 390pt 设备：助手内容可用 370pt（≈95%），不再是旧的 390-32-60=298（≈76%），满足“不再 70% 收缩/上限屏宽减边距”。
- Text 仍为聊天气泡（`WrappedAnswerText` 包在 `pokiBubble` 内）；table/code 作为独立满宽卡片（`frame(maxWidth:.infinity)` + 自己的圆角背景/边框），不套气泡背景，顺序按 `AnswerBlocks` 切分保持。
- `AnswerBlocks` 新增 fenced code：``` 或 ~~~，≥3 个字符，信息串首个词作语言，闭合要求同字符且长度≥开启、缩进≤3 空格、非 tab；未闭合围栏与缩进代码保持文本；table 识别与流式测试兼容（MessageMarkdownTests 增量位移检查增加“进入代码块”白名单）；`AnswerCodeBlock` 等宽字体、语言标签、复制按钮、>14 行折叠/展开、`HorizontalScrollArea` 横向滚动+渐隐+指示；`AnswerTable` 始终包 `HorizontalScrollArea`（移除 `ViewThatFits` 直出分支）；`HorizontalScrollArea` 用 GeometryReader content 宽度 preference + viewport 宽度 + `onScrollGeometryChange(contentOffset.x)` 计算左右渐隐（`scrollEdges` 纯函数被测：无溢出/起点/中段/终点/超界/未知视口），`showsIndicators` 与 `scrollIndicators(.visible)`，`scrollBounceBehavior(.basedOnSize)`；`TableCell` 与正文改用 `WrappedAnswerText`，长英文/URL/路径（非 CJK、无空白连续 token >12 字符）每字符间插入 ZWSP，仅作用于显示副本，`accessibilityLabel` 与 Copy/剪贴板用原始文本，AttributedString 版本保留 run 属性。

### D2 风险/偏差

- **P2 缺图片块**：需求 4 提到“表格/代码/图片块级满宽独立、各自横向滚动”，`AnswerBlocks` 无 image 分支，MessageBubble 无 Markdown 图片块实现（只有既有胶囊图标）；若助手回答需渲染图片则未实现，需主控确认范围。
- **P2 表头吸顶/首列固定未做**：`tablePinsHeaderRow` 常量声称 true 但 TableView 无 sticky header/first column 实现，测试只断言常量；`tablePinsFirstColumn=false` 诚实记录。需求“表头可吸顶/首列可固定”只做成首行强调/视觉表头；“可吸顶”若为硬验收则缺实现。
- **P2 边距“同级”措辞**：助手左右 10pt，用户/其他行 16pt；若要求助手气泡与用户气泡左右边距同级，需统一为 16pt（或把 `assistantHorizontalMargin` 调到 16）；当前实现是“小边距”而非与用户同级。
- **P2 复制含 ZWSP 的间接路径**：显示 Text 带 ZWSP，整体 `contextMenu` Copy 用原始 `text`；但用户在气泡内长按选择/系统“拷贝”选中文字会复制到 ZWSP（Text selection 默认未开启，当前气泡无 textSelection；TableCell 也无选择菜单）。链接若走 AttributedString link 属性，ZWSP 只改显示字符不改 URL 属性，但需 UI 验证链接点击/复制。
- **P2 代码块按钮/标签英文硬编码**，未本地化；>14 行折叠判断无单元覆盖 `visibleCode` 边界等于 14 行（等于时不可折叠，逻辑正确）。
- **P2 渐隐依赖 iOS 18 `onScrollGeometryChange`**（工程最低 iOS 18，成立）；`HorizontalScrollArea` 的 contentWidth preference 在内容宽度动态变化（如表格流式更新）时刷新正常，但切换暗色/动态字体后需重算，未见测试。
- **待验证**：`MessageBubbleLayoutTests` 用 UIHostingController 对 `MessageBubble(incoming)` 单独量尺寸（390×4000）验证满宽与长路径换行，未在完整 ChatTranscript 中验证 row inset 与 720 上限组合；无代码块/表格渐隐/展开/复制的 UI 测试；无动态字体 Accessibility 尺寸、游客/outgoing 回归测试（仅静态确认分支未改）。

## E. 工程/版本/并发审计

- 版本：`native/ios-app/VERSION` = `0.2.4-alpha`；`project-base.yml` MARKETING_VERSION=`0.2.4-alpha`、CURRENT_PROJECT_VERSION=`5`；`tools/pokimuse-build/build-ipa.sh` 默认 build 5；`PokimuseUpdateDownloader`/`PokimuseUpdateService` User-Agent 更新为 `0.2.4-alpha`；源码中未检出残留 `0.2.3`（grep 限 Poki/**/*.swift 与 project-base）。
- **P2 文档缺失**：`docs/releases/0.2.4-alpha.md` 不存在（0.2.3 及以前都有），`docs/merge/IMPLEMENTATION-0.2.4-alpha.md` 不存在；本审计报告即 `docs/merge/AUDIT-0.2.4-SANDBOX-UI-2026-12-20.md`。Release 前需补齐版本说明、验证摘要与未验证/限制（尤其 P1 的运行期 fakefs 与受限 entitlements 风险）。
- **P2 本地化**：新增 `MuseSandboxTimelineView`/`MuseLinuxSandboxView`/`MessageBubble`(代码块)/`DevicePrivilege`(detail) 文案大量硬编码中文或英文，未进 `Localizable.xcstrings`；catalog 3459 keys/0 gap 只能说明既有 catalog 完整，新增硬编码字符串不会被 l10n 脚本发现。
- **P2 未跟踪/改动文件**：24 个已修改 + 9 个新文件，32 个 Swift/ObjC 文件；未发现对 `native/ish` 预编译库/patches 的改动；新文件应被 xcodegen sources glob 纳入（Poki/PokiTests 目录下），需以构建日志确认所有新文件确实参与编译与测试 target。
- **并发任务结果**：task-24..27 的改动均已落盘且互不冲突（fragments 分属不同文件）；build job 进行中，未产生 0.2.4 IPA/Release 产物（build/release 仅有 0.2.3 及以前）；本环境无法访问主控的 WSL 构建进程，未运行 XCTest/真机。
- **静态编译风险点（供 build 日志核对）**：`MuseSandboxTimelineItem` 同时定义 `var duration`/`func duration(now:)` 与 `var displayDuration`/`func displayDuration(now:)`，依赖 Swift 属性与方法重载区分，若编译器报 ambiguous/invalid redeclaration 需改名；`PiLoop.run` 新增带默认值参数位于 `onText` 之前，需确认所有既有调用（含测试）仍匹配；`AnswerBlocks` 从 private 改为 internal 并被测试引用，`@MainActor` 隔离需所有调用方在主 actor（MessageMarkdownTests 已 @MainActor，MessageBubbleLayoutTests 已 @MainActor）；XcodeGen 生成后 `Poki.entitlements`/`Info.plist` 为 gitignore 产物，需确认 IPA 中实际 entitlements。

## F. 待主控补齐的最终证据（收到后更新 verdict）

1. 整体 Release 构建日志（确认 32 个 Swift/ObjC 文件编译通过、xcodegen 成功、无新增 warning-as-error/签名步骤异常），以及 `VERSION`/`MARKETING_VERSION`/`CURRENT_PROJECT_VERSION` 在最终 IPA Info.plist 中一致（0.2.4-alpha / 5）。
2. XCTest 真跑结果（PokiTests 全部，含新增 LinuxFakefsRepairTests/DevicePrivilegeTests/MuseSandboxTimelineTests/MessageBubbleLayoutTests/SandboxCapabilityAccessTests/MessageMarkdownTests），区分“通过/失败/未执行”。
3. 最终 IPA 路径 + SHA256、IPA 内二进制实际 entitlements（`ldid -e` 或 `codesign -d --entitlements`）、非越狱设备安装+冷启动结果（验证受限 entitlements 不阻断安装/启动）。
4. Release 页面/说明（docs/releases/0.2.4-alpha.md 或 GitHub/Gitee Release 内容），确认版本号、变更说明与限制声明。
5. 真机/模拟器 live 与应用证据：Muse 时间线竖排卡片（思考卡数量/淡蓝灯泡/展开、命令卡 tool_title/实时与固定耗时/展开命令+输出、多轮滚动、思考命令交错）、状态条嵌入不破坏 0.2.3 模式门控与终端、满宽气泡+表格/代码横向滚动渐隐、长路径换行；若无法越狱，需提供 fallback 截图/日志（basic 正常、elevated 探测失败回退不崩溃）并接受 P1-2 作为“未验证/限制”。
6. 对 P1-1 的处置决定：是补 iSH kernel 事务/rename 修复（若可行），还是正式降级需求 1 为“仅启动自检修复 + 运行时依赖 iSH 原生实现”，并在 Release 说明明示；对 P1-2 是接线 root shell/ps/launchctl 到用户/模型入口并修 `/var/poki/system` 根为 `/` 的包含判断，还是明确 elevated 仅提供 /var/poki/system 文件映射的验收范围；对 P1-3 的最终签名方案。