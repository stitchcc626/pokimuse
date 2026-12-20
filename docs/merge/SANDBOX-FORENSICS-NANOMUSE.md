# SANDBOX-FORENSICS-NANOMUSE — Muse 沙盒 shell 不可用根因对照分析

> 范围：只读分析（未改任何源码），唯一写入本文件。分析对象：`pokimuse@0c9afd3`（0.3.1-alpha）。
> 对照物：`third_party/nanoMuse/android/src/ios/**`（nanoMuse iOS 实现）与 WSL `~/projects/ish-pinned`（OpenMinis/ish-arm64，锁定提交 `3f6384c`；其 `build-ios/libish.a`、`libfakefs.a`、`libish_emu.a` 的 sha256 与 `native/ish/libs/` 中三个预编译库逐字节一致，故该源码树即预编译库来源，可作运行期行为的权威依据）。
> 标注：`[已验证-静态]` = 代码/二进制/元数据可复核；`[推断]` = 由代码路径推导、未在真机复现；`[未验证]` = 需设备日志确认。

## 1. 结论（根因）

**根因不是 rootfs 损坏、不是 boot 失败，而是 0.2.4（`55f9516`）给 `PokiFsRouter` 增加的 `/var/poki/app -> App 容器根目录` 映射，与 iSH fakefs 的 reverse hook 语义冲突：它把 fakefs 自己的 `rootfs/data` 路径也反向映射成了 `/var/poki/app/Library/Application Support/Poki/LinuxRootfs/data`，导致 `generic_getpath(根 fd)` 不再返回 `/`。**

- `path_normalize()` 对**每个绝对路径**（如 `/bin/sh`、`/var/poki/workspace`、`/etc/motd`）会先 `generic_getpath(current->fs->root, at_path)`，再把 `at_path` 前缀拼回路径；`at_path` 一旦不是 `/`，绝对路径就被拼成 `/var/poki/app/Library/Application Support/Poki/LinuxRootfs/data/bin/sh`，`__path_normalize` 依然返回成功，错误路径被写入 path cache。
- 之后 `generic_openat` 打开这个伪路径：`fs_context == 0` 时 translate hook 直接返回 nil，meta.db 无此路径 → `_ENOENT`（errno -2）；`fs_context != 0` 时 translate hook 把伪路径还原到宿主真实文件，`fakefs_open` 走 via-hook 分支并设置 `fake_inode = 宿主 st_ino`，`fakefs_fstat` 经首启 `fakefs_rebuild` 写入的宿主 inode 行取回该文件的 stat（`/bin/sh` 为 mode `0120777` 的 symlink），`generic_openat` 因 `S_ISLNK` 返回 `_ELOOP`（-40）；若未命中 stat 行则回退为合成 mode `0100644`，`__do_execve` 的 `stat.mode & 0111` 检查返回 `_EACCES`（-13）。
- 三条分支都在 `ISHShellExecutor.executeExecutable` 的 `do_execve("/bin/sh")` 处返回负值 → 映射为 `ISHShellExecutorErrorExecFailed (-2)` → UI 显示 `Error: Failed to execute command`，exit_code -1、无输出。这与 0.3.1 记录的真机现象（连续 5 次立即失败；宿主直读 `/var/poki/workspace` 正常；需经 guest shell 的 `/etc/motd` 也失败）完全一致。
- 因为根因在**路径翻译钩子**而非 rootfs 文件，0.3.1 的 `LinuxRootfsValidator`（只查 `/bin`、`/bin/sh`、`/bin/busybox` 的 meta.db 行与宿主文件）永远判 `healthy`；`probeGuest`/`provisionGuest` 也经由同一个 `/bin/sh` 必然失败；恢复流程只能走到 `needsRelaunch`，重装 rootfs 或重开 App 后依旧复现。

**修复方向（最小、直接）**：`PokiFsRouter.reverse`（及 `translate`/`realHostPath` 的宿主基座集合）必须跳过任何 `host_base` 是 fakefs `data` 路径祖先的映射（等价于 C 层 `fakefs_host_path_contains_rootfs` 的 self-containing 守卫）；或者不要把 App 容器根目录作为可翻译基座（改成独立子目录/把 rootfs 移出所有被暴露的 bucket）。同时在 `PokiFsRouter` 增加回归断言：`guestPath(forHost: LinuxRootfsManager.shared.dataPath.path) == nil`。

## 2. 证据链（逐环，含文件与方法）

