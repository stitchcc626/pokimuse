# e6-data 审查报告

## 结论摘要

- 范围：`native/ios-app/Poki` 下的 Backup、LogsUI、Sandbox（文件与路径）、Sessions/SessionStore、Settings（存储/密钥）、Signing、Connect（Pairing/Keychain 相关），以及 `native/ios/PokiCore` 中与持久化相关的代码。
- 方法：只读静态审查（read / grep / glob 与只读 git、目录命令）。没有修改任何源码、测试或配置，也没有运行 xcodebuild。
- 基线：分支 `pokimuse`，HEAD `cefe12c`，版本 0.3.2-alpha。
- 结果：P0 0 条，P1 3 条，P2 12 条；另有可优化点 8 条、跨范围线索 3 条。
- 总体判断：路径约束与备份格式的底子扎实（`PathConfinement` 按路径组件比较、备份带 SHA-256、沙箱根是允许列表、密钥走 Keychain）。风险集中在失败路径：磁盘与 Keychain 错误被 `try?` 吞掉、恢复流程非原子、主线程上做无上限 IO。
- 最重要的三条：E6-F1（备份扫描无上限读文件，可能 OOM）、E6-F2（恢复非原子，失败会留下半恢复状态）、E6-F3（会话写盘失败静默，可能丢会话）。

## 发现清单

### E6-F1 备份扫描在主 actor 上无上限读取沙箱文件，可能 OOM 或卡死

- 严重级别：P1
- 位置：`native/ios-app/Poki/Backup/BackupSandbox.swift:95`；`native/ios-app/Poki/Backup/PokiMuseBackupService.swift:66,89-91`；`native/ios-app/Poki/Backup/PokimuseBackupView.swift:121,184-188,197-212`
- 证据：
  - `BackupSandbox.swift:95`：`guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.count <= maxListedFileBytes else { continue }`。整个文件先读进内存，再判断是否超过 64 MB；超过时数据被直接丢弃。
  - `PokiMuseBackupService.swift:66`：`@MainActor final class PokiMuseBackupService`；`makePayload` 在 `:89-91` 同步调用 `BackupSandbox.scan`。
  - `PokimuseBackupView.swift:121`：`.onAppear { refresh() }`；`refresh()`（`:184-188`）调用 `currentSummary()`，`exportBackup()`（`:197-212`）调用 `export()`，都在 `Task { @MainActor ... }` 中。
- 根因：大小上限在读取之后才检查，且没有流式哈希；扫描、导出、恢复全部跑在主线程。
- 影响面：`Application Support/PokiMuse/Sandbox` 中只要有一个几百 MB 以上的文件，打开 Backup 页面或导出就会一次性分配同等内存，被 iOS 以内存超限终止。文件不大时，每次进入页面也会对最多 500 个文件全量读取并计算 SHA-256，主线程明显卡顿。
- 修复方案：先用 `.fileSizeKey` 判断大小再读；用 `FileHandle` 分块流式计算 SHA-256；把扫描、导出、恢复移到后台任务，只有 UI 状态更新回主 actor。
- 验证方式：在沙箱放一个 2 GB 文件，打开 Backup 页面观察内存峰值与进程是否被杀；修复后内存应平稳、页面保持可交互。

### E6-F2 备份恢复不是原子的：先清空再导入，后续任一步失败会留下半恢复状态

- 严重级别：P1
- 位置：`native/ios-app/Poki/Backup/PokiMuseBackupLive.swift:97-99,158-168`；`native/ios-app/Poki/Backup/PokiMuseBackupService.swift:148-200`
- 证据：
  - `PokiMuseBackupLive.swift:97-99`：`store.clearAll()` 之后才 `_ = try store.importData(data, by: "restore")`；import 抛错时记忆已经被清空。
  - `PokiMuseBackupLive.swift:158-168`：replace 模式先 `for id in store.sessions.map(\.id) { store.delete(id) }`，再逐个 `store.restore(item.data)`。
  - `PokiMuseBackupService.swift:163-194`：依次写 Memory → Muse Goals → Conversations → Plugins → Settings → Sandbox。merge 模式不写快照（`:154-160`）；若 Conversations 一节抛错，Memory 与 Goals 已改，Settings 与 Sandbox 未执行，`.pokimuseBackupDidRestore` 也不会发出（`:198`）。
