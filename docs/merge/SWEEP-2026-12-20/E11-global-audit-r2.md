# E11 · 修复复审报告（r2）

- 仓库：`D:/workspaces/deepseekworkspace/pokimuse`，分支 `pokimuse`，基线 `cefe12c`；工作树含未提交修复（37 个已跟踪文件，+1585 / −339，另有 12 个新测试文件）。复审时 VERSION 已升到 0.3.3-alpha，工程 build 号为 9。
- 范围：Batch 0（GA-001、002、003、005、006、007、008、009、010、011、012、013、014、016）与 Batch 1（GA-004、015、017、018、019）。
- 方法：读 `git diff` 与修复后的源码逐项核对，不以修复者报告为依据；只读，没有运行 `xcodebuild`（lead 正在构建），没有派子代理，没有改任何源码。
- 复核标记：`[已自查]` 我读了修复后的源码；`[部分自查]`；`[未复核]`。

## 〇、结论速览

| 指标 | 结果 |
| --- | --- |
| 新引入的 P0 | **0** |
| 新引入的 P1 | **0**（另有 11 条新 P2/P3 观察，见 §2） |
| Batch 0/1 判定 | **closed 16、partial 3、still-open 0** |
| 未完全关闭 | **GA-011**（无用户可见提示）、**GA-017**（通用词仍误路由）、**GA-019**（仍无真正的 guest E2E） |
| 当前 P0 存量 | **0**（GA-001 已关闭） |
| 当前 P1 存量 | 18 条中 15 条关闭，3 条 partial |

总体判断：这批修复质量高，尤其是 GA-001（用生成宏 + `_Static_assert` 取代手写常量）、GA-002/003（把“能否写某页”收敛成 `MemoryPage.acceptsWrite`，并区分可信来源）、GA-004（单轮模式固化 + 独立纯谓词 + 单一手机闸口）、GA-018（用归档成员名而不是文件存在性判断 launcher）。没有看到为了“让测试变绿”而放宽断言的迹象；新增的 12 个测试文件都针对具体缺陷。

## 一、逐项核对