### 2.1 iSH 侧（`~/projects/ish-pinned` @ `3f6384c`，与 `native/ish/libs/` sha256 相同）

1. `fs/real.c:410-443` `realfs_getpath(fd, buf)`：`F_GETPATH` 得到宿主路径后，**先**调用 `fakefs_bind_mount_resolve_path(buf, linux_path, ...)`（第 420 行），命中就直接采用其返回的 guest 路径并 `return 0`；静态 bind 表循环之后，会无条件调用 reverse hook（`fs/fake.c:237-240`）。
2. `fs/fake.c:190-243` `fakefs_bind_mount_resolve_path`：对 `g_bind_mounts[]` 中的**静态**挂载执行 `fakefs_host_path_contains_rootfs()` 守卫（第 199 行，防 self-containing；注释与 `native/ish/include/ish/fs/fake.h:133-144` 明确写着缺少该守卫会 *reverse-map every rootfs-internal fd to a guest path under itself, which corrupts execve / fakefs metadata lookups*）；**但静态表之后调用的 reverse hook 没有任何 self-containment 守卫**。`ish-pinned`/预编译库的守卫只覆盖静态挂载，不覆盖 hook。
3. `fs/fake.c:165-178` `fakefs_host_path_contains_rootfs`：以 `g_rootfs_data_path`（启动时 `ISHKernel.m:595-599` 通过 `fakefs_set_rootfs_data_path(realpath(data))` 注册，ef. `native/ios-app/Poki/Linux/ISH/ISHKernel.m:595-599` 与 nanoMuse 一致）判断“某 host_path 是否为 rootfs data 的祖先”。
4. `fs/path.c:240-280` `path_normalize(at, path, out, flags)`：`path[0]=='/'` 时 `at = current->fs->root`；随后无条件 `generic_getpath(at, at_path)`（第 256 行），再调用 `__path_normalize(at != NULL ? at_path : NULL, path, out, ...)`（第 278 行）。
5. `fs/path.c:101-135` `__path_normalize`：只要 `at_path != NULL && strcmp(at_path, "/") != 0`，就先把 `at_path` 拷进 `out`，再跳掉 `path` 的前导 `/` 继续追加组件。因此绝对路径 `/bin/sh` 会变成 `<at_path>/bin/sh`。
6. `fs/generic.c:120-132` `generic_getpath`：取 `fd->mount->fs->getpath` 后前置 `fd->mount->point`；根挂载点为空串（`kernel/init.c:14-22` `do_mount(fs, source_realpath, "", ...)`），所以返回值就是 fakefs 的 getpath 结果。正常情况：`realfs_getpath` 在无 hook 命中时剥离 `mount->source` 得到空串，`generic_getpath` 再把空串转成 `/`。
7. `fs/generic.c:37-70` `generic_openat`：`path_normalize` → `find_mount_and_trim_path` → `mount->fs->open` → `fd->mount->fs->fstat` → `S_ISLNK(fd->type)` 返回 `_ELOOP`。`kernel/exec.c:665-690` `__do_execve`：`generic_open(file, O_RDONLY, 0)` 失败即返回负 errno；成功则 `fstat`、`!(stat.mode & 0111)` 返回 `_EACCES`，再 `format_exec`/`shebang_exec`。
8. `fs/fake.c:380-435` `fakefs_open` 的 via_hook 分支：直接用 `open(host_abs)`，设置 `fd->fake_inode = host_stat.st_ino`；`fs/fake.c:800-840` `fakefs_fstat` 用 `inode_read_stat_if_exist(fake_inode)` 覆盖宿主 stat；`fs/fake.c:717-740` `fakefs_stat` 的 via_hook 分支合成 mode 为 `type | 0644`（目录 0755）——不带执行位；`fs/fake.c:1029-1060` `fakefs_readdir` 同样依赖 `realfs_getpath`。
9. `fs/fake-rebuild.c` + `fs/fake-db.c:343-362`：`fake_db_init` 把 `meta.db_inode` 与宿主 `stat(meta.db).st_ino` 比较，首次解压必然不等 → `fakefs_rebuild` 遍历旧 `paths`，用 `fstatat(root_fd, fix_path(path))` 重建并把 **inode 全部改为宿主 `st_ino`**，同时丢弃宿主不存在的路径；随后写入新的 `db_inode`。`meta.db`（zip 内）`meta` 行为 `(0,0)`、`journal_mode=wal`、520 paths / 520 stats（本次只读核对）。

### 2.2 Poki 侧（本仓库）

