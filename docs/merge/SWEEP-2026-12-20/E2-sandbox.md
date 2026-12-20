# e2-sandbox 审查报告

- 仓库：`D:/workspaces/deepseekworkspace/pokimuse`，分支 `pokimuse`，基线 HEAD `cefe12c`（0.3.2-alpha）。
- 范围：`native/ios-app/Poki/Linux/**`、`native/ish/include/**`、`native/ish/resources/**`、`native/ish/patches/**`，以及 `Poki/Linux` 的 Swift/ObjC 桥接。
- 方法：只读静态审查；`alpine-rootfs.zip` 只在 `%TEMP%` 解包核对（未改仓库）；对照 `third_party/nanoMuse` 与 `docs/merge` 实现记录；未运行 `xcodebuild`、未上真机。
- 标注：`[已验证]` 代码/资源可复核；`[推断]` 由代码路径推导、未真机复现。

## 结论摘要

| 级别 | 数量 | 摘要 |
| --- | --- | --- |
| P0 | 1 | JIT 崩溃处理器使用过期的 `cpu_state`/`fiber_frame` 偏移，在信号处理器里写错字段并把宿主 SP 设为错误值 |
| P1 | 3 | rootfs 重置/重装与已 boot 内核、在途命令无互斥；命令输出在截断前全量入内存；`keepUserData` 生命周期不一致 |
| P2 | 13 | 元数据修复的原子性与并发、输出与 UTF-8 边界、校验器覆盖、provisioning 验证、executor 资源路径、DNS 刷新、取消语义、prepare waiter 收尾 |

最严重的是 E2-F1：它位于信号处理器内，一旦 JIT 代码发生 SIGSEGV/SIGBUS，错误偏移会直接破坏 CPU 状态和宿主栈指针。与实际用户路径最相关的是 E2-F2/F3/F4。

## 发现清单

### E2-F1 JIT 崩溃处理器使用过期的 `cpu_state` / `fiber_frame` 偏移
- 严重级别：P0
- 位置：`native/ios-app/Poki/Linux/ISH/ISHKernel.m:283-286,308-313`；对照 `native/ish/include/ish/cpu-offsets.h:33,51,53-54`、`native/ish/include/ish/asbestos/guest-arm64/gadgets-aarch64/gadgets.h:182-187`
- 证据：
  ```
  ISHKernel.m
  283 #define CRASH_CPU_pc 272
  284 #define CRASH_CPU_segfault_addr 832
  285 #define CRASH_CPU_segfault_was_write 840
  286 #define CRASH_LOCAL_jit_exit_sp 920
  
  cpu-offsets.h
  33 #define CPU_pc 272
  51 #define LOCAL_jit_exit_sp 936
  53 #define CPU_segfault_addr 840
  54 #define CPU_segfault_was_write 848
  ```
  同一批头文件的 `gadgets.h:182-187` 用宏写寄存器：`str x8, [_cpu, #CPU_segfault_addr]`、`strb wzr, [_cpu, #CPU_segfault_was_write]`，即 JIT 实际写的是 840/848；而 `ISHKernel.m:308-309` 写的是 832/840。
- 根因：`struct cpu_state` 增加 `excl_val2`（832）后 `segfault_addr`/`segfault_was_write` 后移 8 字节；`struct fiber_frame` 因 16 字节对齐与后续字段使 `jit_exit_sp` 位于 936。`ISHKernel.m` 的四个手写常量只同步了 `CPU_pc`，其余三个是旧布局。按 `cpu.h`/`frame.h` 逐字段计算（`cpu_state` 因 `__uint128_t` 按 16 对齐，大小 880）与 `cpu-offsets.h` 完全一致，排除头文件过期的可能。
- 影响面：任何在 JIT 代码中发生 `SIGSEGV`/`SIGBUS` 的路径（并发 CoW 导致的陈旧 TLB 指针正是该处理器存在的目的）。处理器把 `guest_addr` 写入 `excl_val2`，把 `was_write` 写入 `segfault_addr` 的低 4 字节，并从 `fiber_frame.value[3]` 读出的值覆盖宿主 `SP`；从信号上下文返回时栈指针错误，结果是崩溃或内存破坏，而不是恢复。影响所有 guest 进程。
- 修复方案：删掉手写常量，直接使用 `CPU_OFFSET(segfault_addr)`、`CPU_OFFSET(segfault_was_write)`、`offsetof(struct fiber_frame, jit_exit_sp)`（`emu/cpu.h`、`asbestos/frame.h` 已提供），并加 `_Static_assert`；同时复核注释中“`_cpu` 在 x1”的约定是否仍成立。
- 验证方式：静态编译断言；在模拟器上构造 JIT 页错误或在 lldb 中给 handler 断点，检查写入地址；信号路径无法用普通单元测试覆盖。