| GA | 判定 | 关键证据（修复后） | 说明 |
| --- | --- | --- | --- |
| GA-001 | **closed** | `ISHKernel.m:282-294`（include + 4 条 `_Static_assert`）、`:298-317` | 四项偏移全部来自 `cpu-offsets.h`/`offsetof(fiber_frame, jit_exit_sp)`；`*(bool *)` 与 JIT 的 `strb` 宽度一致；`fiber_frame` 以 `cpu_state` 开头（`frame.h:8-9`），因此 `cpu_ptr + LOCAL_jit_exit_sp` 正确。`[已自查]` |
| GA-002 | **closed** | `MemoryPages.swift:25-28`（`acceptsWrite`）、`:143`；`Routines.swift:1026`（`mergePages`） | import 现在按页合并：锁定页对非可信来源拒绝写入，可信来源补回 summary/locked 且永不解除锁。`[已自查]` |
| GA-003 | **closed** | `Routines.swift:724`（`importData(data, by: "restore", trustingSource: false)`）、`:985-1000` | 启动恢复不再继承 owner 锁与归属；`mergePages` 对未锁定页仍会导入内容（按设计）。残留：不可信内容仍以保留名 `restore` 作为 `savedBy`（见 §2 N6）。`[已自查]` |
| GA-004 | **closed** | `ChatModel.swift:863-866`（turnMuse 固化）、`:975-978`、`:938-941`、`:1414`（`plansSplitView`）、`:2049-2054`（模式闸口前置）；`AppModel.swift:2938-2952`（`museRefusal` 单一闸口） | 分屏规划与 `usesSplitView` 都受本轮模式约束；`performCall` 在 split-view 分支之前拒绝非 Muse 工具；`AppModel.runTool` 现在有统一闸口。`[已自查]` |
| GA-005 | **closed** | `ModelKeys.swift:718-723` | 模型点名的 Provider 不存在时返回 nil，不再回退到 current；`AccountDecisions.swift:146-157` 的 `guard let key else { return nil }` 让请求干净失败。`[已自查]` |
| GA-006 | **closed** | `PiLoop.swift:780-786,900-903`（`failureWords`）；`ChatModel.swift:1931` | 日志与返回值共用同一脱敏文本；direct 引擎的 catch 也做了清洗。`[已自查]` |
| GA-007 | **closed** | `VoiceDirect.swift:119`（`bridgeRuns`）；`VoiceModel.swift:1291`（`talkBridge`）、`:1303,1313`、`:1407`、`:1579-1583` | `canTalk`/`canTalkLive`/显示/`start()` 都走 `talkBridge`；`start()` 内的 `bridge` 是局部值，后续 live 分支不会再读属性。`[已自查]` |
| GA-008 | **closed** | `LinuxRootfsManager.swift:190-193`（installIfNeeded 拒绝）、`:258-262`（reset 先标记）、`:286-291`（reinstall 拒绝）；`LinuxSandbox.swift:583-593`（recovery 推迟）、`:877-916`（`resetRootfs` 串行化） | 删除前先置 `didResetWhileBooted`；运行中内核下 reinstall 一律拒绝并标记 relaunch；恢复路径不再直接替换 rootfs。`[已自查]` |
| GA-009 | **closed** | `LinuxRootfsManager.swift:243-250`（升级前 preserve）、`:268-273`（reset(false) 清除）、`:313-322`（preserve 无源时不动 staging）、`:397-410`（restore） | kept-data 生命周期现在绑定到 install/reset 状态转换。`[已自查]` |
| GA-010 | **closed** | `PokiMuseBackupService.swift:216-232`（checkpoint/rollback）、`:370-390`（`rollBack`）、`PokiMuseBackupLive.swift:95-110`（记忆回滚）、`:167-183`（先恢复后删除） | 失败会按节回滚并报告无法回滚的节；replace 的会话删除移到全部恢复成功之后。残留：checkpoint 读取失败时该节为 nil，回滚会静默跳过（§2 N8）。`[已自查]` |
| GA-011 | **partial** | `SessionStore.swift:426-428`（`unsaved`/`undeleted`）、`:476-499`（失败原因保留）、`:994-1000,1236-1290`（删除持久化并重试）、`:1300-1318`（上报） | 数据安全面已处理：失败会记录、下批重试、删除意图跨启动持久化、失败文件不再出现在列表。**但没有用户可见提示**：`unsaved`/`undeleted` 只被测试读取（`grep` 全仓无 UI 消费）。原条目要求“横幅或通知”，因此不能判 closed。`[已自查]` |
| GA-012 | **closed（附残留）** | `LinuxSandbox.swift:94-117`（owner/scope）、`:662-680`（per-command 取消）、`:804-888`；`ChatModel.swift:466-472`（每实例 owner）、`:1849-1857`；`MuseSandboxRuntime.swift:236-247` | 见 §3 专项裁决。`[已自查]` |
| GA-013 | **closed** | `ISHShellExecutor.m:40-280`（`ISHShellStreamBuffer`、`ISHShellLinePump`、行长压缩）、`:1402-1429`（锁内追加）；`LinuxShellExecutor.swift:267-347`（`LinuxOutputCollector`） | 每流 5 MB 上限、head/tail 各 256 KB，主队列最多一个待处理块；`file_read` 的 4 MB 预算仍在上限内。`[已自查]` |
| GA-014 | **closed** | `PokiMuseBackupService.swift:86-121`（`...InBackground`、`scanSandbox` 在 detached 任务）；`BackupSandbox.swift:96-135`（先看 size，再决定读取或分块哈希）、`:139-148`（`hash(fileAt:)`）；`PokimuseBackupView.swift:121,184-189,198-210`（`.task` + 后台入口） | 打开备份页不再在主线程读整个文件；超过 64 MB 的文件不再被读入后丢弃。`[已自查]` |
| GA-015 | **closed（附残留）** | `SessionFileRegistry.swift:83`（`@unchecked Sendable`）、`:426`（`safeURLs`）、`:501-530`（prune 锁外检查、锁内按快照删除）、`:565-570`（保存失败记日志）、`:635-660`（discover 锁外 inspect）、`:802-812`（roots 缓存）；`SessionFilesView.swift:258-280`（`reloadNow` 在 detached 任务）；`SandboxPath.swift:171-197`（增量拼接） | O(N×S×D) 的根目录重算已消除，主线程不再做 prune/discover。残留：`@unchecked Sendable` 依赖人工保证，建议用 TSAN 跑一次。`[已自查]` |
| GA-016 | **closed** | `Routines.swift:2480-2490`（`TaskMemoryWrite.actions` + `actionArguments`）、`:2497-2501`；`Core.swift:861-868`；`ChatModel.swift:2215` | 三处共用同一集合，write_page 不再在提交阶段被丢。`[已自查]` |
| GA-017 | **partial** | `ModeModels.swift:128-139`；`PokiTests/b1brouterTests.swift` | `poki` 与裸 `var` 已移除，`/var` 仍需显式路径；但“文件、目录、命令”等通用词仍单独命中（例如“把文件发给张三”“整理目录”仍进 Muse）。原条目的收窄建议只落实了一部分。`[已自查]` |
| GA-018 | **closed** | `build-ipa.sh:57-72`（`launcher_is_real` 用 `ar -t` 成员名判断、每次重建 stub、先删旧库） | 第二次构建不再误报 real；stub 源码变化必然重编。`[已自查]` |
| GA-019 | **partial** | `PokiTests/b1eguesttestTests.swift:1-42`（自述范围）、`:60-90`（宿主 `/bin/sh` 替身） | 没有真正启动 iSH 内核、挂载 rootfs、经 fakefs 执行 `/bin/sh`；测试自己承认“kernel itself is covered by the smoke below”，而 smoke 是人工清单。原验收条件（在 0.3.1 路由代码上应复现 `exit_code -1`）无法满足：替身不经过内核，在 0.3.1 上同样会通过。`[已自查]` |