1. `native/ios-app/Poki/Linux/LinuxRootfsManager.swift:79-86`：rootfs 位于 `Application Support/Poki/LinuxRootfs`，`dataPath` 为 `.../LinuxRootfs/data`。
2. `native/ios-app/Poki/Linux/PokiFsRouter.swift:83-95` 生产构造：`appContainerURL = Documents.deletingLastPathComponent()`（即 App 容器的 `.../Application/<UUID>`，**是 `LinuxRootfs/data` 的祖先**）、`filesURL = Documents`、`sharedURL = group 容器或 App Support/Poki/Shared`。第 113-117 行 `realBuckets` 固定包含 `RealBucket(guestPrefix: "/var/poki/app", hostBases: bases(appContainerURL))`。
3. 同文件 `reverse(hostPath:)`（318-366 行）：先匹配 session base（不中），再遍历 `realBuckets`（342-353 行），`matchesHost(stripped, prefix: base)` 对 App 容器根前缀成立（`/var/mobile/.../Application/<UUID>` 后面紧跟 `/Library/...`），于是返回 `"/var/poki/app" + "/Library/Application Support/Poki/LinuxRootfs/data"`。`normalizedHostPath` 仅处理 `/private` 前缀，不做 rootfs 排除。
4. `ISHKernel.m:595-599` 已注册 `fakefs_set_rootfs_data_path(canonical_data_path)`（与 nanoMuse 一致）；`PokiFsRouter.shared.install()` 在 boot 后调用（`LinuxSandbox.swift:217-219`），注册 translate/reverse hook。因此 C 层守卫只对静态挂载生效，reverse hook 绕过了它。
5. 对照 nanoMuse：`third_party/nanoMuse/android/src/ios/Agent/ISH/MinisFsRouter.swift:115-143` 的 reverse 只匹配 `Library/MinisChat/minis`（`minisBaseURL` 来自 `AIChatViewModel.minisPersistentBase`，第 35-40 行）；nanoMuse 的 rootfs 在 `Documents/alpine-rootfs`（`RootfsManager.swift:35-38`），**不在** `Library/MinisChat/minis` 之下，所以 `fakefs_bind_mount_resolve_path(rootfsData)` 永不命中，根路径 `at_path` 保持 `/`。Poki 的 `/var/poki/app` 基座直接覆盖了整个 App 容器（含 rootfs），这是移植时新引入的语义冲突。
6. 时间线（git）：`72c706d`（0.2.0）的 `PokiFsRouter.reverse` 仅匹配 `LinuxSessions` 基座（对照 0.2.0 版本 `git show 72c706d:.../PokiFsRouter.swift`，只见 session reverse）；`55f9516`（0.2.4，“privilege paths”）新增 `app/files/shared/system` 四个 realBuckets 并扩展 reverse（`git show 55f9516 -- native/ios-app/Poki/Linux/PokiFsRouter.swift` 验证）。0.2.4 起该缺陷进入代码；0.3.1 未修改 `ISHKernel.m`/`ISHShellExecutor.m`（两次提交历史：`72c706d`、`55f9516`），也未修改 `PokiFsRouter.swift`。

### 2.3 为什么首启后必然是这个形态

- 新解压的 `meta.db` 的 `meta.db_inode=0`，首启 `fake_db_init` 必触发 `fakefs_rebuild`，把 stats/path inode 重编号为宿主的 `st_ino`；此后 `/bin/sh` 的 stat 行（mode `0120777`，宿主文件是 12 字节普通文件 `/bin/busybox` 的 symlink 表示）与宿主 `data/bin/sh` 的 `st_ino` 对应。
- 于是 `fs_context != 0`（`shell_execute` 走 `PokiFsRouter.context(for: session)`，值为 ≥1）时：伪路径经 translate hook 打开宿主真实文件 → `fakefs_fstat` 命中重建后的 stats 行 → 得到 symlink mode → `generic_openat` 报 `_ELOOP`（-40）。`fs_context == 0`（`provisionGuest`/`probeGuest`，`LinuxSandbox.swift:338-352,362-377`）时 translate hook 第一行就返回 nil（`PokiFsRouter.swift:308`）→ 伪路径在 meta.db 中不存在 → `_ENOENT`（-2）。两条路都在 `do_execve` 返回负值，被 `ISHShellExecutor.m:587-593` 统一折叠成 `ExecFailed (-2)`（不保留 errno）。
- 该结论也解释了 0.3.1 的“根fs健康、自愈却无效”：`LinuxRootfsValidator`（`LinuxSandboxHealth.swift:160+`）只检查文件系统元数据；`probeGuest` 自己也要 exec `/bin/sh`，必然失败；恢复把状态置为 `.needsRelaunch`；用户重开 App → 同一 `PokiFsRouter.reverse` → 同样失败。**重装 rootfs 无法修复映射层。**