- 根因：各节直接对线上存储做破坏性写入，没有事务或回滚；只有 replace 模式有快照。
- 影响面：磁盘满、文件保护错误，或备份里某个会话在真机上写入失败时，用户看到 “Restore Failed”，但记忆或目标已经被修改甚至清空；merge 模式没有快照兜底。
- 修复方案：先把数据写到临时副本并校验，全部成功后再切换；或为每个存储提供 savepoint / rollback；至少在任何模式都先保存快照，失败时回滚已写的节。
- 验证方式：注入一个在 Conversations 节抛错的 environment，Merge 之后对比 Memory 与恢复前；当前会不一致。

### E6-F3 会话文件写盘失败完全静默，进程退出即丢会话

- 严重级别：P1
- 位置：`native/ios-app/Poki/Sessions/SessionStore.swift:458-480,1144-1180,968-980,1208-1219`
- 证据：
  - `SessionStore.swift:474-476`：`} catch { _ = lock.withLock { ids.insert(session.id) } }`。失败只记在内存的 `WriteFailures` 里，没有日志，也没有 UI。
  - `SessionStore.swift:1156-1165`：`put` 只安排 500 ms 后的批写，失败与否不影响调用方。
  - `SessionStore.swift:977`：`try? FileManager.default.removeItem(at: url)`（delete）；`:1217`：`for url in urls { try? FileManager.default.removeItem(at: url) }`（trim）。
- 根因：错误被局部吞掉，没有上报，也没有持久化的重试队列；失败信息只活在内存里。
- 影响面：磁盘满、首次解锁前访问受保护文件等情况下，新消息或会话更新可能没有落盘，App 被杀或崩溃后丢失。删除失败会让已删会话在下次启动时重新出现。
- 修复方案：把失败暴露给用户（横幅或通知），并在下次启动时重试；删除失败要记录并重试；写入前检查可用空间。
- 验证方式：把 Sessions 目录设为只读（或填满磁盘）后发送一条消息并杀掉 App，重启后消息丢失且没有任何提示。

### E6-F4 备份与恢复的重活全部在主 actor 上执行

- 严重级别：P2
- 位置：`native/ios-app/Poki/Backup/PokiMuseBackupService.swift:66,102-107,119-132,148-200`；`native/ios-app/Poki/Backup/PokimuseBackupView.swift:184-212,234-254`
- 证据：服务是 `@MainActor`，`export`、`restore`、`saveSnapshot` 在视图的 `Task { @MainActor ... }` 中同步完成 JSON 编码、SHA-256、文件读写，以及会话、插件、设置的恢复。
- 根因：没有把 CPU 与 IO 工作移出主线程。
- 影响面：会话接近上限 200 或沙箱文件较多时，导出/恢复期间 UI 冻结，有触发 watchdog 的风险。
- 修复方案：服务改为非隔离，内部在后台队列工作，UI 只消费进度与结果。
- 验证方式：准备 200 个大会话，用 Instruments Time Profiler 测量导出期间的主线程占用。

### E6-F5 SkillStore 在 NSLock 内做整文件磁盘写入，所有读者被磁盘 IO 阻塞