## 二、修复是否引入新风险

我重点看了并发、取消、信任边界、路径约束、主线程与数据迁移六个方向。**没有发现新的 P0 或 P1**。以下是新出现的 P2/P3 观察，按影响排序：

| # | 位置 | 观察 | 级别 |
| --- | --- | --- | --- |
| N1 | `LinuxSandbox.swift:825-827` | `cancel(session:)` 现在只取消 owner 为 nil 的命令，而所有命令都带上了 owner（聊天是 `chat:<uuid>`，终端是 `muse-terminal`），全仓也没有调用点。它从一个有效 API 变成了“调用成功但什么都不做”的陷阱。 | P2 |
| N2 | `LinuxSandbox.swift:891-895,916` | `resetRootfs` 的 drain 最多等 10 秒，超时后只记一条日志就继续删除 rootfs。若某个 guest 进程拒绝退出，删除时它仍在写，原数据丢失风险在这里有一个窄窗口。 | P2 |
| N3 | `ISHShellExecutor.m:1398-1405` | EOF 时无条件 `pushLine:lineBuffer`；若 pending 非空且 lineBuffer 为空，会插入一个多余的换行。只影响显示与最终输出的尾部空白。 | P3 |
| N4 | `ISHShellExecutor.m:96-121,179-201` | 第二次压缩时，上一次写入的 marker 字节会再次被计入 `omittedBytes`，报告的省略字节数会偏大。 | P3 |
| N5 | `Routines.swift:1026-1067` | `mergePages` 对“已存在的页”会去重行 id，对“新页”不会：新页可能带入与其它页冲突的行 id，而注释明确说这会让 forget/undo 按 id 作用到错误的行。 | P2 |
| N6 | `Routines.swift:995` | 不可信来源的导入仍把归属写成保留名 `restore`（`isReserved` 为真）。现在不会带来锁，但将来任何按 `savedBy` 判断可信度的代码都会重新打开 GA-003。 | P2 |
| N7 | `AppModel.swift:2945-2950` | 新闸口读实时的 `modes.active`，而不是本轮固化的模式（与 GA-046 同类）；另外 `phoneFreeToolNames` 在 Muse 下放行 `screen_history`，它会读取手机屏幕，是否与“沙箱与 iPhone 隔离”的承诺冲突需要产品确认。 | P2 |
| N8 | `PokiMuseBackupService.swift:336-345` | `RestoreCheckpoint` 用 `try?` 读取各节；读失败的节是 nil，回滚时静默跳过，用户只会看到“部分节无法恢复”之外的成功假象。 | P2 |
| N9 | `native/ios-app/VERSION`、`project-base.yml:25-26`、`PokimuseUpdateService.swift:135`、`PokimuseUpdateDownloader.swift:454,487` | 版本升到 0.3.3-alpha，但 What’s New 目录仍是 0.5.0，`docs/releases` 没有 0.3.3 说明，UA 又手工改了一遍。GA-086 的“多来源”问题没有变好。 | P2 |
| N10 | `SessionFileRegistry.swift:83` | 类改为 `@unchecked Sendable` 并从 detached 任务使用。锁覆盖了 `entries`/`loaded`，其余是不可变 let，静态上成立；但仍建议跑一次 TSAN。 | P2 |
| N11 | `PokiMuseBackupService.swift`、`BackupSHA256.swift` | 文件末尾缺换行（`\ No newline at end of file`）。 | P3 |