## 3. 逐文件生效行为差异（排除改名/注释）

| 模块 | nanoMuse | PokiMuse | 判定 |
| --- | --- | --- | --- |
| `ISHKernel.m` | boot 序列：mount_root → fakefs_set_rootfs_data_path → become_first_process → createDeviceNodes → FsApplyOverlay → proc/devpts → DNS bind → exit_hook → setUnixSocketPrefix → fork guard → tty → stdio；27 个 offload 注册；每题 env 含 BROWSER | 序列与 C 调用逐一相同；删除 offload import/注册；fork guard 默认关闭（可运行时开启）；DNS 目录改 `Library/PokiMuse/Linux/dns`；平台字符串改名 | 与 exec 失败**无关**；boot 行为等价 nanoMuse。`fakefs_set_rootfs_data_path` 双方都调用。 |
| `ISHShellExecutor.m` | envp：TERM/HOME/PATH/LANG/CHARSET/ENV/OPENSSL_armcap/BROWSER/TZ/GODEBUG/...；`executeExecutable` 支持 stdinData+fsContext | 增加了 `USER=root`/`LOGNAME=root`，移除了 `BROWSER`；其余相同；`do_execve` 失败仍折叠为 `ExecFailed` 且不打印 errno 到 Swift | 非根因；但**缺少 errno 可观测性**（`do_execve failed: %d` 只进 NSLog，返回枚举 -2），导致 0.3.1 只能猜测“rootfs 损坏”。 |
| `CurrentRoot.m` | 应用 RootfsPatch.bundle overlay | 仅注释改名 | 等价。 |
| `RootfsManager.swift` vs `LinuxRootfsManager.swift` | 路径 `Documents/alpine-rootfs`；`isInstalled` 只查 data+`.arch`；**每次 boot 调用 `applyDefaultMountOverlay()`**（293-387 行）：把 bundle `default_mount/**` 拷进 `data/` 并 `ensureParentDirsInMetaDB` + `ensureFakefsMetadata` 写 meta.db（含 `/usr/local/bin/minis-open` 强制 0755、`minis-mcp-cli` 0444/0555、移除 `EXTERNALLY-MANAGED`）；`reset(keepUserData:)` 备份到 tmp；启动先 `repair?` 无 | 路径 `Application Support/Poki/LinuxRootfs`；校验多出 meta.db + `.rootfs-version`；分阶段 staging `.installing-<ts>` → atomic rename；`.arch` + `.rootfs-version`；`installIfNeeded()` 的**已安装早返回**也调用 `repairFakefsMetadata()`（155-160 行）；**没有 `applyDefaultMountOverlay` 对应实现**（全仓无 `default_mount` 资源，全仓 grep 无 `applyDefaultMountOverlay` 调用）；`reinstall(keepUserData:)`（251-264 行）；备份宿主是 `LinuxRootfsKeptData`；额外 `.rootfs-version` 校验 | 非 exec 根因。遗漏的 overlay 只影响 PEP668 标记、默认 profile/工具 shim、每版默认配置刷新，不影响 `/bin/sh` 存在与执行。**注意**：`repairFakefsMetadata()` 可能在 kernel 已 boot 时被调用（见 §6 风险）。 |
| `ISHExecutionCoordinator.swift` vs `LinuxSandbox.swift` + `LinuxShellExecutor.swift` | 无 prepare 探针；`execute` 时懒执行 `ensureStaticMountsInitialized` → `performMount`（bind-mount `/var/minis/{memory,skills,shared,mcp-servers}` 及外部 folders，写 meta.db、维护 `mountedPaths`）；`runCommand` 默认 `cd /root`，**透传 EnvVarStore 自定义环境**；并发无全局上限 | 新增 `prepare` 状态机：安装/校验 → boot → 装 hook → `provisionGuest()`（`/bin/sh` 执行 `mkdir -p /var/poki /etc/apk ...` 写 repositories/chmod）→ `probeGuest()`（`/bin/sh` echo marker）→ 失败自动恢复 + 重试一次 + `needsRelaunch`；**无 `performMount`/静态绑定/外部文件夹挂载**（改为全 hook；`g_bind_mounts` 仅 boot 的 `/etc/resolv.conf`）；脚本改为 `export HOME/USER/LOGNAME; export PATH; umask 022` + `bucketRootGuardPrelude()`（mv/rm/rmdir shell 函数）+ `mkdir -p /var/poki; cd /var/poki/workspace 2>/dev/null || cd /root`；`environment: nil`（不透传宿主 env） | 非 exec 根因。但状态机在“存在但翻译层坏”的场景下只会判 healthy→探针失败→needsRelaunch，**收敛不了**；且 provisioning/probe 用 `fsContext: 0`，正好暴露 translate hook 对 0 直接返回 nil 的语义。 |
| `MinisFsRouter.swift` vs `PokiFsRouter.swift` | 仅 4 个 per-session bucket（`/var/minis/{offloads,attachments,workspace,browser}`）→ `Library/MinisChat/minis/<sid>/<bucket>`；`translate` 要求 `fsContext != 0`；`reverse` 只匹配 `<minisBase>/<sid>/<bucket>` 并校验已发放 sid；**没有 app 容器桶** | 4 个 session bucket（`/var/poki/...`）→ `App Support/Poki/LinuxSessions/<sid>/<bucket>` **外加 3 个实桶** `/var/poki/{app,files,shared}`（app=App 容器根、files=Documents、shared=group 容器）+ 可选 `/var/poki/system`；`translate` 要求 `fsContext != 0`，依次匹配 session→real→system（307-313 行）；`reverse` 匹配 session→realBuckets（长前缀优先）→system（318-366 行）；`reverse` 与 nanoMuse 一样无 fs_context；`prepareDirectories` 创建宿主目录；`setSystemRoot` | **根因所在**：`/var/poki/app` 的 host base 是 App 容器根，必然包含 `App Support/Poki/LinuxRootfs/data`；reverse hook 未排除 self-containing，`realfs_getpath(root_fd)` 返回伪路径。其余差异（0 上下文不匹配实桶、无静态挂载、reverse 只校验 knownSessionDirs）均为次要语义差异。 |
| `AIChatViewModel+Misc.swift` vs `LinuxSandbox.prepare` | boot 后：`installSessionFileChangeTracker(kernel:)`（sync v2 变更消费）→ `MinisFsRouter.installHook()` → **每次 boot 都 `applyDefaultMountOverlay()`** → 状态 booted | boot 后：`PokiFsRouter.shared.install()` → `provisionGuest()` → `probeGuest()`；**无 change consumer 安装**（Poki 无 iCloud SessionFile sync，非必需）；无 overlay | change tracker 缺失非根因（`fakefs_record_change` 无 consumer 为空操作，`fakefs_install_change_consumer` 可省）。 |
| 工程配置 `project-base.yml` | nanoMuse：`-lish_emu -lish -lfakefs`（非 force_load），`ISH_INTERNAL=1 GUEST_ARM64=1` | `-force_load libish.a/libish_emu.a/libfakefs.a`，附加 `-DENGINE_ASBESTOS=1 -DKERNEL_ISH=1`，`-lsqlite3 -lresolv` | 编译/链接选择不同但**均能成功 boot**；非根因。注意 nanoMuse 无 JIT/内存特殊 entitlement，Poki 默认 entitlements 也无，排除 entitlement 因素。 |