- 严重级别：P2
- 位置：`native/ios/PokiCore/Sources/PokiCore/Routines.swift:655-663,668-683`
- 证据：`withFile` 在持锁状态下执行 `body`，`change` 为真时 `try? persist(file)`（`:659`）；`persist` 在锁内做 JSON 编码和两次原子写（`:668-683`）。`skills`、`notes`、`pageIndex` 等所有读取共用同一把锁。
- 根因：一把锁同时保护内存状态与磁盘 IO。
- 影响面：Memory 页面和聊天在每次记忆变更时同步写盘；其他线程读记忆会被阻塞；写入频繁时明显卡顿。
- 修复方案：锁内只取快照，锁外编码与写盘；写盘串行化并合并。
- 验证方式：在写入大记忆文件时并发读取，测量读延迟。

### E6-F6 不可读的记忆文件只复制副本，下一次写入仍会覆盖原文件

- 严重级别：P2
- 位置：`native/ios/PokiCore/Sources/PokiCore/Routines.swift:608-628`
- 证据：解码失败时 `try? FileManager.default.copyItem(at: url, to: aside)`（`:624`），但 `file` 保持默认的空 `MemoryFile()`；之后任何 `withFile(true)` 都会把新内容写到原 `agent-memory.json`（`:673`）。注释写的是 “not written over with an empty memory”（`:622`），实际只在副本复制成功且没人写入时成立。
- 根因：没有把原文件移走，也没有进入只读或降级状态。
- 影响面：记忆文件损坏（半写入、版本变化）后，用户第一次操作记忆就会永久覆盖原数据，只剩一个带时间戳的副本。
- 修复方案：把原文件 move 到一边并进入只读/待恢复状态，在用户确认前不写入；恢复成功后再删除副本。
- 验证方式：写入一个损坏的 agent-memory.json，启动后修改一条记忆，检查原文件是否被覆盖。

### E6-F7 备份的敏感名过滤过宽，正常文件被静默排除

- 严重级别：P2
- 位置：`native/ios-app/Poki/Backup/BackupSandbox.swift:34-39,53-68`
- 证据：`sensitiveFragments` 含 `"key"`、`"token"`、`"auth"`、`"identity"`、`"backup"`、`"probe"`、`"diagnostic"`，并用 `lower.contains($0)` 做子串匹配（`:59`）。因此 `keyboard.png`、`monkey.txt`、`tokenizer.py`、`author.md`、`mybackup.txt` 都会被跳过；`excludedDirectoryNames` 还会跳过名为 `tmp`、`temp`、`logs` 的目录。备份摘要里没有任何“被排除”的提示。
- 根因：用子串而不是完整组件或词边界匹配。
- 影响面：用户以为备份完整，实际缺少文件，恢复后才发现。
- 修复方案：文件名用词边界或后缀白/黑名单，目录用完整名匹配；在摘要中报告被排除的数量。
- 验证方式：在沙箱放 `keyboard.png`，导出后检查 manifest 是否包含它（当前不会）。

### E6-F8 SessionFileRegistry：锁内文件 IO、主线程 discover、索引写失败静默

- 严重级别：P2
- 位置：`native/ios-app/Poki/Sandbox/SessionFileRegistry.swift:119-121,184-226,424-453,494-524,553-632`；`native/ios-app/Poki/Sandbox/SessionFilesView.swift:248-257`
- 证据：`NSLock` 包住 `record`、`discover`、`deleteFile` 的整个文件系统遍历与删除（`:190-223`、`:427-450`、`:596-630`）；`saveLocked()` 的 `catch` 只有一句“下次变更重试”的注释（`:513-524`）；`reload()` 会把内存中尚未保存的条目直接丢弃（`:494-499`）；`SessionFilesView.reload(discover: true)` 在 `onAppear` 的主线程上调用 `pruneMissing()` 与 `discover()`（`:248-257`）。
- 根因：锁粒度过大，IO 与内存状态耦合，错误被吞掉。
- 影响面：文件多时打开 Files 页卡顿；并发记录互相阻塞；索引写失败后条目在重启时消失。
- 修复方案：锁内只改内存快照，遍历与写入放锁外；discover 移到后台；保存失败要上报并重试。
- 验证方式：在 LinuxSessions 下放几千个文件，打开 Files 页测响应；把 SessionFiles 目录设为只读，记录一个文件后重启。