### E2-F2 rootfs 的重置/重装与已 boot 的 guest、在途命令没有互斥
- 严重级别：P1
- 位置：`native/ios-app/Poki/Linux/LinuxRootfsManager.swift:220-239,251-264`；`native/ios-app/Poki/Linux/LinuxSandbox.swift:421-539`（尤其 `527-539`）；触发点 `native/ios-app/Poki/Modes/MuseLinuxSandboxView.swift:336-345`
- 证据：
  - `reset` 先 `discardExistingRootfs()`，之后才 `if (ISHKernel.shared.isBooted) { didResetWhileBooted = true }`（`LinuxRootfsManager.swift:227-236`）：删除在前、标志在后；若 `discardExistingRootfs()` 抛错，标志永远不会设置，rootfs 可能已被部分删除。
  - `reinstall` 同样在删除后才设置标志（`:256-262`）。
  - 已 boot 的恢复路径 `recoveryAction == .reinstallRootfs` 会进入 `reinstallRootfs`（`LinuxSandbox.swift:480-485,527-539`），直接 `reinstall(keepUserData:true)`；而同一文件的 `installAndValidateRootfsForBoot` 在 `:276-283` 明确写着 “Never replace the rootfs under a running guest kernel”。
  - `reinstallRootfs` 之前没有 `cancel`/`stopAll`/等待 `inflight` 清空（`LinuxSandbox.swift:107-116,718-736`）。
  - `MuseLinuxSandboxView.resetRootfs` 在 MainActor 直接调用 `reset`，不取消会话命令（`MuseLinuxSandboxView.swift:336-345`）。
- 根因：`LinuxRootfsManager` 是普通单例，与 `LinuxSandbox` actor、在途命令、已 boot 内核之间没有共享互斥或代际；`didResetWhileBooted` 是事后标志而非事前闸门。
- 影响面：reset/reinstall 期间运行的所有 shell/file 工具命令。写入落在已 unlink 的 inode，relaunch 后丢失；旧内核的 SQLite 连接可能在新建 `meta.db` 路径上创建 journal；rootfs 内的包与配置被替换。用户从“重置并清除用户数据”确认框进入时尤其严重。
- 修复方案：rootfs 变更入口统一走 `LinuxSandbox` actor 或加锁；变更前 `cancel` 所有会话并等待 `inflight` 清空；内核已 boot 时只标记 `needsRelaunch`，把实际重装推迟到下次启动；在任何删除前设置 mutation/didReset 标志且失败也不清除；`prepare` 的 waiter 路径同样复查该标志。
- 验证方式：单元测试注入延迟 executor，在命令运行中调用 reset/reinstall，断言命令被取消/等待、且删除前 `didResetWhileBooted` 已为 true；真机日志确认不存在“旧内核 + 新 rootfs”同时写入。