## 4. boot 后初始化核对（nanoMuse 必做 vs Poki 现状）

| 项目 | nanoMuse 期望 | Poki 现状 | 是否可能导致 exec 失败 |
| --- | --- | --- | --- |
| `fakefs_set_rootfs_data_path(data)` | boot 内调用 | `ISHKernel.m:595-599` 调用（相同） | 否（已具备）；但 C 层守卫只防静态 bind，防不了 reverse hook。 |
| path translate hook 安装 | boot 后、首个任务前 `MinisFsRouter.installHook()` | `prepareLocked` 中 boot 后、provision 前 `PokiFsRouter.shared.install()` | 已安装，但 reverse 映射自包含 rootfs → **是**（根因）。 |
| `applyDefaultMountOverlay` | **每次 boot 后**把 default_mount 拷入 `data/` 并写 meta.db | **完全缺失**（无资源、无函数） | 否（不影响 `/bin/sh`；只缺 `minis-open`、profile shim、PEP668 移除、只读 mcp-cli 库）。属移植遗漏，建议补或明确标注有意删除。 |
| fakefs change consumer / 同步 | `installSessionFileChangeTracker` | 未安装 | 否（Poki 无对应消费端；`record_change` 无 consumer 是 no-op）。 |
| `performMount` / 静态挂载 | 挂 memory/skills/shared/mcp-servers + 外部文件夹（bind mount，写 meta.db） | 无；全部依靠 hook 路由；`g_bind_mounts` 只有 boot 的 `/etc/resolv.conf` | 否（exec 不依赖）。但注意 `fs_context==0` 的 shell 看不到 `/var/poki/app|files|shared`（translate 首行 return nil），只有 session 命令（非 0 context）能访问；Poki 目前唯一命令入口都用 session context。 |
| `kernel.executeCommand:` / PTY | 交互终端用 | Poki 未调用（仅 `ISHShellExecutor.executeExecutable`） | 否。 |
| 首启 rootfs 解压 + 元数据 | Documents 下 data/meta.db | App Support 下 data/meta.db；首启 `fakefs_rebuild`（db_inode 不匹配）把 inode 重编号为宿主 st_ino | 否。 |

