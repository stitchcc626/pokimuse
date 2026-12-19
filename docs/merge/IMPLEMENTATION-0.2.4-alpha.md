# pokimuse 0.2.4-alpha 实现、根因与验证记录

- 基线：0.2.3-alpha 文档提交 `8952ff1`；版本 `0.2.4-alpha`（build 5）。
- 交付：`dist/PokiMuse-0.2.4-alpha.ipa`（81,624,998 B，SHA-256 `f435a72af4f5118ababfed40457271551a1a32f59b881402d38b0b65c358f02a`）、`dist/BUILD-INFO-0.2.4-alpha.json`。
- Release：GitHub / Gitee `v0.2.4-alpha`（prerelease），资产 IPA + `BUILD-INFO.json`。
- 多智能体：workspace-fs(task-24/29)、privilege-max(task-25/30)、muse-timeline(task-26)、bubble-canvas(task-27) 并发实现；auditor-r5(task-28/31) 独立代码/项目审计，静态 P1 三项均已补修。

## 1. /var/poki/workspace fakefs 修复

**根因**：iSH fakefs 的 SQLite `meta.db`（`paths(path blob PK, inode)` + `stats(inode PK, 16B LE stat: mode,uid,gid,rdev)`）与 rootfs `data/` 目录记录不一致：workspace 节点未在父链登记/stat 错类型/孤儿 stat 或悬空 path；guest 运行时 `mv` 只产生空壳，旧版本重启不修。原 app 无宿主侧元数据助手。

**改动**
- 新 `Linux/LinuxFakefsMetadata.swift`：`import SQLite3`；打开 `rootfsPath/meta.db` 前校验 schema；全部写操作 `BEGIN IMMEDIATE/COMMIT/ROLLBACK`。`ensureDirectory` 逐级确保 `/`、`/var`、`/var/poki` 等 paths+stats 并在 `data/` 建目录（缺 path/stats 修复、孤儿复用、非目录 stat 修正为 `0o040755`，保留 uid/gid/rdev）；`renamePath` 在原行替换 `from`/`from/` 前缀、保留 inode、冲突回滚；`removePath` 删子树 paths 及无引用 stats（共享 inode 保留）。
- `repairWorkspace`（数据丢失修复后）：检测坏 workspace 后选唯一 quarantine（同时避开 DB 与宿主路径），先 `FileManager.moveItem` 同卷移动 `data/var/poki/workspace` 整树（含文件/子目录）到 `data/var/poki/workspace.broken-<ts>`；源不存在跳过；移动失败记录并返回 nil、不改 DB/不建新 workspace/不删内容；移动成功后公开 `renamePath` 改原 inode/子行到 quarantine，若 DB 事务失败则把宿主树 move 回原路径并返回 nil；旧 workspace 悬空 paths 无 stats 时先补匹配 stat 避免清理误删子行；随后公开 `ensureDirectory` 建独立新 workspace 与父链/buckets；仅真实 quarantine 目录缺失/为空才公开 `removePath` 清元数据并删空目录，非空保留全部子行/inode/stat/文件且不 removePath；清理其它孤儿 stats/悬空 path；幂等。
- `LinuxRootfsManager.installIfNeeded` 在已安装早返回与 fresh install/restore 后（kernel boot 前）均调用 repair；不改 `didResetWhileBooted`。
- `LinuxShellExecutor` prelude 用 shell 函数拦截 `mv/rm/rmdir` 对受保护 bucket 根的整根操作（仅启发式，不是安全边界；相对路径/`//`/`find -delete`/直接 syscall 可绕过；内部子路径允许）。
- 测试 `LinuxFakefsRepairTests`：缺父链/缺 workspace/孤儿 stat/僵尸 path/幂等；坏 stat workspace + 子行 `/docs`、`/docs/note.txt` + `data/` 真旧文件 → 文件移至 quarantine 内容不变、旧路径无文件、quarantine 保留 inode4/子行 inode5/6/stat、不 removePath、新 workspace 独立 inode/空目录、二次 repair 全0；`moveHostData` 故障注入零改动；SQLite trigger rename 失败宿主树回滚；空隔离搬运后清理；悬空 stat 隔离保留；helper rename/remove/共享 inode；缺失/损坏 meta.db 安全。WSL SQLite3 modulemap 实跑 6 组 PASS；真实 bundled `alpine-rootfs.zip` meta.db 副本首次修复 statsCreated=5/pathsRegistered=5/dirsEnsured=6、二次全 0。