### E2-F3 命令输出在截断前全量入内存，64 KB 限额不能防止 OOM
- 严重级别：P1
- 位置：`native/ios-app/Poki/Linux/ISH/ISHShellExecutor.m:1023-1158,1160-1190`；`native/ios-app/Poki/Linux/LinuxShellExecutor.swift:149-166`；`native/ios-app/Poki/Linux/LinuxSandbox.swift:690-703,743-775`
- 证据：`readPipe` 把每个 chunk 追加到 `lineBuffer`/`outputBuffer`；`processLines` 把每一行追加到 `outputBuffer` 并 `dispatch_async(main)` 调 `lineCallback`（`:1178-1188`）；`LinuxShellExecutor` 的 `lineCallback` 又把每一行存进 `collectedLines`（`:161-166`）；`LinuxSandbox.maxOutputBytes` 的截断只在命令结束后的 `finishCommandResult` 执行（`:701`）。
- 根因：限额只在结果返回时施加，不在生产端施加；stdout/stderr 两份 `NSMutableString`、`collectedLines`、最终 `String` 至少三份副本。
- 影响面：`yes`、`cat` 大文件、`find /`、构建日志等。主线程每行一个 block，内存与主队列同时增长，最终被 Jetsam 杀掉（整个 App，包括其它会话）。
- 修复方案：在 reader 内维护 head/tail 环形缓冲，超过预算即丢弃中段并计数；给 `lineBuffer` 单行上限；合并/限流 line 回调；只在调用方需要时保留 `collectedLines`。
- 验证方式：用假输出源灌 100 MB，断言峰值内存与最终长度受控；真机跑 `yes | head -c 200000000` 观察不被杀。

### E2-F4 `keepUserData` 生命周期不一致：清除后仍会回灌、升级时又会丢弃 /root
- 严重级别：P1
- 位置：`native/ios-app/Poki/Linux/LinuxRootfsManager.swift:54,100-104,155-215,220-239,251-264,268-278,324-337`
- 证据：
  - `reset(keepUserData:false)` 不删除 `LinuxRootfsKeptData`；下一次 `installIfNeeded` 的 `restoreKeptUserDataIfNeeded()`（`:324-337`）会把它灌回新 rootfs。
  - `preserveGuestRootForReset()` 在 `data/root` 不存在时直接 `return`（`:270`），旧的 kept 数据保留。
  - 版本/架构不匹配走 `installIfNeeded` 的丢弃路径（`:199-201`），不调用 `preserveGuestRootForReset`；只有 `reset`/`reinstall` 调用（`:223-225,253-255`）。注释 `:44-46` 说 version mismatch “triggers a move-aside and reinstall”，实际 `discardExistingRootfs` 最终会回收该树。
- 根因：kept-data 的生命周期没有绑定到 install/reset 的状态转换，三个入口各自为政。
- 影响面：用户点了“重置并清除用户数据”后旧 `/root` 仍可能回来；App 升级换 rootfs 时 `/root` 静默丢失。`LinuxSessions` 工作区不受影响，但 `/root` 下用户或 agent 的文件受影响。
- 修复方案：`reset(false)`/`reinstall(false)` 删除 kept 目录；`preserve` 无源时清空 kept；`installIfNeeded` 在丢弃旧 rootfs 前统一 preserve（或明确不保留并在 UI 说明）；用一个 `pendingKeptData` 状态表达。
- 验证方式：单测 `reset(true) -> reset(false) -> install`，断言 kept 不存在且新 `/root` 不含旧文件；版本号变更测试断言 `/root` 被保留。

### E2-F5 恢复的 `/root` 文件没有对应的 meta.db 行，guest 很可能看不到
- 严重级别：P2
- 位置：`native/ios-app/Poki/Linux/LinuxRootfsManager.swift:324-337`；`native/ios-app/Poki/Linux/LinuxFakefsMetadata.swift:445-467`；`docs/merge/SANDBOX-FORENSICS-NANOMUSE.md` §6.4
- 证据：`restoreKeptUserDataIfNeeded` 只做 `copyItem(at: keptUserDataRoot, to: installedRoot)`，全仓没有为这些路径写 `paths`/`stats` 的代码；`repairWorkspace` 第 4 步只遍历 `allExistingPaths`（`:451-459`），不会发现新的宿主文件。forensics 记录 `fakefs_rebuild` 也只遍历旧 `paths`。
- 根因：恢复了数据树，但没有恢复/合并元数据。
- 影响面：`keepUserData` 宣称保留的 `/root` 新文件在 guest 中不可见；下一次版本升级丢弃 rootfs 时彻底丢失。[推断，依据 meta.db 语义与 forensics]
- 修复方案：重装后合并旧 `meta.db` 的 `/root` 子树 rows/stats，或扫描 `data/root` 并补齐目录/文件节点；至少把文档改为“仅恢复归档内已有路径”。
- 验证方式：guest 新建 `/root/x`，`reset(keepUserData:true)` 后重装，断言 `cat /root/x` 成功。