## 5. rootfs 路径/布局/权限与 provisioning 差异

- **路径**：nanoMuse `Documents/alpine-rootfs/{data,meta.db,.arch}`；Poki `Application Support/Poki/LinuxRootfs/{data,meta.db,.arch,.rootfs-version}`。tar/zip 内容同源（`fakefsify` + Alpine minirootfs 3.21.0 aarch64；本仓库 zip 3,984,112 B，523 条目；本次实测 zip 内 `/bin/sh` 为 12 字节文本 `/bin/busybox`、meta 中 mode `0o120777`；`/bin/busybox` ELF64 aarch64 919,304 B；`/lib/ld-musl-aarch64.so.1` mode 0100755；`/etc/profile` 0100644；`/var/poki*` 在 zip 内缺失）。ip 位置本身与 bug 无关，但**只要 rootfs 位于任何被暴露实桶的 host base（此处 `/var/poki/app`=App 容器根）之下，就必然中招**。
- **`.arch`/`.rootfs-version`**：Poki 额外用 `.rootfs-version=alpine-3.21.0-1` 强制升级时重装；不影响运行。
- **宿主文件权限**：解压后文件均为默认 0644（无执行位）；fakefs 以内核 meta.db 的 mode 为准，rootfs 内 `/bin/busybox` 仍为 0100755，故**不是** exec 失败原因。但 hook 路由的 `/var/poki/app|files|shared` 路径的 stat 由 C 层合成（`fs/fake.c:733-735`：普通文件一律 0644、目录 0755），`/var/poki/app` 下脚本永远不可执行；若后续把 rootfs 放在这类 hook 桶下就是致命问题。
- **provisioning**：Poki 每次 prepare 用 `fsContext: 0` 跑 `/bin/sh` 脚本（`LinuxSandbox.swift:315-352`），想创建 `/var/poki /etc/apk /var/cache/apk /lib/apk/db /root /tmp`、写 apk 源、chmod。nanoMuse 不做此步（其镜像在 rootfs 准备脚本阶段已完成）。因当前 bug，该脚本连 `/bin/sh` 都起不来；即使 exec 修好，**绝对路径被 `path_normalize` 二次前缀化也会让这套 provisioning/探针失准**，修复 reverse 后才会恢复预期。
- **环境**：Poki 移除 `BROWSER=/usr/local/bin/minis-open`（不存在的 shim，移除正确）；在脚本里 export HOME/USER/LOGNAME/PATH；不传 nanoMuse 的 EnvVarStore 自定义 env（非 exec 因素）。

## 6. /var/poki/workspace 与 fakefs meta.db 交错（0.2.4/0.3.x 已知坑）

