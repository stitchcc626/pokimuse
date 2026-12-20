# 独立审计复核报告：PokiMuse 0.3.2-alpha（沙盒反向映射根因修复 / 应用名回归）

- 对象：`D:\workspaces\deepseekworkspace\pokimuse`，基线 `0c9afd3`（0.3.1-alpha），未提交改动 10 个修改文件 + 2 个未跟踪源码/测试文件（`git status --porcelain`），另 3 个未跟踪 docs。
- 方法：只读静态复核 + 在 WSL 对照锁定 iSH 源码（`~/projects/ish-pinned @ 3f6384c`）核对调用链与预编译库哈希，未修改任何源码；唯一写入本文件。
- 时间：2026-12-20（Asia/Shanghai）。

## 1. 结论

| 级别 | 数量 | 摘要 |
| --- | --- | --- |
| P0 | 0 | 根因定位与修复方向正确，修复直接解除 `do_execve("/bin/sh")` 的伪路径前缀；未发现新 P0 |
| P1 | 1 | 新增回归测试 `testSessionStoreFallbackDoesNotLeakIntoAppBucket` 必然失败：只调用 `prepareDirectories(for:)` 未调用 `context(for:)`，`knownSessionDirs` 不含该 session，reverse 返回 nil 而非期望的 `/var/poki/workspace/note.txt` |
| P2 | 6 | 前向守卫为词法/大小写敏感且 system 桶未排除、`prepareDirectories` 不登记 known session、应用名残留若干辅助文案（助手人格 Poki）、AppName 测试未覆盖 UI 字符串、0.3.1 已知限制与 forensics §6 的 booted 期 repair 风险未变、缺 errno/映射自检诊断 |

**可发布判断：有条件可发布（app 目标静态可通过，但须先修正 P1-1 的新增测试；真机/iSH 实机与 XCTest 验证仍未完成）。** 根因链经独立源码核对成立：0.2.4 `55f9516` 把 App 容器根作为 `/var/poki/app` 桶，rootfs 位于其下 `Library/Application Support/Poki/LinuxRootfs`，iSH reverse hook 把 `<rootfs>/data` 反向映射成伪 guest 路径，污染 `generic_getpath(root)`；修复让 reverse 对 rootfs 内宿主路径返回 nil，回退到 `mount->source` 剥离，恢复 `/` 基座。

## 2. 根因链与修复复核

### 2.1 独立核对的证据（不依赖子代理结论）

- 预编译库与 pinned 源码构建一致（WSL `sha256sum`）：`libish.a c87d5fca…`、`libfakefs.a ca4604e5…`、`libish_emu.a 198c9573…` 与 `native/ish/libs/` 三文件逐字节同哈希。
- `~/projects/ish-pinned/fs/real.c:410-443`：`realfs_getpath` 先 `fakefs_bind_mount_resolve_path()`（:420），命中即采用 hook 返回路径；未命中才按 `mount->source` 剥离，剥离后为空串时由 `generic_getpath`（`fs/generic.c:120-132`）把空串转成 `/`。
- `fs/fake.c:199` 的 self-containing 守卫只作用于静态 `g_bind_mounts[]` 循环；:237-240 在循环后直接调用 `g_path_reverse_hook`，无任何 rootfs 守卫。`ISHKernel.m:1425-1451` 的 trampoline 在 Swift handler 返回 nil 时返回 false（回退默认行为），与修复假设一致。
- `kernel/init.c:mount_root` 以 `realpath(root/data)` 作为根挂载 source；`fs/path.c:241-286` `path_normalize` 对绝对路径取 `generic_getpath(current->fs->root)` 作前缀。若 reverse 把 `<rootfs>/data` 改成 `/var/poki/app/Library/.../LinuxRootfs/data`，所有绝对路径都会拼到该伪前缀下，与用户“最简命令无输出、立即 `Failed to execute command`”一致。
- 本仓库：`LinuxRootfsManager.swift:72-86` 确认 rootfs 位于 `Application Support/Poki/LinuxRootfs`（App 容器内）；`git show 55f9516 -- native/ios-app/Poki/Linux/PokiFsRouter.swift` 确认 `/var/poki/app → appContainerURL` 及 `realBuckets` 由 0.2.4 引入；`72c706d` 的 reverse 只处理 session base。
- 修复后路径：`reverse(hostPath:)` 首行 `isBackingStoreHostPath`（`PokiFsRouter.swift:365-374`）对 `<rootfs>` 及其任意子路径返回 nil → `realfs_getpath` 走默认剥离 `mount->source` → `generic_getpath` 得 `/`。标准化的 `/private` 处理（`normalizedHostPath`）与 `resolvingSymlinksInPath` 双形态基座（`bases(_:)`）覆盖 iOS `/var` → `/private/var` 与真机/模拟器路径。