### E2-F6 backing-store 保护是前缀式：祖先与兄弟目录仍可经 `/var/poki/app` 访问
- 严重级别：P2
- 位置：`native/ios-app/Poki/Linux/PokiFsRouter.swift:107,121,141-150,326-351,370-379`；`native/ios-app/Poki/Linux/LinuxShellExecutor.swift:39-46,55-113`
- 证据：`realHostPath` 只拒绝 candidate 落在 `rootfsPath` 或 `LinuxSessions` 之内（`:334`）；candidate 是它们的祖先时照常返回。按代码，`hostPath(forGuest: "/var/poki/app/Library/Application Support/Poki", session:)` 返回 `<app>/Library/Application Support/Poki`。shell 守卫只归一化尾部 `/` 与 `/./`，不折叠中间的 `//`、`./`，也不拒绝 `..`：`rm -rf /var/poki//workspace`、`/var/poki/workspace/..` 都能绕过。
- 根因：前缀白名单无法表达“某目录的后代受保护”；保护依赖路径字符串而不是目录边界。
- 影响面：guest 能对 rootfs/LinuxSessions 的父目录执行操作。确定的后果包括删除 App 容器内其它数据（偏好、缓存、数据库）、对父目录 chmod 使后续 fakefs 访问失败、访问 `LinuxRootfs.installing-*`/`.linux-rootfs-broken-*`/`LinuxRootfsKeptData` 等不在 backing roots 内的兄弟目录；若 fakefs 对父目录执行宿主 rename，还可能整体搬移 backing store 使根路径守卫失效（该 C 层行为需真机确认）。
- 修复方案：把 backing/session 的祖先目录从 app 桶排除（或让 app 桶只映射独立子目录），或对祖先做只读；shell 守卫至少拒绝任何含 `..` 的目标并折叠 `//`/`./`。
- 验证方式：单测断言 `hostPath(".../Poki")` 为 nil 或只读、`hostPath(".../LinuxRootfsKeptData/x")` 为 nil；真机尝试移动父目录后确认根路径仍可 exec。

### E2-F7 `repairWorkspace` 的宿主移动与 DB 重命名不是崩溃原子的
- 严重级别：P2
- 位置：`native/ios-app/Poki/Linux/LinuxFakefsMetadata.swift:333-373,351-372`
- 证据：`moveHostDataIfPresent` 先移动宿主树，再 `renamePath`；只有同步 catch 才回滚（`:356-368`）。进程若在两者之间被杀，下次运行 `workspaceNeedsQuarantine` 看到的是“stat 有效”而返回 false（`:499-504`），`ensureDirectory` 新建空 workspace（`:967-969`），数据留在 `.broken-*` 且 DB 行仍指向 workspace。
- 根因：跨文件系统与 DB 的两步操作没有持久化意图日志。
- 影响面：崩溃/Jetsam 时 workspace 文件“消失”（实际仍在磁盘），后续安装可能回收 broken 树。
- 修复方案：先写 intent 文件（workspace -> quarantine），下次启动完成或回滚；或先 DB 重命名再移动宿主并记录双向映射。
- 验证方式：测试在 move 之后注入进程终止，重跑 repair 断言数据被找回。

### E2-F8 `repairFakefsMetadata` 可在内核已 boot 时运行
- 严重级别：P2
- 位置：`native/ios-app/Poki/Linux/LinuxRootfsManager.swift:155-160,357-361`；`native/ios-app/Poki/Linux/LinuxSandbox.swift:199-243,421-539`；`native/ios-app/Poki/Linux/LinuxFakefsMetadata.swift:680-700,748-758`
- 证据：`installIfNeeded` 的“已安装”早返回也调用 `repairFakefsMetadata()`（`:155-160`）；`prepareLocked` 每次 prepare 都先走 `installAndValidateRootfsForBoot`（`:199-215`）。provisioning 超时（`.timeout` 非 retryable）会把状态置 `unhealthy`（`:224-243`），下一次 prepare 从 `unhealthy` 继续，此时内核已 boot。repair 用独立 sqlite3 连接 `BEGIN IMMEDIATE`、`busy_timeout 1000ms`（`:693`），可能删除/重命名 fakefs 已缓存的 `paths`/`stats`。
- 根因：repair 被设计为“boot 前”，调用点没有 `isBooted` 闸门。
- 影响面：[推断] 与运行中的 fakefs 并发写 `meta.db`；删除 stat 可触发 `inode_read_stat_or_die` -> `die` -> 线程永久 park（见 E2-F14），表现为沙箱卡死；最坏 `meta.db` 不一致。
- 修复方案：`guard !ISHKernel.shared.isBooted` 才 repair；booted 时延后到下次启动；或让 fakefs 提供事务化 API。
- 验证方式：在已 boot 的设备上触发 provisioning 超时再重试，观察 SQLite busy 日志与 guest 是否卡死；单测注入 isBooted。