### E6-F9 LogCenter：审计日志放在 Caches 且永不裁剪，写失败静默

- 严重级别：P2
- 位置：`native/ios-app/Poki/LogsUI/LogCenter.swift:61-69,191-219,242-252,362-383,408-416`；`native/ios-app/Poki/LogsUI/LogModels.swift:92-104`
- 证据：目录默认取 `cachesDirectory`（`LogCenter.swift:68`）；`LogFileNames.audit` 的注释说它是 “durable … never rotated or pruned”（`:36-37`），但审计行只是追加到同一个 Caches 目录（`:213-215`），既没有大小上限也没有清理（`pruneArchivesLocked` 只处理轮转归档，`:242-252`）。`appendBytes` 用 `try?` 吞掉写错误（`:408-416`）。`looksLikeAudit` 只要文本包含 `secret`、`unlock`、`permission` 等词就算审计（`LogModels.swift:92-104`）。
- 根因：把“不被轮转”当成“持久”，没有考虑 Caches 会被系统回收；审计判定过宽导致无界增长。
- 影响面：存储紧张时审计日志可能被系统删掉；长期运行后审计文件持续变大；磁盘满时日志静默丢失。
- 修复方案：审计日志移到 Application Support 并设上限与滚动；写失败计数并在 Logs 页显示；收窄审计判定。
- 验证方式：确认审计文件所在目录；大量写入含 “permission” 的日志，观察文件增长。

### E6-F10 ActionLog：写失败静默、加载与追加存在竞态、flush 阻塞主线程

- 严重级别：P2
- 位置：`native/ios-app/Poki/Sessions/ActionLog.swift:73-86,88-107,109-112,124-153`
- 证据：`appendOnDisk` 与 `rewriteOnDisk` 全部用 `try?`（`:133-140`、`:151-152`）；`load()` 先置 `loaded = true` 再异步读盘（`:88-107`），期间 `trim()` 可能已重写文件，随后读回的结果会把已裁剪条目重新插回内存（`:97-103`）；`flush()` 用 `ioQueue.sync {}` 从主线程等磁盘（`:110-112`）。
- 根因：异步加载与内存状态之间没有代数/版本校验；错误没有上报。
- 影响面：活动日志可能显示已裁剪的旧条目或丢失新条目；主线程短暂卡顿；磁盘错误没有提示。
- 修复方案：用串行 actor 管理状态；加载结果按当前代数合并；flush 改为 async。
- 验证方式：并发调用 add/load/trim，断言最终内存与磁盘一致。

### E6-F11 签名身份文件在导入失败时留在可共享的 Documents

- 严重级别：P2
- 位置：`native/ios-app/Poki/Signing/SelfSigner.swift:95-97,216-219,226-234`；`native/launcher/src/signer.rs:333-356`；`native/ios-app/project-base.yml:93-96`
- 证据：`Documents/PokiSetup/signing-identity.json` 含 `key_pkcs8_pem`、`team_id`、`apple_id`。Rust 端只在导入成功后 `std::fs::remove_file(&path)?`（`signer.rs:354`）；Swift 端用 `try? await decode(...)`（`SelfSigner.swift:228`）吞掉 configure/import 的错误。Documents 同时开启了 `UIFileSharingEnabled` 与 `LSSupportsOpeningDocumentsInPlace`（`project-base.yml:93-96`），并会被 iCloud/iTunes 备份。
- 根因：失败路径没有清理，错误也不可见。
- 影响面：签名私钥与 Apple ID 可能长期留在 Files 可见、可备份的位置，重装或换机时随备份一起走。
- 修复方案：无论导入成功与否都删除（或在读取前先移到受保护目录）；失败要写日志并提示。
- 验证方式：放一个 schema 错误的 signing-identity.json，启动 Poki，检查文件是否仍在 Documents。