**边界**：iSH `libfakefs.a/libish.a` 为无源码预编译库，运行期 guest `mkdir`/`rename`/`unlink` 的 C 层同事务/rename 原记录缺陷无法在二进制内修；shell prelude 仅启发式防护，不能作为运行时安全边界；启动自检无损修复既有坏记录（含用户子行/宿主文件，失败回滚/零改动），运行时异常由下次启动自检兜底；崩溃窗口可能留下无 DB 行的旧 quarantine 宿主树（字节不删但 guest 不可见，审计 P3）。

## 2. Muse 流水卡片时间线

**根因**：原 Muse 仅在状态条显示单一 activity/原始 lines，没有有序思考/命令事件模型，结束不保留过程卡；PiLoop 已产生 `thinkingDelta` 但未接入 UI。

**改动**
- `MuseSandboxRuntime`：新 `MuseSandboxTimelineItem`（id/token/kind .thinking/.command、title/toolName/command/arguments/output/thinkingText/count/startedAt/endedAt/failed、duration/isRunning/displayDuration/countLabel 0/499/1K）；`timeline` 上限 200 保留历史；`startThinking/appendThinking/endThinking`（run token 隔离、连续 delta 合并、命令后自动新卡）；`startActivity(title:toolName:command:arguments:)`、`finishActivity/finishCommand`、appendOutput 同时写命令卡；手动 `startManualCommand`；`resetForStop` 收尾运行卡，`clearTerminal(includingTimeline:)` 保留历史；旧 lines/activity API 兼容。
- `PiLoop.run` 增加 `onThinkingDelta/onThinkingEnded`，订阅 `.thinkingDelta`、`.toolCallStart`、`.messageEnd(.assistant)` 回调；`ChatModel.runModel` Muse 时用 runToken/session 校验接 runtime，performCall 传 tool_title/command/arguments 并在结束固定耗时。
- 新 `MuseSandboxTimelineView`：竖排圆角胶囊卡片；思考卡淡蓝底/灯泡/“深度思考”+数量+展开箭头；命令卡浅灰底/绿色终端图标/tool_title 短标题/右侧耗时；运行中 `TimelineView(.periodic 1s)`，结束固定；点击展开完整命令+输出/思考，默认收起，等宽可选；自动滚底；ids `muse.timeline*`。
- 放置：`MuseLinuxSandboxView` 主过程视图=时间线（原始输出折叠开关）；`MuseSandboxStatusBar` 内嵌精简可滚动时间线面板（最大高 190，任务结束保留，仅 Muse 非空显示），不改 ChatView；原终端输入/清空/重置/键盘 Done 保留。
- 测试 `MuseSandboxTimelineTests` 15 例 + 现有 Muse 测试兼容（顺序、聚合、499/1K、命令提取、运行/最终耗时、失败/输出、旧 token 隔离、历史/清空/200 上限、手动、helper/无障碍）。

**边界**：未实机 XCTest；图标用系统 symbol 颜色按实现；流式思考增长自动滚底只监听 item 变化（P2）；时间线/视图部分文案沿用中文（P2）。

## 3. 权限最大化（基础 + 越狱增强）