### 2.2 修复完整性与影响面

- **reverse**：guard 放在所有桶之前，覆盖 app 桶与（理论上）任何其它包含 rootfs 的桶；session 已知桶分支保持原语义，未知 session 目录新增 `isSessionStoreHostPath` 拒回落到 app 桶（`PokiFsRouter.swift:394-396`）。边界判定 `matchesHost` 按路径分隔符，不会误伤 `LinuxRootfsX` 等兄弟前缀。
- **forward**：`realHostPath` 拒绝候选落在 rootfs 或 `LinuxSessions` 子树（:321-333）；`translate` 改为复用 `hostPath(forGuest:session:)`（:357-360），保留原有 `containsParentComponent` 与 session→real→system 顺序，行为等价。
- **正常功能不受影响**：`/var/poki/workspace|attachments|offloads|browser` 走 `sessionHostPath`（不经 real 守卫）；`/var/poki/app` 自身是 rootfs 的祖先而非其内路径，仍映射到容器根（`hostPath("/var/poki/app/a.txt")` 测试 :144 通过）；`/var/poki/files`（Documents）与 `/var/poki/shared`（group 容器或 support/Shared）不在 rootfs 内；`MuseSandboxTools.fileURL/workspaceSource` 用 `hostURL(forGuest:)` 映射桶根与文件，工作区/文件 Tab（`SessionFileRegistry:242-244` 只用 `/var/poki/workspace` 映射）不变；guest 经 `/var/poki/app/...LinuxRootfs` 被拒绝并得到既有 “could not map …” 错误。
- **测试夹具**：`makeRouter()` 镜像生产布局（`app/Library/Application Support/Poki/{LinuxSessions,LinuxRootfs}`）并带 `backingStoreRoots`，新测试断言 reverse(rootfs/data、data/bin/sh、data/etc、meta.db)=nil、forward 经 app 桶访问 rootfs/LinuxSessions=nil、容器其它路径仍可双向映射；`testProductionRouterProtectsBundledFakefsRootfs` 用生产构造器验证真实路径。
- **版本**：`VERSION 0.3.2-alpha`；`project-base.yml` `0.3.2-alpha / CURRENT_PROJECT_VERSION 8`；`build-ipa.sh` 默认 8；3 处 UA 均 `PokiMuse-Updates/0.3.2-alpha (iOS)`，无 0.3.1 UA 残留；`git diff --check` 通过。

## 3. 发现列表

### P1-1 `testSessionStoreFallbackDoesNotLeakIntoAppBucket` 必然失败（未登记 known session）
- 位置：`native/ios-app/PokiTests/SandboxCapabilityAccessTests.swift:109-120`；`PokiFsRouter.swift:158-168, 236-254, 376-392`
- 问题：测试只调用 `router.prepareDirectories(for: "session-a")`，随后期望 `guestPath(forHost: <base>/session-a/workspace/note.txt) == "/var/poki/workspace/note.txt"`。但 `knownSessionDirs` 仅在 `context(for:)` 中插入（`PokiFsRouter.swift:167`），`prepareDirectories` 不插入。reverse 中 `known = knownSessionDirs.contains("session-a")` 为 false → 落到 `isSessionStoreHostPath → return nil` → 断言得到 nil ≠ 预期值，**测试必红**（同样对比：既有 `testSessionBucketsStayPerSessionAndReversible` 先调了 `context(for: "session-a")` 所以通过）。
- 影响：生产 `LinuxSandbox.run` 先 `context(for:)` 再 `prepareDirectories`（`LinuxSandbox.swift:612-613`），故运行时路径不触发；但新回归测试无法通过，会使 `PokiTests` 失败，且暴露 `prepareDirectories`（被 `MuseSandboxTools:577,836` 单独调用）建立的目录在 reverse 侧不被承认的不一致。
- 建议（二选一或都做）：① 在 `prepareDirectories(for:)` 里同时 `lock { knownSessionDirs.insert(directoryName(for: session)) }`（把“目录已存在即已知”一致化，测试照写通过）；② 或在测试中补 `_ = router.context(for: "session-a")`。推荐 ① + 在测试里保留对未知目录的断言。

### P2-1 前向守卫为词法比较；system 桶与诊断接口未同步
- 位置：`PokiFsRouter.swift:335-346, 348-353, 288-302`
- 说明：`isBackingStoreHostPath/isSessionStoreHostPath` 只做字符串前缀比较，不解析大小写变体或宿主管内符号链接；若卷大小写不敏感，`/var/poki/app/library/application support/poki/linuxrootfs/...` 可能绕过 forward 守卫（reverse 侧因 F_GETPATH 返回规范宿主路径不受影响，根因已解除）。升权 `/var/poki/system` 前向映射到 `/` 时不排除 rootfs（设计上为全系统范围，且 reverse 仍保护）。`bucketName(forGuest:)` 对已拒绝的 rootfs 路径仍返回 `"app"`，仅诊断误导。
- 建议：非阻塞；可在 `realHostPath` 对候选做 `resolvingSymlinksInPath`/大小写规范化或改用体积根（把 rootfs 移出 app 桶祖先路径）；`bucketName` 与 `hostPath` 共享判定。