### E6-F12 PokiHandoff.phoneKey 在 Keychain 读取失败时生成并覆盖新密钥

- 严重级别：P2
- 位置：`native/ios-app/Poki/Setup/PokiHandoff.swift:32-59`
- 证据：`if let stored = try? Keychain.read(keyAccount)`：读取抛错（例如设备首次解锁前的 `errSecInteractionNotAllowed`）与“条目不存在”分不清；随后生成新密钥并 `try? Keychain.write(...)`（`:41-48`、`:49-56`），覆盖已有条目。
- 根因：没有区分 `errSecItemNotFound` 与其他错误。
- 影响面：一次临时的 Keychain 错误就会丢弃旧的模型密钥对，已经 seal 的 model-key.json 再也打不开（文件随后被删）。
- 修复方案：只在明确 not-found 时生成；其他错误返回 nil，等下次重试。
- 验证方式：模拟 Keychain 读失败（锁定状态），确认不会写入新条目。

### E6-F13 RelayIdentity.addSecret 忽略 SecRandomCopyBytes 的返回值

- 严重级别：P2
- 位置：`native/ios-app/Poki/Connect/RelayIdentity.swift:89-99`
- 证据：`var bytes = [UInt8](repeating: 0, count: 32)` 后 `_ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)`；失败时得到全 0 的 connector secret，仍会被保存和使用（`:96-99`）。
- 根因：随机数生成错误未检查。
- 影响面：理论上可生成可预测的连接密钥（概率极低，但生成逻辑应在失败时中止）。
- 修复方案：检查返回值是否为 `errSecSuccess`，否则抛出并提示。
- 验证方式：单元测试注入失败的随机源，断言 addSecret 报错而不是保存全 0。

### E6-F14 沙箱 cat/grep 无上限读取整个文件

- 严重级别：P2
- 位置：`native/ios-app/Poki/Sandbox/SandboxShell.swift:406-413,535-542`；`native/ios-app/Poki/Sandbox/SandboxFileSystem.swift:174-190`
- 证据：`readData(_:maxBytes:)` 支持上限（`SandboxFileSystem.swift:174-190`），但 `cat` 调用 `fs.readText`（`SandboxShell.swift:410`），最终走 `Data(contentsOf: url)`（`:186`）；`grep -r` 对每个文件同样整读（`:540`）。
- 根因：命令层没有使用已有的上限参数。
- 影响面：对大沙箱文件执行 cat/grep 会内存暴涨甚至被杀。
- 修复方案：传入 maxBytes（例如 8 MB），超出时截断并提示。
- 验证方式：在沙箱创建 1 GB 文件，执行 cat，观察内存。

### E6-F15 Sandbox copy/move 覆盖目标时删除的是符号链接指向的文件

- 严重级别：P2
- 位置：`native/ios-app/Poki/Sandbox/SandboxFileSystem.swift:284-307,311-332`
- 证据：`let dst = try resolve(dstPath)` 默认 `followFinalLink: true`（`:289`、`:317`）；随后 `entryExists(at: dst)` 为真时 `removeItem(at: dst)`（`:300-304`、`:325-329`），删除的是链接目标而不是链接本身。
- 根因：覆盖判断使用了跟随最终链接的路径。
- 影响面：`cp file /link-to-file` 会先删掉链接指向的原文件再写入，链接之外的文件内容被替换；与 shell 语义（覆盖链接本身）不一致，也可能意外删除数据。
- 修复方案：目标用 `followFinalLink: false` 决策；遇到符号链接时删除链接本身或拒绝覆盖。
- 验证方式：创建 a.txt 与指向它的 link，把另一个文件 cp 到 link，检查 a.txt 是否被替换。

## 可优化点（非 bug）