### E2-F9 `truncate` 在 `maxBytes < headBytes + tailBytes` 时不遵守上限
- 严重级别：P2
- 位置：`native/ios-app/Poki/Linux/LinuxSandbox.swift:90-92,701,743-775`
- 证据：默认 `headBytes = tailBytes = 32 KB`；函数只用 `maxBytes` 判断 `total > maxBytes`（`:751`），但 `headEnd` 用 `headBytes`、`tailStart` 用 `tailBytes`，`omitted = max(0, total - headLength - tailLength)`（`:768-770`）。`total=100KB, maxBytes=8KB` 返回约 64KB + marker；`total=64KB+1, maxBytes=64KB` 时结果比原文还长。
- 根因：预算只用于守卫，没有按 `maxBytes` 分配 head/tail。
- 影响面：调用方传较小 `outputLimit` 时输出超限或内容重复；默认情形 marker 使结果超过 64KB 契约。当前唯一小预算调用是 file_read 的 `4MB+1KB`（实际不触发），属潜在 API 缺陷。
- 修复方案：`budget = max(0, maxBytes - markerReserve)`，`head = min(headBytes, budget/2)`，`tail = min(tailBytes, budget - head)`；`total <= maxBytes` 直接返回。
- 验证方式：单测覆盖 `maxBytes < head+tail`、`total == maxBytes+1`、多字节边界。

### E2-F10 reader 对跨读的多字节 UTF-8 序列会退化成 Latin1
- 严重级别：P2
- 位置：`native/ios-app/Poki/Linux/ISH/ISHShellExecutor.m:986-1021,1090-1115`
- 证据：`lastCompleteUTF8Length` 对“只有不完整序列”的 pending 返回 0（如 `[E4]`、`[E4,BD]` 都返回 0）；调用方 `if (safeLen == 0 && pendingBytes.length > 0)` 直接把整个 pending 按 Latin1 解码并清空（`:1095-1101`）。正确做法是保留不完整序列等待下一次 read。已用同逻辑模拟验证 `[E4] -> 0`、`[E4,BD] -> 0`、`[E4,BD,A0] -> 3`。
- 根因：把“尚未完整”当成“非法 UTF-8”。
- 影响面：中文/emoji 输出在 pipe 分片恰好落在字符中间、且下一次 read 只有 1 个 continuation byte 时变成乱码（file_read 的 guest 路径、终端输出）。
- 修复方案：`safeLen == 0` 且 pending 是“可能合法的未完成前缀”时保留，不 fallback；只有确定非法 lead 才 Latin1；或改成增量 UTF-8 状态机。
- 验证方式：单测按 `[E4]`、`[BD]`、`[A0]` 三次 read 喂入，断言最终得到“你”。