另外两点值得记录的“好”变化：`PokimuseBackupFormat.swift:147-159` 把共享的 `JSONEncoder` 改成每次新建，这是对并发编码的正确修复；`PokiMuseBackupLive.swift:167-183` 把 replace 的删除移到全部恢复成功之后，消除了半删除状态。

## 三、GA-012 专项裁决

**问题**：`LinuxSandbox` 的公开 API 仍只有 `cancel(session:)`，修复改为依赖 run 任务取消（每个 ChatModel 固定 owner，Stop 不再做 session 级取消）。这够不够？

**我的裁决：对“一次 Stop 杀掉无关对话/终端”的数据丢失面，够了（closed）；对 API 形态，还不够。**

理由（`[已自查]`）：

1. `ChatModel.stop` 已删除 `LinuxSandbox.shared.cancel(session:)`（`ChatModel.swift:1849-1857`），改为 `loop?.stop()` + `task?.cancel()`（1856-1857）。
2. 任务取消经 `withTaskCancellationHandler` 的 onCancel 走 `cancelCommand(session:id:)`（`LinuxSandbox.swift:662-680,771-774`），只杀本命令的进程组，不再碰同 session 的其它命令。
3. 每个 ChatModel 有独立 owner（`ChatModel.swift:466-472`），终端用 `LinuxSandbox.terminalOwner`（`MuseLinuxSandboxView.swift:316`）；取消 epoch 按 `(session, owner)` 分键（`LinuxSandbox.swift:104-117`），因此聊天 Stop 与终端、聊天与聊天之间不再互相连坐。
4. `MuseSandboxRuntime.resetForStop` 只终结本轮 turnToken 的卡片（`MuseSandboxRuntime.swift:236-247`），终端手动命令保留自己的结束时间与状态；`museRuntimeUsed` 保证从未用过 Muse 的任务不碰运行时。

**还需要什么**：