- O1 `ApprovalClassifier.askOutside` 是死代码：文档（`ApprovalClassifier.swift:15-20`）说外部 agent 在 Permissive/Balanced 下可由模型批准，但 `ask` 在 `:192-199` 直接拒绝非 owner 来源，`route` 在 `:100-106` 也不会给外部会话模型路由。行为是安全的（一律交给 owner），但文档与实现不一致，建议接入或删掉。
- O2 备份快照无限累积：每次 Replace 恢复都写一份快照（`PokiMuseBackupService.swift:119-132`，目录见 `PokiMuseBackupLive.swift:35-37`），没有保留上限，长期使用会占满空间。建议只保留最近 N 份。
- O3 沙箱文件恢复不校验 manifest 里的 `sha256`（`BackupSandbox.swift:151-177`）：写盘前可以把 `entry.sha256` 与内容比对，及早发现损坏或错配。
- O4 配对记录与签名目录没有排除 iCloud 备份：`AppModel.swift:3195-3196` 写入 pairing.plist，`SetupState.swift:122-124` 定义路径，全仓只有 History、ContextArchive 等少数路径设置了 `isExcludedFromBackup`。
- O5 `AppFilesView.swift:2-3` 顶部注释仍描述 “Documents, Application Support, Caches, Temporary” 四个根，而 `AppFileStore.swift:51-59` 现在只开放 Documents 与 PokiMuse Files。
- O6 `SessionStore.put` 用 `UserDefaults.standard` 判断 sample，而不是注入的 `defaults`（`SessionStore.swift:1155`），自定义 defaults 的测试与运行时行为不一致。
- O7 `MemoryLibrary.reload` 分三次取锁读取 notes、routines、changes（`MemoryLibrary.swift:386-401`），期间有写入就会得到不一致的快照；`importFile` 整读用户选择的文件、没有大小上限（`:365`）。
- O8 `Documents/AgentBackup/poki-agent-backup.json` 是 SkillStore 的记忆副本（`Routines.swift:604-605,632-637,675-678`），而 Documents 开启了文件共享，记忆内容在 Files App 中可见。若是给 Poki Setup 的有意设计，建议在文档里说明；否则应移到受保护目录。
- O9 自动解锁密码存在 Keychain，可访问性是 AfterFirstUnlock（`Settings/AutoUnlock.swift:36` 经 `Connect/RelayIdentity.swift:322-327`）：这是锁屏时自动解锁所必需的，但意味着首次解锁后后台进程也能读到它，建议在全局审计中确认威胁模型。

## 跨范围线索（交给全局审计）

- C1 `Runtime/LocalListener.swift:150-185`：受信任电脑列表存在 UserDefaults（`local.trustedComputers`）。注释说明键是公钥指纹、属于公开数据；与 Pairing/Keychain 相关，建议全局审计确认这个设计判断。
- C2 `Connect/RelayIdentity.swift:316-356`：`Keychain.write` 对所有条目统一使用 `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`。包括模型密钥、连接器密钥、签名 vault、自动解锁密码。是否有条目应改为 WhenUnlocked，需要全局威胁模型统一决定。
- C3 `native/ios-app/project-base.yml:93-96`：Documents 同时开启文件共享与原地打开。当前 Documents 中有 `PokiSetup/`（签名身份、hello、model-key 交接）与 `AgentBackup/`（记忆副本），E6-F11 与 O8 都源于此。建议全局统一决定 Documents 里允许放什么。
- C4 `Sandbox/SessionFileRegistry.swift:237-245`：Muse 访客路径经 `PokiFsRouter.hostURL(forGuest:session:)` 映射后再由 `inspect` 重新做根约束，我在本范围内未发现越界；但 guest→host 映射本身属于 Linux 沙箱专家的范围，交给他们复核。

---

审查方式说明：以上均为静态阅读证据（文件:行号 + 代码片段）。未运行构建或测试；E6-F2、E6-F3、E6-F12、E6-F13 建议用注入失败的方式补回归测试。