**改动**
- 新 `Advanced/DevicePrivilege.swift`：`DevicePrivilegeSnapshot`（Mode basic/elevated、capability 列表、jailbreakDetected/evidence/fallbackReason）；只读越狱探测（/var/jb、Cydia、sshd、/bin/bash、MobileSubstrate、cydia/sileo/zebra scheme、可写系统路径；模拟器过滤宿主 `/bin/bash`、sshd 避免误判）；elevated 探针：root shell（geteuid==0 / `/var/jb/usr/bin/sudo/su/sh` 等 posix_spawn+超时，校验 id -u=0）、系统目录读写探测（/etc/hosts 读、/var/tmp 临时写删）、ps 进程、command -v 工具、launchctl；任一核心失败回退 basic 并清系统路由/记录原因；`refresh()` Task.detached 启动异步；`AppModel.init` 调 `refreshAtLaunch()`。
- 高权限 API：`runRootCommand`、`systemProcessList`、`systemTools`、`launchDaemon(list/load/unload)`，basic 返回 supported=false 与 reason；`PokiFsRouter` 可在 elevated 设置 `/var/poki/system→/`（回退清空）。
- 基础能力：`LinuxSandbox` 移除 `maxConcurrentCommands=3` 与 slot gate（`concurrentCommandLimit=nil`），修 prepare 重入等待；`ISHKernel` fork memory guard 默认关闭 + 开关（未改 ABI）；`LinuxShellExecutor` 设置 root env HOME/USER/LOGNAME/PATH/umask；`LinuxSandbox.provisioningScript` 幂等确保 apk repositories v3.21 main/community、/etc/apk 等权限与 /tmp 1777，`ensureBuildTools` 按需 apk update && apk add build-base git；保留后台模式/Files 共享 Info 键。
- `PokiFsRouter`：基础 buckets 增 `/var/poki/app→App 容器根`、`/var/poki/files→Documents`、`/var/poki/shared→App Group`，保留 workspace/attachments/offloads/browser 会话隔离；`prepareDirectories` 不破坏真实目录；reverse 最长前缀优先；`MuseSandboxTools` 文件根允许 workspace/app/files/shared（elevated 加 system），保留 `..`/symlink 逃逸校验与 `/` 前缀修复。
- elevated 工具：`MuseSandboxTools.elevatedSpecs` 增 `host_exec/system_processes/system_tools/system_daemon`，`specs`/`activeToolNames` elevated=8、basic 恰 4；`Harness` museOnly 动态用 `specs`；`perform` 路由到真实 API；`DevicePrivilegeView` 增加执行 root id/列进程/工具/守护进程动作与结果显示。
- 硬件/网络：`DevicePrivilege` CPU/内存/磁盘/OS 与 getifaddrs/DNS/hostname 探测。
- 配置：`project-base.yml` 默认 entitlements 仅 `com.apple.security.application-groups` + `get-task-allow`；新增 `Poki/Poki-Jailbreak.entitlements` 完整私有键（平台应用/无沙盒/container-required=false/skip-library-validation/内存/虚拟地址/multicast）供越狱/特殊签名手动使用；Info 增 `LSSupportsOpeningDocumentsInPlace`、`cydia/sileo/zebra` scheme；保留 `UIFileSharingEnabled`/后台模式。
- 测试 `DevicePrivilegeTests` / `SandboxCapabilityAccessTests`：basic 4 工具/elevated 8 工具经注入假实现真实执行/回退移除；权限探针成功/失败回退 no-crash；buckets 映射/app/files/shared/system 边界/`..`/symlink；无并发 gate/fork guard 默认关；shell guard 用真实 /bin/sh 验证拒绝根操作/允许内部路径；system root 文件读取；更新 MuseSandboxToolsTests 保持断言。

**边界/如实说明**：普通未越狱设备无法靠 entitlements 逃离 iOS 沙盒或取得宿主 root；私有 entitlements 在普通签名/侧载被忽略或剥离，App 自动走 basic；真越狱 root shell/系统目录写/launchctl 需真机越狱与相应签名，未实机验证；`/var/poki/system` 映射仍以 App 进程 uid 访问系统文件（可读范围受 iOS 限制，写系统需 elevated root API）；移除并发/内存 guard 仍受设备物理 Jetsam/存储限制；无磁盘配额常量。

## 4. 助手满宽内容画布

**根因**：incoming `MessageBubble` `HStack { answer; Spacer(minLength: 60) }` 使气泡按内容收紧且右侧固定 60pt；`AnswerTable` `ViewThatFits` 可选 fixedSize 表格导致溢出被裁；代码块只是 inline 文本，没有横滚/展开。

**改动**：`MessageBubble` incoming 独立满宽分支 `VStack.frame(maxWidth:.infinity)` + 左右 10pt；`ChatView` `.poki` 行横向 inset 0；文本仍 `pokiBubble`；outgoing/guest/其他卡不变。`AnswerBlocks` 增 `.code(language,source)` 解析 fenced code（```/~~~`，未闭合/缩进保持文本）；`AnswerCodeBlock` 等宽独立卡片、语言标签/复制/>14 行折叠展开/横滚+渐隐+指示；`AnswerTable` 始终横向 ScrollView（inner fixedSize 仅在 scroll 内）、showsIndicators、GeometryReader/onScrollGeometryChange 渐隐、表头首行强调；`AnswerTextBreaker`/`WrappedAnswerText` 对 >12 字符无空白非 CJK 串插入 ZWSP 断点（Copy/无障碍/链接保原文字）；TableCell 长文本折行；配置常量 `tablePinsHeaderRow=true`、`tablePinsFirstColumn=false`。

**复现/测试**：`MessageMarkdownTests` 增 fenced/table+code/未闭合/缩进/长路径保真；新 `MessageBubbleLayoutTests` 验证满宽 390-20=370/320-20=300、10pt、不再 60pt、溢出渐隐状态、横滚配置、代码折叠、长串断点、AttributedString 保真。未实机 UI 截图。

**限制**：真正纵向吸顶/首列冻结未实现（已如实配置/说明）；AnswerBlocks 无独立图片块；部分文案硬编码（Copy 已复用本地化 key）。

## 5. 构建、发布与验证