- 删除或重新定义 `cancel(session:)`（N1）。它现在是“看起来能取消”的空操作；保留它就会有人在未来依赖旧语义。
- `resetRootfs` 的 drain 超时应当失败关闭（保留 rootfs 并报错），而不是带着在途进程继续删除（N2）。
- 如果 Duo 上可能同时存在两个终端表面，`terminalOwner` 应该带实例 id，而不是一个全局常量。
- 建议补一个 LinuxSandbox actor 级别的并发测试：同一 session 两个 owner，取消其中一个，断言另一个完成。`b1aownershipTests.swift:59-90` 目前覆盖的是 `cancels`/`ownerTag` 纯谓词与运行时卡片重置，不是 actor 内的并发杀进程行为。

## 四、GA-017 与 GA-019 的 partial 说明

**GA-017：接受为 partial。**
- 已修：`poki`（产品名）与裸 `var` 从正则移除，`/var` 仍按显式路径匹配；`b1brouterTests.swift` 覆盖了正反例。这两项是原条目里最严重的误路由。
- 未修：`文件、目录、命令、脚本` 等通用词仍单独命中。例如“把文件发给张三”“整理目录”在 Auto 下依然进入 Muse。
- 为什么接受：进一步收窄需要产品判断（用户说“文件”时到底想要什么），而且影响面只在 Auto；建议放到 Batch 2，与 `@沙箱执行` 标签的提示一起做，而不是阻塞本批。

**GA-019：接受为 partial，但保留为未满足的验收条件。**
- 已做：宿主侧替身用生产代码的 `/bin/sh` payload、`LinuxOutputCollector` 与结果格式化；覆盖了从不在启动路径上的生命周期闸门、rootfs 原子性（新加了可注入的测试初始化器）。这些有价值。
- 未做：没有任何测试真正启动 iSH 内核、挂载 rootfs、经 fakefs 执行 `/bin/sh`。原条目的验收方式（在 0.3.1 的路由代码上应复现 `exit_code -1`）无法满足，因为替身根本不经过内核，在 0.3.1 上也会通过。
- 为什么仍判 partial 而不是 closed：这一类回归（0.3.1 真机 `do_execve` 失败）正是要防的，而当前测试对它没有分辨力。
- 建议：本次已经在 `LinuxRootfsManager` 上加了测试初始化器，同样的做法可以用于 `LinuxSandbox`（注入 `isKernelBooted`/执行器），再写一个只在模拟器跑的 boot 测试；在此之前，把人工 smoke 清单作为发布阻断项并要求附日志证据。

## 五、需要 lead 继续处理的 cross-scope 项

1. **GA-046（P2，未修）**：本轮模式只在 `prepareSend` 固化；`performCall` 的门控（`ChatModel.swift:2049`）与新的 `AppModel.museRefusal`（`AppModel.swift:2945`）仍读实时 `modes.active`。运行中切换模式仍可能改变同一轮的工具边界。
2. **GA-049（P2，产品口径）**：语音门控仍按 `preference` 而不是 `active`（`VoiceDirect.swift:22` 的注释是明确的有意设计）。需要产品拍板，不是修复。
3. **GA-086 / GA-119（P2）**：版本现在是 0.3.3-alpha，What’s New 目录仍是 0.5.0，`docs/releases` 没有 0.3.3 条目，UA 仍硬编码三处。建议以 VERSION 为唯一源并在构建期断言。
4. **GA-032（P2）**：`models.listed.custom.<id>` 仍有两个写者。
5. **其余未列入 Batch 0/1 的 P2**：仍按首轮报告的批次 2/3 处理，本次修复没有触碰它们（例如 GA-024 Go 决策请求未禁重定向、GA-088 更新中心中文硬编码、GA-035/036/038 等）。
6. **工作树卫生**：`docs/merge/SWEEP-2026-12-20/` 与会话产物 `generated-images/` 目前是未跟踪文件；提交前请决定是纳入版本库还是加入 `.gitignore`。