### P2-2 `prepareDirectories` 不登记 `knownSessionDirs` 的行为不一致
- 见 P1-1；即便不改测试，也建议让目录创建与登记同源，避免未来 PTY/新调用方只 `prepareDirectories` 时 reverse 失效。

### P2-3 应用名残留（助手人格 vs App 名需明确口径）
- 位置（仍出现字面 `"Poki"`）：`Poki/App/FirstRun.swift:227`（首启欢迎词 accessibilityLabel）、`Poki/App/AppInterfaceSize.swift:215,223`（预览无障碍 “Poki”/“Message Poki”）、`Poki/App/AppModel.swift:2121,2923`（本地通知 title `"Poki"`）、`Poki/Connect/MemoryParts.swift:212,800`、`Poki/Voice/FastVoiceTranscriber.swift:458`、`Poki/Voice/VoiceModel.swift:2555`（对话角色名）。
- 说明：本轮修复了 `InfoPlist.xcstrings` 的 `CFBundleDisplayName`（三语 → `PokiMuse`，JSON 可解析、`project-base.yml` 为 `CFBundleDisplayName: $(POKI_DISPLAY_NAME)`、`POKI_DISPLAY_NAME: PokiMuse`）、会话胶囊 `PokiHead` 与 `MessageListHeader` 默认标题；上述残留多为助手人格/通知标题/记忆作者，若产品口径是“App 名 PokiMuse、助手仍叫 Poki”，应在文档列明保持不变；若要求所有用户可见处改 PokiMuse，则 FirstRun/通知/预览无障碍仍需跟进。`LaunchArt` 词标是二进制图片资源，未核验其中是否仍写 “Poki”。
- 布局：会话胶囊 “PokiMuse” 宽约 87pt，仍在顶栏中央可用宽度（约 231pt @375 宽）内；`MessageListHeader` 12pt 无 `lineLimit`，宽度足够；未发现因改名导致的截断证据（未实机截图）。

### P2-4 `AppNameTests` 覆盖面
- 位置：`PokiTests/AppNameTests.swift`
- 说明：只断言 `InfoPlist.xcstrings` 三语值与 `project-base.yml` 两行文本；未覆盖 `HomeView` 胶囊/无障碍、`MessageListHeader` 默认 title、`PokiMenuTests` 的 accessibilityLabel 变化，也没有对 `en` state `"new"`（沿用旧值）做说明。建议补纯逻辑引用或接受为 UI 测试项（当前 UI 未实跑）。

### P2-5 0.3.1 遗留限制与 forensics §6 的 repair 并发风险未变
- `LinuxRootfsManager.installIfNeeded()` 已安装早返回仍调用 `repairFakefsMetadata()`（`LinuxRootfsManager.swift:155-160`），而 `prepareLocked → installAndValidateRootfsForBoot → installIfNeeded` 在“内核已 boot 且状态非 ready”的重试路径也会执行，等同于宿主 SQLite 与运行中的 fakefs 同库写入（forensics §6 标为推断风险，未真机证实）。本轮未改动；属既有 0.3.1 限制（P2-2/P2-3 等）一并保留。

### P2-6 可观测性
- `ISHShellExecutor.m` 仍把 `do_execve` 负 errno 折叠为 `ExecFailed(-2)`，Swift 侧只有 `failure` 分类；`PokiFsRouter` 启动时也未记录 `guestPath(forHost: rootfs/data) == nil` 的自检日志。建议后续补 errno 日志/自检（forensics §7-§8），便于同类问题定位。

## 4. 上一轮审计（AUDIT-0.3.1）为何未发现该问题

说明人：`auditor-031`（AUDIT-0.3.1-FIX 作者）。坦率复盘，这是审计方法与前提的失误，不能只归因于环境：