### E2-F11 rootfs 校验器没有覆盖动态链接器与 meta 表，损坏时恢复路径无法收敛
- 严重级别：P2
- 位置：`native/ios-app/Poki/Linux/LinuxSandboxHealth.swift:172-176,189-280`
- 证据：`checkedPaths` 只有 `/bin`、`/bin/sh`、`/bin/busybox`；宿主只检查 `data/bin/busybox` 非空和 `data/bin/sh` 存在；schema 只查 `paths`/`stats`（`:264-269`）。实测归档 `data/bin/busybox` 含 `/lib/ld-musl-aarch64.so.1`（ELF PT_INTERP 字符串 offset 568），`data/lib/ld-musl-aarch64.so.1` 723480 B 且 meta.db 有行。删除链接器后 busybox 仍被判“健康”。
- 根因：校验项是存在性冒烟，不是可执行闭包。
- 影响面：链接器/库/meta 表损坏时 `validate == .healthy` -> recovery 只 reprovision/probe -> 两次失败 -> `needsRelaunch`；重开 App 后依旧，永远不触发 reinstall。用户只能手动重置。
- 修复方案：校验 ELF PT_INTERP 对应文件（meta 行 + 宿主文件）与 meta 表存在；或在未 boot 时直接 exec 一次探针（那才是真证明）。
- 验证方式：删除链接器的 meta 行/宿主文件，断言 `validate == .corrupt`，恢复路径应 reinstall。

### E2-F12 provisioning 的“成功”没有验证
- 严重级别：P2
- 位置：`native/ios-app/Poki/Linux/LinuxSandbox.swift:315-332,355-357`
- 证据：脚本没有 `set -e`，`mkdir`/`chmod` 都带 `2>/dev/null`，最后 `echo ...` 必然返回 0；`didProvision` 只看 `exitCode == 0 && !timedOut`。
- 根因：用 shell 退出码代表所有前置步骤。
- 影响面：`/etc/apk/repositories` 写失败、`/tmp` 权限错误等都被当成功；后续 `apk`/`pip` 失败，模型收到难以归因的错误。
- 修复方案：`set -e` 并逐项检查，或输出结构化 marker 在 Swift 侧验证；至少验证 repositories 内容与目录权限。
- 验证方式：注入只读 `/etc/apk` 或坏目录，断言 provisioning 返回失败。

### E2-F13 `executeExecutable` 的错误路径与 argv 处理
- 严重级别：P2
- 位置：`native/ios-app/Poki/Linux/ISH/ISHShellExecutor.m:390-448,463-515,587-640`
- 证据：
  - node 分支对 argv 越界只 `break`（`:482,491`），命令会带截断参数继续运行；非 node 分支返回错误时已在 `become_new_init_child` 之后，创建出的 task 和已 `dup` 的 real fd 没有回收（`:504-509`）。
  - `stdin/stdout/stderr` 的 `adhoc_fd_create` 失败时只跳过赋值（`:403-448`），task 可能缺少 stdio 却继续执行。
  - `task->files->files[0..2] = ...` 直接覆盖 fdtable 槽位，没有 `fdtable_get`/`fd_close`（`:415,433,447`）；[推断] 若该表来自 `fdtable_copy`（iSH 的 fork 语义），旧 fd 引用会泄漏。
  - `ctx.guestPid`/`task_start` 在前，`_activeExecutions` 注册在后（`:596-604`）；若 shell 在注册前退出，退出通知找不到 ctx，只能等超时。stdin 管道通常避免这一点，但 `stdinData == nil` 的路径没有保护。
  - stdin writer 在 `_readerQueue` 上同步 `write` 整个 `stdinData`（`:614-631`）；命令不读 stdin 时会长期占用一个并发队列线程。
- 根因：错误路径与正常路径的资源所有权不统一；注册顺序放在了可能触发回调的 `task_start` 之后。
- 影响面：失败命令泄漏 task/fd/线程；node 命令参数错误；极端情况下完成回调丢失直到超时。
- 修复方案：先注册 ctx 再 `task_start`，统一 cleanup 释放 task 与 fds；fdtable 槽位用 `fd_close` 替换；node 分支同样返回错误；stdin 写入改为非阻塞或独立串行队列。
- 验证方式：单测注入超长 argv、fd 创建失败，断言 task/fd 数不增长；现有 `leakGuardStatus` 可作观测。