1. **`repairWorkspace` 运行时机越界**：`LinuxRootfsManager.installIfNeeded()` 在“已安装早返回”分支也调用 `repairFakefsMetadata()`（155-160 行），而 `prepareLocked` 每次进入 `prepare()`（包括内核已 boot 且状态非 ready 的路径）都会先调用 `installAndValidateRootfsForBoot()` → `installIfNeeded()`。此时 iSH fakefs 已打开同一 `meta.db`，宿主用系统 SQLite 以 `BEGIN IMMEDIATE` 写入/删除 `paths`/`stats`，与 fakefs 的长连接/准语句并发。存在 `SQLITE_BUSY`/写锁争用、以及删除/改名/隔离动作让内核已缓存的 inode 悬空（fakefs 的 `inode_read_stat_or_die` 会 `die`）的风险。**[推断，未真机验证]**；非 exec 失败原因，但属 0.3.1 恢复路径的新增隐患，建议把 repair 挪到“仅 kernel 未 boot 时”或确保调用前检查 `!ISHKernel.shared.isBooted`。
2. **首启 rebuild 会重写 repair 的行**：repair 用 `INSERT INTO stats (stat)`/`INSERT INTO paths` 分配的行（含 `/var/poki`、`/var/poki/workspace` 等）在首次 boot 的 `fakefs_rebuild` 中按宿主文件存在性保留并把 inode 重编为宿主 `st_ino`。repair 同时 `ensureHostDirectory` 创建了 `data/var/poki/...`，所以这些行能存活；若只写行不建宿主目录，rebuild 会丢弃它们。两者组合目前自洽。
3. **hook 路由 vs meta.db**：`/var/poki/{workspace,attachments,offloads,browser}` 一旦带 `fs_context != 0` 就完全绕过 meta.db（`fs/fake.c:395-470` via_hook 分支：不建/不查 paths，`fake_inode` 取宿主 `st_ino`）；`/var/poki` 本身不匹配 session bucket，仍是 fakefs 目录。`repairWorkspace` 维护的是 fs_context==0 视图与 legacy 宿主目录，不参与 session 命令的重定向；因此 repair 修复 workspace 行**不会**修复 `/bin/sh` exec。
4. **`preserveGuestRootForReset` / `restoreKeptUserDataIfNeeded`**：0.3.1 自动恢复 `reinstall(keepUserData: true)` 会把旧 `data/root` 拷回新 rootfs 的 `data/root`，但新 `meta.db` 来自捆绑 zip，不含旧 `/root` 下新增文件的 paths/stats 行；这些文件对 guest 不可见（旧审计已记）。属数据完整性坑，不是 exec 根因。
5. **shell prelude 防护**：`bucketRootGuardPrelude`（`LinuxShellExecutor.swift:55-113`）只包装 mv/rm/rmdir 三个 shell 函数，直接 syscall、其他命令都绕开；它是启发式而非内核层事务保障（注释也承认）。
6. **`.db-wal/-shm`**：zip 构建时排除 `*.db-wal/-shm`；meta.db 本身 `journal_mode=wal`。宿主 repair 写完后连接关闭会 checkpoint；fakefs 用同一 SQLite 文件。未发现因残留 WAL 导致 exec 失败的证据；但 repair 若在 kernel 已 boot 时并发写 WAL，风险同上。

## 7. 次要生效差异/隐患清单（非本次 exec 根因，建议跟进）

- **`PokiFsRouter` reverse 与 translate 缺少 self-containment 守卫**：除了本次的 rootfs 污染，`/var/poki/app` 的前向映射还让 guest 直接看到整个 App 容器（含 `LinuxRootfs`、`meta.db`、其他 App 数据）。修复时建议双向都排除，或把 app bucket 改成非祖先目录。
- **`fs_context == 0` 时实桶不可见**：`translate` 第 308 行 `guard fsContext != 0 ... else return nil`；所有经 `ISHShellExecutor.executeCommand:`（无 fsContext 参数）或未来 PTY 交互终端的进程都无法访问 `/var/poki/app|files|shared|system`。当前 Poki 仅通过带会话 token 的 `executeExecutable` 执行命令，故未暴露；若后续启用交互终端需注意。
- **hook 路由路径的权限被合成**：`/var/poki/{app,files,shared}` 下文件静态视角为 0644/0755（见 `fs/fake.c:733-735`），与宿主真实权限无关；不要把需要执行的二进制放在这些桶期望可执行。
- **无 change consumer**：`fakefs_record_change` 无消费端（no-op），与 Poki 无 iCloud 同步功能一致；若未来加文件同步需接入。
- **`applyDefaultMountOverlay` 未移植**：缺少 `minis-open`、`/etc/profile.d/minis.sh`、`/usr/local/lib/minis-mcp-cli` 只读库、`EXTERNALLY-MANAGED` 移除（pip 安装可能被 Pebble/PEP668 阻止）。若 Poki 不需要这些，应在文档中声明有意移除；若需要 `pip install`，需补对应 meta.db overlay 逻辑。
- **环境透传**：`LinuxShellExecutor.run` 传 `environment: nil`，nanoMuse 透传 EnvVarStore 自定义环境变量；非 exec 因素，但属行为差异。
- **可观测性**：`ISHShellExecutor.m:587-593` 丢弃 `do_execve` 的 errno。建议在返回枚举前把 errno 保留进结果/日志（至少 NSLog 已在，但 Swift 侧不可见），否则未来同类问题仍只能猜。