1. **范围锚定在“本轮 diff”**：0.3.1 审计只逐行审查 0.3.0→0.3.1 的未提交改动（沙盒健康状态机、UI），把未改动的 `PokiFsRouter.swift` 当作稳定基线；真实根因在 0.2.4 `55f9516` 引入的 `/var/poki/app` 桶，既不在 diff 里，也没做历史二分（`git log -S appGuestPrefix`）。
2. **只读 Swift、不读 iSH C 契约**：路径从 Swift 调进 vendored C（`libish.a`）后，`F_GETPATH → fakefs_bind_mount_resolve_path(reverse hook)` 的 self-containing 语义没有在 `native/ish/include` 里体现，我接受了“hook 返回 guest 路径”的表面注释，没有验证 hook 返回值会被拿去当 `generic_getpath("/")` 的基座；也没意识到 static bind 守卫不覆盖 reverse hook。
3. **未做跨实现对照**：没有对照 `third_party/nanoMuse` 的 `MinisFsRouter`（它没有 app 容器桶，rootfs 在 Documents 下不落入任何桶），因此错过了“Poki 新增 app 桶是唯一祖先包含 rootfs 的桶”这一关键差异。
4. **前提未证伪、自愈路径自我封闭**：沿用了 0.3.1 修复者“rootfs/meta.db 损坏”的假设，只审了校验器/探针/重装逻辑本身；由于校验器永远判 healthy、探针也必然 exec 失败，这套逻辑在静态上“自洽”，却没有问“若故障发生在映射层，这套恢复能否触发/收敛”。我把“重装后 needsRelaunch、重开 App 仍失败”的循环当成边界条件写入“未验证”，而没有升级为“根因证据不足、不应宣称已修复/可发布”。
5. **无运行证据却给了通过口径**：Windows 无 Xcode/iSH，未跑 XCTest、未在真机执行过 `shell_execute`，却把静态审查结论表述为“静态可发布”，没有把“沙盒首次可执行”列为阻断级实测门槛；仓库测试 `SandboxCapabilityAccessTests` 只覆盖预期内映射，未测 self-containment，我未补这类反例。
6. **应用名漏检**：`InfoPlist.xcstrings` 不在 diff 中，构建核验只看版本/图标/包结构，未检查本地化 `CFBundleDisplayName` 的实际解析值（用 `InfoPlist.strings`/`plutil` 可发现），也未核对主屏显示名与项目里 `POKI_DISPLAY_NAME` 的覆盖关系。

改进：根因结论必须与独立参照（上游/绑定 C 源码/历史提交）交叉验证并标注证据等级；对“未在真机跑过”的核心功能一律列为阻断未验证项并拒绝给“可发布”的确定口径；新增映射/权限类修复必须配 host→guest 的 self-containment 反例测试；构建核验加入 `InfoPlist.strings` 的 `CFBundleDisplayName` 检查。

## 5. 已验证与未验证

**已验证（静态/只读）**
- WSL pinned iSH 源码行号与 `realfs_getpath`/hook 桥/默认剥离逻辑；三份预编译库 sha256 与 pinned 构建完全一致。
- git 历史确认 0.2.4 `55f9516` 引入 app 桶；`PokiFsRouter.swift` 全量阅读（守卫顺序、边界匹配、/private 归一、session 分支、forward 回退行为）；调用点（`LinuxSandbox`、`MuseSandboxTools`、`SessionFileRegistry`、`DevicePrivilegeTests`）逐一核对正常路径不受影响。
- 新测试逻辑推演：`testFakefsBackingStoreIsNeverTranslatedThroughAppBucket`、`testProductionRouterProtectsBundledFakefsRootfs` 预期通过；`testSessionStoreFallbackDoesNotLeakIntoAppBucket` 预期失败（P1-1）。旧测试 `DevicePrivilegeTests` 等默认 `backingStoreRoots: []` 且不依赖被新守卫拒绝的路径。
- 版本/UA 一致性、`InfoPlist.xcstrings` JSON 与三语值、`git diff --check` 干净；无新增凭据/密钥；`InfoPlist.xcstrings` 之外未改 ObjC/iSH 源码。

**未验证 / 风险**
- 无 Xcode/Simulator/真机：`PokiTests`、`PokiUITests`、`xcodebuild` 未运行（IMPLEMENTATION 仅称 `swiftc -parse` 与 WSL 逻辑模拟 ALL CHECKS PASSED；模拟未覆盖 XCTest 的 `knownSessionDirs` 时序，故未暴露 P1-1）。
- 真机修复闭环未验证：需在设备确认 `Muse shell_execute`、`/etc/motd` `file_read`、`probeGuest` 成功且 `ISHShellExecutor: do_execve failed` 日志消失；以及 `app/files/shared` 正常访问、主屏显示名为 `PokiMuse`、胶囊/标题改名后观感。
- 审计时 `dist/` 最新仍是 `PokiMuse-0.3.1-alpha.ipa`（81,982,191 B，10:01），无 0.3.2 IPA/`BUILD-INFO`；`docs/merge/IMPLEMENTATION-0.3.2-alpha.md` 与 `docs/releases/0.3.2-alpha.md` 含 `__IPA_SIZE__`/`__IPA_SHA256__` 占位符；构建、推送、Release 证据未落地，需回填并核对 `Info.plist`（0.3.2-alpha / build 8）与 `InfoPlist.strings` 显示名。