### E2-F14 `embedded_die_handler` 的 snprintf 长度未截断，且永久 park 线程可能持有锁
- 严重级别：P2
- 位置：`native/ios-app/Poki/Linux/ISH/ISHKernel.m:384-400`
- 证据：`int len = snprintf(buf, sizeof(buf), "\n=== iSH FATAL: %s ===\n", msg); write(STDERR_FILENO, buf, len);`。snprintf 返回“本应写入的长度”，`msg` 超过约 4080 字节时 `len > sizeof(buf)`，`write` 从 4096 字节栈缓冲越界读取。随后 `sigfillset` + `select(0, NULL, NULL, NULL, NULL)` 永久挂起该线程。
- 根因：忽略 snprintf 的截断语义；用“park 线程”代替终止。
- 影响面：长错误信息的 fatal 路径可能栈越界读/崩溃；若 `die` 发生在持有 fakefs/SQLite 锁时，锁永不释放，后续所有沙箱操作可能卡死。
- 修复方案：`len = min(len, sizeof(buf) - 1)`；分段写出；park 前评估锁状态并至少记录线程与锁信息，提供受控 abort。
- 验证方式：构造 5000 字节 msg 的单测；静态检查 write 长度来源。

### E2-F15 `refreshDns` 从未在 App 内调用
- 严重级别：P2
- 位置：`native/ios-app/Poki/Linux/ISH/ISHKernel.m:696-703,885-933`；`native/ios-app` 全仓无调用点
- 证据：`refreshDns` 只在 `ISHKernel.h/m` 自身出现（Poki 侧）；nanoMuse 在 `NetworkMonitor`/`MinisApp` 调用，Poki 没有对应监听。
- 根因：移植时只搬了内核 API，没有搬网络状态监听。
- 影响面：Wi-Fi/蜂窝切换、VPN 变化后 guest 仍用旧 nameserver，`apk`/`pip`/`git` 解析失败，直到 App 重启（重启会重新 `configureDns`）。
- 修复方案：注册 `NWPathMonitor` 或网络通知，在 booted 时调用 `ISHKernel.shared.refreshDns()`；注意线程与写文件。
- 验证方式：切换网络后 guest `cat /etc/resolv.conf` 与 `nslookup`。

### E2-F16 取消是 session 级的，延迟的 cancel Task 可能杀掉后续命令
- 严重级别：P2
- 位置：`native/ios-app/Poki/Linux/LinuxSandbox.swift:685-687,718-727,730-736`；交叉 `native/ios-app/Poki/Chat/ChatModel.swift:1825`
- 证据：`executeAttempt` 的 onCancel 是 `Task { await self.cancel(session: session) }`；`cancel` 递增 `cancelEpoch` 并对该 session 所有 inflight 调 `killProcessGroup`（SIGTERM，200ms 后 SIGKILL；`:718-727`）。若 cancel Task 在命令 A 结束、命令 B 开始后才被 actor 调度，B 会被 epoch 变化和 kill 命中。`stopAll` 不递增 epoch、不记录 cancelledIDs（`:730-736`）。
- 根因：用 session 作为取消粒度，且取消动作异步、没有命令代际。
- 影响面：同一 `muse-mode` 会话里的其它命令被误杀（可能写到一半），取消后新命令被误杀；所有 Muse 会话共享该 session。
- 修复方案：按 commandID/pid 代际取消，cancel 只作用于目标；或在 cancel 时快照 inflight 并只处理快照；`stopAll` 与 `cancel` 统一。
- 验证方式：并发两条命令，取消一条断言另一条继续；注入延迟调度测试。

### E2-F17 `prepare` 的 waiter 路径跳过 `didReset` 复查
- 严重级别：P2
- 位置：`native/ios-app/Poki/Linux/LinuxSandbox.swift:151-158` 对比 `:166-171`
- 证据：leader 在 `prepareLocked` 成功后检查 `didResetWhileBooted` 并置 `needsRelaunch`（`:166-171`）；waiter 在 continuation resume 后直接 `return`（`:151-158`），没有该检查，也没有 disposition 复查。
- 根因：成功路径的收尾逻辑只在 leader 分支。
- 影响面：[推断] waiter 可能在 rootfs 已被替换后继续运行命令；窗口小，但正是 didReset 保护要覆盖的场景。
- 修复方案：把 didReset/disposition 检查放进所有返回路径共享的收尾函数，或 waiter 恢复后循环重新检查。
- 验证方式：注入 leader 成功与 didReset 置位之间的顺序，断言 waiter 抛 `needsRelaunch`。

## 可优化点（非 bug）