## 8. 建议修复（按优先级）

### P0（必须，直接解掉 0.3.1 的 exec 失败）

1. **在 `PokiFsRouter` 中排除 self-containing 的 host base**。最小改法：在 `reverse(hostPath:)` 开头（`PokiFsRouter.swift:318`，session 匹配之后、realBuckets 之前）计算标准化后的 rootfs `data` 路径（`LinuxRootfsManager.shared.dataPath`；要处理 `/private` 前缀与 `resolvingSymlinksInPath()` 两种形态），若 `stripped == dataPath || stripped.hasPrefix(dataPath + "/")` 则 `return nil`。更彻底：在 `init` 构造 `realBuckets` 时直接过滤掉任何 `hostBases` 是 `dataPath` 祖先的桶（`fakefs_host_path_contains_rootfs` 同义），这样 `translate` 的 `/var/poki/app` 也不再暴露 rootfs；但若保留 `/var/poki/app`，`translate` 允许 guest 访问 `.../LinuxRootfs`，建议同时把 app 桶改到独立子目录（如 `Application Support/Poki/App`）或把 rootfs 移到所有桶之外。
2. **回归测试**（`PokiTests`，纯逻辑可跑）：`PokiFsRouter` 注入临时目录构造，断言 `guestPath(forHost: dataPath.path) == nil`、`guestPath(forHost: dataPath.path + "/bin/sh") == nil`、带 `/private` 前缀形态也为 nil；并断言 Documents/App 容器其他路径仍正确映射（避免过滤过宽）。
3. **启动自检**：`LinuxSandbox.prepare` 在 `PokiFsRouter.shared.install()` 后记录一条诊断：`PokiFsRouter.shared.guestPath(forHost: LinuxRootfsManager.shared.dataPath.path)`，若非 nil 直接报明确错误（比“execFailed”可定位），并在真机日志确认 `ISHShellExecutor: do_execve failed: %d` 的 errno（预期修复前为 -2/-40/-13 之一，修复后应消失、probe 返回 marker）。

### P1（稳健性）

4. 把 `repairFakefsMetadata()` 限制在 `!ISHKernel.shared.isBooted` 时执行（`LinuxRootfsManager.swift:155-160`），避免内核运行期外部 SQLite 改 `meta.db` 与 fakefs 冲突；恢复路径在内核已 boot 时不要跑 repair。
5. `ISHShellExecutor` 保留并上报 `do_execve` errno（结果对象增加字段或 errorOutput 行），供 0.3.1 健康状态机区分 ENOENT/EACCES/ELOOP/ENOEXEC。
6. `reinstall(keepUserData:)` 的 `/root` 元数据合并问题：要么合并旧 `meta.db` 中 `/root` 子树的 paths/stats 行，要么明确仅恢复归档已有路径并清理陈旧 `LinuxRootfsKeptData`。

### P2（对齐 nanoMuse / 清理）

7. 明确记录 `applyDefaultMountOverlay`、change tracker、`performMount` 静态挂载为有意删除；若需要 `pip`/`minis-open`/profile 再行补齐（补时同样必须让 overlay 路径不落入任何 self-containing 桶）。
8. 评估 `/var/poki/app|files|shared|system` 的安全边界与 `fs_context==0` 可见性；避免把 App 容器根目录暴露给 guest。

## 9. 验证状态与未验证项

- `[已验证-静态]`：iSH 源码（`~/projects/ish-pinned@3f6384c`）与 `native/ish/libs/*` 的 sha256 一致；`fs/real.c:420`→`fs/fake.c:190-243`→`fs/path.c:240-280`→`fs/generic.c:120-132`→`kernel/exec.c:665-690` 调用链；`PokiFsRouter.swift:83-117,318-366` 与 `LinuxRootfsManager.swift:79-86` 映射关系；0.2.4 `55f9516` 引入 app 桶；zip 内 `meta.db`/`/bin/sh`/`/bin/busybox` 形状。
- `[推断]`：真机具体 `do_execve` errno（-2/-40/-13 分支取决于是否命中 rebuild 后 stats 行；三条均导致 ExecFailed）；repair 在 kernel 已 boot 时的 SQLite 并发风险。
- `[未验证]`：未在真机/iSH 实机运行，未修改源码；修复后需在设备上复测 `probeGuest`、`shell_execute`、`/etc/motd` 读取及终端命令，并抓取 `ISHShellExecutor: do_execve failed:` 日志确认。