- l10n 3459 keys/0 gap/0 unresolved；28 个改动/新增 Swift parse exit 0；生成 `Poki.entitlements` 仅 app group + get-task-allow。
- WSL `xcodebuild`（0.2.4-alpha build 5）：`BUILD SUCCEEDED=1`、`LM_SKIP=0`、`errors=0`（日志 838 行）；`verify-ipa.sh`：`IPA_VERIFY_OK`（0.2.4-alpha/build 5/arm64/signature=none）。
- IPA 81,624,998 B，SHA-256 `f435a72af4f5118ababfed40457271551a1a32f59b881402d38b0b65c358f02a`；`BUILD-INFO` version/build/size/sha 一致。
- - 代码/产物提交：`55f9516521fb8f3941fb183d5c345d3163cb9de7` → P1 修复 `2b03f72540dc683552459ecbfcb218dc1239c1d7`；标签 `v0.2.4-alpha` 指向 `2b03f72`；GitHub/Gitee 的 `refs/heads/pokimuse` 与 `refs/tags/v0.2.4-alpha` 均指 `2b03f72`（后续文档/审计定稿提交顺延分支 HEAD），无 force push。
- Release：GitHub id 489507759 / Gitee id 1481685（`v0.2.4-alpha` prerelease）；资产 `PokiMuse-0.2.4-alpha.ipa`（81,624,998 B，SHA-256 `f435a72af4f5118ababfed40457271551a1a32f59b881402d38b0b65c358f02a`，GitHub asset id 907988352）与 `BUILD-INFO.json`（528 B，build 5，asset id 907991496）；两端 IPA HEAD 200。
- 仓库 `dist/PokiMuse-0.2.4-alpha.ipa`、`dist/BUILD-INFO-0.2.4-alpha.json` 已同步；Q1 保持 active。
- - 发布核对：GitHub Release 489507759 / Gitee Release 1481685 均 `v0.2.4-alpha` prerelease，资产 IPA 81,624,998 B + BUILD-INFO.json 528 B；两端 IPA HEAD 200。
- `verify-updates-live`：`SOURCE=gitee COUNT=4`、`LATEST_TAG=v0.2.4-alpha VERSION=0.2.4-alpha PRERELEASE=true`、`IPA_URL_ALLOWED=true`、`BUILD_INFO VERSION=0.2.4-alpha BUILD=5 SIZE=81624998 SHA256=f435a72a…f02a`；`INSTALLED=0.2.3-alpha (4) RELATION=updateAvailable SUMMARY=发现新版本 HAS_UPDATE=true`；`AFTER_INSTALL=0.2.4-alpha (5) RELATION=upToDate SUMMARY=已是最新版本`；`UPDATE_LIVE_OK`（exit 0）。
- `verify-updates-model-live`：`SOURCE=gitee HAS_LOADED=true LOADING=false LATEST=v0.2.4-alpha BUILD_INFOS=[0.2.4-alpha build 5] ERRORS=0`；`0.2.3-alpha(4) RELATION=updateAvailable HAS_UPDATE=true MODEL_UPDATE_OK`；`0.2.4-alpha(5) RELATION=upToDate HAS_UPDATE=false MODEL_STATE_OK`。
- **最终通过（P0=0、P1=0）**：审计最终判定记录于报告 I 节；P1-1 数据丢失（隔离同步移动宿主树/失败零改动/rename 回滚/非空保留）、P1-2（elevated 4 工具接线 + fileURL / 前缀 + PiLoop 签名缓存）、P1-3（默认 entitlements 仅 app group+get-task-allow，私有键仅未引用 Poki-Jailbreak.entitlements）均关闭。验收边界：仅静态审计 + 可核实产物/构建/live 证据，不含真机 XCTest/UI/越狱 root/非越狱签名安装验证；残余 P2/P3 见报告。

## 6. 未执行 / 限制

- 无 iOS Simulator/真机：PokiTests/PokiUITests 及所有新增 XCTest（LinuxFakefsRepairTests、DevicePrivilegeTests、SandboxCapabilityAccessTests、MuseSandboxTimelineTests、MessageBubbleLayoutTests、MessageMarkdownTests）未实际运行，仅 parse 并随 App 构建编译；四块 UI/权限/越狱/表格布局未实机截图/点按。
- iSH 运行时 C 层元数据/改名缺陷不能由 app 直接修；启动自检 + 命令 prelude 拦截为当前边界，直接 syscall 异常需下次启动修复。
- 越狱高权限需越狱真机与签名；普通设备仅基础能力；私有 entitlements 已拆分到可选 plist，默认安装安全但普通签名不会授予。
- 表头吸顶/首列冻结、AnswerBlocks 图片块未实现；Go Voice 无 Realtime 端点（听写+文本+朗读）。
- 残余 P2：时间线图标颜色/流式增长自动滚底/部分中文硬编码；bubble 10pt vs user 16pt 留白差、表头配置常量未实装。