1. `PokiFsRouter` 热路径分配：`directoryName(for:)` 每次调用都新建 `CharacterSet`（`PokiFsRouter.swift:482`）；`reverse` 每次都重新归一化 `basePath`（`:350,382`），system bucket 每次访问都加锁（`:354,420`）。可预计算 normalized base/backing 前缀、把 allowed set 设为 `static`。
2. `PokiFsRouter.install()` 是 check-then-act（`:184-201`），并发调用会重复安装并永久 retain 旧 block；可用 `dispatch_once` 或锁内完成。
3. 死代码与维护面：`LinuxSandbox.concurrentCommandLimit`（`:77`）、`stopAll`（`:730`）、`ensureBuildTools`（`:381`）在 App 内无调用；`ISHKernel` 的交互终端（`:935-1320`）、CPU throttle/governor（`:1452-1856`）、change tracker（`:1323-1382`）、bind mount（`:1143-1167`）、`executeCommandAndWait`（`:1171-1219`）同样无调用；`ISHShellExecutor.executeCommandSync`（`:643-730`）、`leakGuardStatus`（`:276`）也无调用。它们是 ABI/并发风险面。
4. 资源打包：`libvdso.so.elf` 被加入 App（`native/ios-app/project-base.yml:52`），但全仓无引用；`RootfsPatch` 的 polyfill 写入 `/lib` 后，全仓也没有加载器引用。确认用途后删除或接线，避免“看起来生效、实际无效”。
5. `SessionFileRegistry.sessionDirectoryName`（`SessionFileRegistry.swift:758-765`）与 `PokiFsRouter.directoryName`（`PokiFsRouter.swift:481-490`）是重复实现，应抽公共 helper 防漂移。
6. `LinuxRootfsManager.isInstalled`（`:110-116`）在 MainActor 上被 `MuseSandboxRuntime.refreshReadiness`（`:410-418`）同步调用，每次命令后读两个 tag 文件；可缓存或移到后台。
7. `ISHShellExecutor` 每行都 `dispatch_async` 到主线程（`:1152-1156,1183-1188`），而收集 `collectedLines` 并不需要主线程；只有 UI 回调需要。可把收集留在 reader 线程并合并 UI 更新。
8. `LinuxSandbox.retriesUsed` 自增后不再读取（`:622,634`）；`ISHKernel._isBooted`/`_consoleTTY`/`_customEnvironment` 跨线程访问无同步（`:498-508,968,1087`）；`ISHShellExecutor` 以 pid 为唯一键（`:602-604,915-928`），pid 复用时代际不可区分。

## 跨范围线索（交给全局审计）

1. `ChatModel.stop` 直接 `LinuxSandbox.shared.cancel(session: MuseSandboxTools.workspaceSession)`（`Chat/ChatModel.swift:1825`），而所有 Muse 会话共用 `workspaceSession = "muse-mode"`（`Modes/MuseSandboxTools.swift:18`）：会话隔离只是名义上的，一个会话的 Stop 会取消另一个会话的命令，工作区文件也互相可见。
2. `MuseSandboxStatusBar.readinessDetail`（`Modes/MuseSandboxStatusBar.swift:76-110`）对任何 `needsRelaunch` 都显示“沙箱已自动修复”，即使 recovery 返回 `repaired:false`；同时 `PokiLinuxSandboxHealthDidChange` 通知在 App 内没有订阅者，健康状态不会主动刷新 UI。
3. `MuseLinuxSandboxView.resetRootfs`（`:336-345`）在 MainActor 上递归删除/复制 rootfs，可能触发 watchdog；且不取消在途沙箱命令（与 E2-F2 相关）。
4. `MuseSandboxTools.readGuestTextFile`（`Modes/MuseSandboxTools.swift:691-711`）只查 NUL、不校验 UTF-8，guest 路径会把非法 UTF-8 以 Latin1 返回，与 host 路径（`:853-873`）的严格校验不一致；`file_edit`（`:396-407`）是 read-modify-write，并发编辑会丢更新。
5. `SessionFileRegistry` 把共享 workspace 文件按 mtime 归因（`Sandbox/SessionFileRegistry.swift:547-592`），多会话并发时归属可能错。

