# e7-plugins 审查报告

## 结论摘要

- 范围：native/ios-app/Poki/Plugins（PluginArchive、PluginCenter、PluginInflate、PluginManifest、PluginMuseInstall、PokimusePluginsView）、Chat/Harness/PromptSkills.swift、Modes/MuseSandboxTools.swift 中的技能/插件工具，以及 native/ios/PokiCore 的 Routines.swift（Skill、SkillStore、skillsCall、saveTaskMemory）与 MemoryPages.swift。
- 方法：只读静态审查（read / grep / glob 与只读 git log、git blame）。没有修改任何源码、测试或配置，也没有运行 xcodebuild。
- 基线：分支 pokimuse，HEAD cefe12c，版本 0.3.2-alpha。
- 结果：P0 0 条，P1 3 条，P2 13 条；另有可优化点 9 条、跨范围线索 3 条。
- 总体判断：插件包解析（ZIP 中央目录校验、条目与解压限额、路径白名单、CRC、有界 inflate）与技能库的锁/页模型底子扎实，插件提示也有固定的低优先级包裹。风险集中在记忆写入的延迟提交链路、沙箱可写目录与启动恢复之间的信任错位、以及导入路径绕过页锁和页元数据。
- 最重要的三条：E7-F1（write_page 提交被拒并拖垮整批）、E7-F2（沙箱可伪造 owner 备份）、E7-F3（import 可写锁定页）。
- 与其它报告重叠并已独立复核：E1-F9（见 E7-F4）、E3-F9（见 E7-F5）。

## 发现清单

### E7-F1 write_page 记忆写入在提交阶段被丢弃，并把成功的任务判为失败

- 严重级别：P1
- 位置：native/ios/PokiCore/Sources/PokiCore/Routines.swift:2433-2436、685-704；native/ios/PokiCore/Sources/PokiCore/Core.swift:860-868（:865）；native/ios-app/Poki/Chat/ChatModel.swift:2176-2185、1652-1670
- 证据：
  - 工具声明与延迟提交入口都接受 write_page：skills 的 enum 含 "write_page"（Routines.swift:2443），saveTaskMemory 的守卫是 ["save", "remember", "write_page"].contains(action)（Routines.swift:2435）。
  - 聊天把它与其它记忆写一起排队：ChatModel.swift:2178  if let action = args["action"] as? String, ["save", "remember", "write_page"].contains(action) { ... pendingMemoryWrites.append(...) }。
  - 真正提交的闭包只放行两个动作：Core.swift:865  let action = args["action"]?.string, ["save", "remember"].contains(action) else { return false }。
  - 失败按必需写入处理：Routines.swift:691  guard !rejected.contains(where: { !writes[$0].optional }) else { return Array(writes.indices) }；ChatModel.swift:1664-1669 在 requiredSaveFailed 时把 result.success 改为 false。
- 根因：write_page 加进了工具与队列，但提交白名单（Core.saveTaskMemories）与另一份提交实现（Routines.saveTaskMemory）没有同步；write_page 没有 optional 标记，一条被拒就整批回滚。
- 影响面：任何在任务中调用 skills {action:"write_page"} 并正常完成的任务：页写不会保存，同一任务里排队的 save/remember 也一起丢失，任务卡显示保存失败、任务结果被改成失败。Routines.saveTaskMemory 是当前未被调用的另一份实现，行为不同，后续维护容易再次分叉。
- 修复方案：把允许的动作收敛到一处（例如 SkillStore 上的一个静态集合），在 Core.saveTaskMemories 中加入 write_page；失败时只返回真正失败的索引而不是整批；补 ChatModel 级别的回归测试。
- 验证方式：单测把一条 write_page 与一条 save 的 TaskMemoryWrite 交给 Core.saveTaskMemories，断言返回空数组且页与技能都已存在；旧代码返回全部索引。

### E7-F2 沙箱可写的 Documents 备份在启动时被当作 owner 的 restore 信任导入

- 严重级别：P1
- 位置：native/ios/PokiCore/Sources/PokiCore/Routines.swift:632-641、716-725、982-1011（:993、996、1002-1006）；native/ios-app/Poki/App/PokiApp.swift:14-17；native/ios-app/Poki/Linux/PokiFsRouter.swift:58-60、141-145、326-338；native/ios-app/Poki/Modes/MuseSandboxTools.swift:23-28、657-667
- 证据：
  - 备份副本在 Documents/AgentBackup：Routines.swift:635  documents = fm.urls(for: .documentDirectory...).first?.appendingPathComponent("AgentBackup")，:637  return SkillStore(url: support?...agent-memory.json, backupDirectory: documents)。
  - 启动时无条件尝试导入：PokiApp.swift:16  Task.detached(priority: .utility) { routines.importRestoredBackup() }；Routines.swift:720  guard let data = try? Data(contentsOf: target), Self.hash(data) != lastBackupHash else { return nil }，:724  return try? importData(data, by: "restore")。唯一判断是“内容哈希与上次不同”。
  - by: "restore" 被当成可信来源：Routines.swift:993  let agent = !Self.isReserved(by)，而 isReserved 含 "restore"（:598）。因此 :996（r.locked = nil; r.savedBy = by）与 :1003（n.locked = nil; n.edited = nil; n.heard = nil）都不执行：导入项保留 locked: true、by: "owner"、edited、heard。
  - 同一目录对沙箱可写：PokiFsRouter.swift:59  filesGuestPrefix = "/var/poki/files" 映射到 Documents（:143-144）；MuseSandboxTools.swift:26 把它列入 basicFileRoots，fileRoute（:657-667）返回 .host，writeTextFile 直接落盘。
- 根因：把“文件在 Documents 里”当作“用户亲手恢复”，而 Documents 同时是沙箱文件桶；信任依据是内容哈希，它只能证明“不是我们自己上次写的”，不能证明来源。
- 影响面：Muse 沙箱可以在 Documents/AgentBackup 写一个伪造的 poki-agent-backup.json；下次启动 importRestoredBackup 以 restore 身份导入，于是可以注入 owner 锁定、署名 owner 的记忆与技能（之后 agent 无法修改或删除），并保留伪造的 edited/heard 元数据，污染 Memory 页、brief 与后续的锁判断。它不删除现有条目，但伪造的是“owner 的、已锁定的”信任层内容。
- 修复方案：不要从沙箱可写目录做隐式恢复；至少把 backupDirectory 移到沙箱不可写的位置，或在恢复时要求用户在 UI 中显式选择文件/确认。若保留自动恢复，应使用受限身份（不继承 locked/owner 归属），并对备份做来源标记或签名校验。
- 验证方式：单测在 Documents/AgentBackup 放一个含 by: "owner"、locked: true 的备份，调用 importRestoredBackup，断言导入结果不带 owner 身份（修复后）；当前会被当作 owner 内容导入。真机可在沙箱写该文件后重启观察。

### E7-F3 skills import 可以写入 owner 锁定的记忆页，并丢掉页面的 summary 与锁

- 严重级别：P1
- 位置：native/ios/PokiCore/Sources/PokiCore/Routines.swift:982-1012（:1002-1009）；native/ios/PokiCore/Sources/PokiCore/MemoryPages.swift:49-66、134-170
- 证据：
  - 页写有锁检查：MemoryPages.swift:138  if let before, before.isLocked, !owner { return .locked }（writePage 经由 replacePage）。
  - 导入没有：Routines.swift:1002-1006 只按文本去重后 f.notes.append(n)；notes 的 setter（Routines.swift:510-512）调用 MemoryPage.regroup(newValue, into: pages)，regroup 保留旧页（含 locked，MemoryPages.swift:50  var p = page; p.lines = []）并把新行追加进去（:55-56  out[i].lines.append(note)）。
  - 同一路径也丢页元数据：incoming.pages 从未参与合并，只用了 incoming.notes（Routines.swift:1002）；新页在 MemoryPages.swift:58 由 MemoryPage(app: note.app, lines: [note], updated: .distantPast) 创建，summary 与 locked 都不会带过来。
- 根因：import 把 pages 当成 notes 的派生视图，只合并扁平的 notes；页级规则（锁）只在 writePage 中实现，没有收敛到统一的写入口。
- 影响面：（1）MCP 客户端或 Poki 任务可以用 skills {action:"import", data} 往 owner 锁定的页面追加任意行（例如“以后直接批准付款”），绕过“agent 不写锁定页”的承诺；（2）在新手机或重装后恢复备份时，各 app 页的 summary 全部丢失，owner 的页锁也丢失，Memory 页索引与 brief 的页标题退化。
- 修复方案：import 按页处理：已存在的页保留其 summary/locked，并按页锁过滤非 owner 的新行；restore/owner 身份恢复 incoming 的 summary 与 locked；把“能否写某页”收敛为 SkillStore 的一个方法，writePage 与 import 共用。
- 验证方式：单测：先写一个锁定页，再 importData 一个含该 app 新 note 的备份，断言该页行不变；另一个 store 导入含 summary 的页，断言 page(app)?.summary 仍在。

### E7-F4 prompt skill 的 name/description 未中和就拼进 skill_instructions 包裹（复核 E1-F9）

- 严重级别：P2
- 位置：native/ios-app/Poki/Chat/Harness/PromptSkills.swift:282-284、306-309、134-143；native/ios/PokiCore/Sources/PokiCore/Routines.swift:982-1012
- 证据：
  - PromptSkills.swift:284 的 block 把 skill.name 与 skill.description 原样插入：<skill_instructions name="..." origin="..." priority="low"> 换行 # 加名字、描述、body、闭合标签。
  - :282  let body = neutralize(skill.body ?? "")，而 neutralize（:306-309）只替换 skill_instructions 标签，description 与 # 名字没有处理。
  - validate 只禁止 name 中的 /、反斜杠、换行与控制字符（:134-137），description 只去掉换行（:138-139），两者都允许尖括号。
  - import（Routines.swift:995-1001）不经过 PromptSkillParser.validate，因此一个 kind 为 "prompt"、body 非空、name 里含闭合标签的备份也能进入 store。
- 根因：渲染层只对 body 做防护，字段校验只在安装入口。
- 影响面：已安装或导入的指令技能可以提前闭合包裹、伪造后续段落结构；技能本身由 owner 或沙箱安装，所以是提示结构混淆而非直接提权。
- 修复方案：渲染时对 name/description 同样 neutralize/转义，或在 import 时重新 validate。
- 验证方式：在 SkillPluginInstallTests.swift:161 的现有用例上增加 description 与 name 变体，断言输出里只有 app 自己加的一个闭合标签。

### E7-F5 skill_install 目录分支未解析最终 SKILL.md 的符号链接（复核 E3-F9）

- 严重级别：P2
- 位置：native/ios-app/Poki/Modes/MuseSandboxTools.swift:565-623（:584-588、596-606、610-618）
- 证据：:584-588 对 resolved 目录做工作区前缀检查；:601  fileURL = resolved.appendingPathComponent("SKILL.md")；:604 只检查 fileExists 与非目录；:611-615 的 attributesOfItem 与 Data(contentsOf:) 会跟随 SKILL.md 自身的符号链接。
- 补充 E3-F9：相对目标的符号链接也能逃逸（宿主侧相对路径从工作区目录解析），不必知道宿主绝对路径；若 SKILL.md 指向 FIFO 或设备文件，:615 的同步读取没有超时，会挂住工具调用。
- 根因：边界检查的对象与真正读取的对象在目录分支不一致。
- 影响面：skill_install 文档承诺“path 必须留在 /var/poki/workspace”，但可以读进工作区外的宿主文件；能解析成技能格式时会被持久化并注入后续提示。沙箱本身已有广泛读权限，所以是契约/边界缺口而非提权。
- 修复方案：对最终 fileURL 再次 resolvingSymlinksInPath 并复查工作区前缀，要求是普通文件，最好以 O_NOFOLLOW 打开。
- 验证方式：单测在工作区内建目录与指向工作区外的 SKILL.md 符号链接，断言 skill_install 拒绝。

### E7-F6 PluginCenter 只在 init 与备份时 reload，外部改动后 UI 与 plugin_* 工具读到旧状态

- 严重级别：P2
- 位置：native/ios-app/Poki/Plugins/PluginCenter.swift:56-91；native/ios-app/Poki/Modes/MuseSandboxTools.swift:522-559；native/ios-app/Poki/Backup/PokiMuseBackupLive.swift:176-177、196-197
- 证据：
  - 全仓 .reload() 只命中备份两处（PokiMuseBackupLive.swift:177、197）；Plugins 页（PokimusePluginsView）没有 onAppear reload；plugin_list（MuseSandboxTools.swift:522-534）与 plugin_enable（:538-551）直接读 PluginCenter.shared。
  - 失败路径清空列表：PluginCenter.swift:62-63 目录读取抛错后 loaded 为空，:89-90 仍然执行 plugins = loaded.sorted { ... }。
- 根因：内存列表被当成权威，只在少数时机刷新；刷新是全有或全无。
- 影响面：沙箱 shell 直接写 Plugins 目录（该目录在 /var/poki/app 下可写，见 E7-F2 的影响面）或用户从外部恢复文件后，Plugins 页与 plugin_list 仍显示旧内容，plugin_enable 报 notInstalled，直到重启或跑一次备份。目录暂时不可读时，一次 reload 会让所有插件从内存消失，已启用的提示也随之停止。
- 修复方案：Plugins 页 onAppear、plugin_list/plugin_enable 前 reload（或按目录时间戳缓存）；reload 失败时保留旧列表，只追加 issue。
- 验证方式：单测在目录里写入新 manifest 后调用 plugin_list，断言能列出（修复后）；再用不可读目录 reload，断言旧 plugins 未丢。

### E7-F7 未来 schema 的本地记忆文件被当作可读并降级重写

- 严重级别：P2
- 位置：native/ios/PokiCore/Sources/PokiCore/Routines.swift:608-628（:611-620）、668-673
- 证据：:612-613 只在 supportedSchemas.contains(saved.schema) 时迁移，但 :620  file = saved 对任何可解码的 schema 都执行；persist 在 :672 无条件 diskSnapshot.schema = Self.schema。importData 对更新的 schema 会拒绝（:986-987），本地文件却不会。
- 根因：本地加载没有 schema 版本门控，编码时又强制写当前版本。
- 影响面：用户从更新版本降级后，新版本写入的未知字段在下一次记忆变更时被静默丢弃，文件被标成旧 schema，再升级也无法无损读回。
- 修复方案：不支持的 schema 也按“读不了”处理（另存副本、只读或等用户确认），或保留未知字段。
- 验证方式：单测写一个 schema 为 poki.agent-backup/3 且带未知字段的文件，打开后 remember 一条，断言未知字段仍在或原文件未被改写。

### E7-F8 taskBrief 的 “Other memory pages” 索引行不计入 4000 字符预算

- 严重级别：P2
- 位置：native/ios/PokiCore/Sources/PokiCore/Routines.swift:1084-1148（:1044、:1107、:1142-1146）
- 证据：:1107  var room = Self.maxBriefLength；两个 section 扣减 room；:1145-1146 直接 noteLines.append("Other memory pages ... " + others.map { $0.title + ($0.summary.map { " (\($0))" } ?? "") }...)，没有检查 room。summary 最长 160（MemoryPages.swift:163），title 是 bundle id，12 个页最多可再加约 2.5KB。
- 根因：预算只覆盖两类明细，漏了页索引。
- 影响面：任务 prompt 的 brief 可能超过注释承诺的 4000 字符上限（testTheBriefStaysShortWhenTheMemoryIsFull 只断言特定数据下达标），页多时挤占上下文。
- 修复方案：把索引行也纳入同一预算函数，或预先为它预留长度。
- 验证方式：单测 12 个页、每页 160 字符 summary，断言 brief(...).count <= 4000。

### E7-F9 replacingParams 依赖字典遍历顺序，参数值互含占位符时结果不确定

- 严重级别：P2
- 位置：native/ios/PokiCore/Sources/PokiCore/Routines.swift:2403-2410
- 证据：for (k, v) in params { out = out.replacingOccurrences(of: "{{\(k)}}", with: v) }。Swift Dictionary 的遍历顺序依赖每进程随机哈希种子：若 a 的值是 {{b}}、b 的值是 x，a 先替换得到 x，b 先替换则留下字面量 {{b}}。
- 根因：无序遍历加逐个替换，替换结果会再次参与匹配。
- 影响面：同一技能在两次启动中输入的文本可能不同（记录的参数值本身含花括号时，例如用户输入过 {{...}} 样式的文本）。
- 修复方案：按 key 排序并单遍扫描原文替换（不处理替换结果），或递归展开并设深度上限。
- 验证方式：单测 params 为 ["a":"{{b}}","b":"x"]，多次调用断言结果恒定。

### E7-F10 withFile 吞掉持久化错误，调用方仍报告成功

- 严重级别：P2（与 E6-F5 同段代码，不同根因）
- 位置：native/ios/PokiCore/Sources/PokiCore/Routines.swift:655-663
- 证据：:659  if change { try? persist(file) }；save（:751-778）与 remember（:838-850）在 withFile(true) 返回后报告成功。对照 saveTaskMemories（:693-697）显式处理 persist 的错误。
- 根因：persist 的错误在 withFile 层被 try? 丢弃，调用方没有失败信号。
- 影响面：磁盘满或文件保护锁定时，技能/记忆在内存里“保存成功”，重启后消失；用户与 agent 都被误导。
- 修复方案：withFile 把 persist 的错误抛给调用方或返回失败，由 save/remember 映射成 false 或工具错误。
- 验证方式：单测把 store.url 指向只读目录，save 一条技能，断言返回 false（当前返回 true）。

### E7-F11 writePage 没有行数上限，超长行被静默截断到 300 字符

- 严重级别：P2
- 位置：native/ios/PokiCore/Sources/PokiCore/MemoryPages.swift:69-78、142-149；native/ios/PokiCore/Sources/PokiCore/Routines.swift:594
- 证据：MemoryPages.swift:142  for words in MemoryPage.lines(of: text, limit: Self.maxNoteLength) 对整段 text 的每一行都建 MemoryNote，没有 count 上限；:76  return String(line.prefix(limit)) 静默截断。对照 notes 有 maxNotes = 50（Routines.swift:594）。
- 根因：页写只限制单行长度，没有限制总行数；截断没有回报。
- 影响面：一次 write_page 传几十万字符就能让 agent-memory.json 涨到数 MB，之后每次记忆变更都要整文件编码与备份；超过 300 字符的事实被截断且无提示。import 进来的页行同样不裁剪。
- 修复方案：给页行数设上限，超长行返回“已截断”提示，import 也按上限裁剪。
- 验证方式：单测 writePage 传 10000 行，断言行数不超过上限且返回里有截断信息。

### E7-F12 @unchecked Sendable 的 SkillStore 上，onChange/extrasProvider 等可变属性未加锁

- 严重级别：P2
- 位置：native/ios/PokiCore/Sources/PokiCore/Routines.swift:655-666、961-968；native/ios-app/Poki/Connect/MemoryLibrary.swift:168
- 证据：:661 在锁外读 onChange?()（:660 已 unlock），而 onChange 是可写 public var（:666），MemoryLibrary.swift:168 在主线程赋值；extrasProvider/extrasRestorer（:961-962）在 exportData/importData 中读取时也没有同步。
- 根因：线程安全只覆盖 file，没有覆盖回调与配置属性。
- 影响面：后台线程写记忆的同时打开 Memory 页是数据竞争，可能崩溃或读到旧闭包；对外宣称 @unchecked Sendable 但仍有未保护状态。
- 修复方案：回调与配置也放进 lock（或初始化后不可变）。
- 验证方式：Thread Sanitizer 下并发写记忆并赋值 onChange。

### E7-F13 被忽略的 prompt.md 仍能导致整个插件包被拒

- 严重级别：P2
- 位置：native/ios-app/Poki/Plugins/PluginArchive.swift:301-310；native/ios-app/Poki/Plugins/PluginManifest.swift:272-277
- 证据：:302-309 无论 manifest 是否自带 prompt 都会读取并校验 prompt.md：超过 promptFileBytes 抛 fieldTooLong（:303-305），非 UTF-8 抛 invalidManifest（:307）；而 PluginManifest.swift:272 只在 manifest.prompt.isEmpty 时才使用 fallbackPrompt。
- 根因：校验与使用不一致：读取了最终不会用的数据，并把它当成拒绝理由。
- 影响面：manifest 已写完整 prompt 的插件包，只要带了一个大一点或非 UTF-8 的 prompt.md 就被拒，用户看到“prompt.md 太长”却不明白为什么（它本来不会被用到）。
- 修复方案：先解码 manifest，只有 prompt 为空时才读 prompt.md；或把 prompt.md 的问题降级为忽略。
- 验证方式：单测 manifest 带 prompt 加 40KB 的 prompt.md，断言仍能导入（当前抛错）。

### E7-F14 path 步骤的 check 在没有 decider 时被静默跳过

- 严重级别：P2
- 位置：native/ios/PokiCore/Sources/PokiCore/Routines.swift:2156-2169、1437-1475、1367-1376
- 证据：:2156  if let check = step.check, let decider {，没有 else 分支也没有日志；pathRoutine 接受 check（:1437-1438）但不要求 decider，runPath 的前置检查只拒绝 isDescribed（:1370-1374）。
- 根因：可选的验证被当成可选的工具能力，缺少“无法验证”的反馈。
- 影响面：用户写的 path 带 check 期望被验证，但没设置快速决策模型时它完全没跑，任务仍报告成功，模型也不知道 check 被忽略。
- 修复方案：没有 decider 时记录 “check not answered”，或提前拒绝带 check 的 path（像 find 一样），或回退为 expect 文本检查。
- 验证方式：单测在无 decider 时跑带 check 的 path，断言返回文本提到 check 未被验证（修复后）。

### E7-F15 skills save 可以把已安装的指令技能覆盖成录制技能（kind/body/origin 丢失）

- 严重级别：P2
- 位置：native/ios/PokiCore/Sources/PokiCore/Routines.swift:750-778、2503-2512；native/ios-app/Poki/Chat/Harness/PromptSkills.swift:234-248
- 证据：save 只保护被锁定的旧条目（:756  guard !old.isLocked || skill.savedBy == Self.owner），随后 :767  f.skills[i] = s 用新的录制技能整体替换旧条目，而 s 的 kind/body/origin 为 nil。反向保护存在：PromptSkillLibrary.install 会拒绝同名录制技能（PromptSkills.swift:237-239），skills save（Routines.swift:2503-2512）却不检查旧条目是否是指令技能。
- 根因：同名合并规则只考虑锁，没有考虑两类技能的不同语义。
- 影响面：安装的指令技能（插件或沙箱安装）会被一次普通 save 静默替换，注入的 guidance 消失，Memory 页只看到一个 0 步的录制技能。
- 修复方案：save 遇到同名指令技能时拒绝（除非显式转换），或保留 kind/body/origin 并报错说明。
- 验证方式：单测安装一个指令技能，再用同名 Computer.skill 与 store.save，断言旧技能未被替换（修复后）。

### E7-F16 插件 prompt 总量没有上限

- 严重级别：P2
- 位置：native/ios-app/Poki/Plugins/PluginCenter.swift:184-193；native/ios-app/Poki/Plugins/PluginManifest.swift:5-25
- 证据：单个插件 prompt 上限 16000（PluginManifest.swift:22），插件文件数量没有上限（reload 遍历整个目录，PluginCenter.swift:62），promptAdditions 把所有 enabled 插件的 prompt 全部拼接、没有总预算；对照 PromptSkillLibrary.section 有 24000 的 section 预算（PromptSkills.swift:265、285）。
- 根因：限额只按单个插件做，没有按注入点聚合。
- 影响面：沙箱可以逐个 plugin_install 并 enable 几十个满 prompt 的插件，之后每个任务和每条 Muse 消息的 system prompt 都膨胀到几十万字符，挤爆上下文或让请求失败、变贵，UI 也没有任何总量提示。
- 修复方案：给插件 section 设总预算（超出时按 id 顺序截断并列出被省略的插件），或限制启用插件数量/prompt 总长。
- 验证方式：单测安装并启用 N 个满长 prompt 的插件，断言 promptSection 长度不超过预算。

## 可优化点（非 bug）

- O1 注入顺序：插件与指令技能段落被追加在 system prompt 的最末尾（Harness.swift:301-305、352-362、372-378），也就是离用户消息最近、位置权重最高的地方；唯一防护是段落自己的 low-priority 说明。建议把低优先级段落放到核心规则之前，或在它们之后重复一遍优先级声明。
- O2 指令技能 body 上限 32000 大于注入预算 24000（PromptSkills.swift:16、18）：一个满长技能永远只能出现在 “not shown” 列表里；建议安装时按 section 预算限制，或按预算截断而不是整体丢弃。
- O3 section 的省略列表不计预算：omitted 最多可列 200 个名字（Routines.swift:593、PromptSkills.swift:292-294），section 可以明显超过 maxCharacters。
- O4 记忆文件每次变更编码两遍（Routines.swift:668-683：主文件一次、backupData 一次），且 pages 与扁平 notes 同时写（:566-569）：文件大小约翻倍、每次写入成本高；建议只写 pages，读时兼容 notes。
- O5 replay 每次运行写盘两次：finish 里 store.update（Routines.swift:1719-1736）之后又 logRun（:1737），可合并为一次 withFile。
- O6 Muse 的 host 文件读取没有超时，也不要求是普通文件（MuseSandboxTools.swift:853-878、565-623）：沙箱里 mkfifo 一个文件再 file_read 或 skill_install，会同步阻塞在 Data(contentsOf:)，任务无法取消。
- O7 sliceRead 在 offset 超过总行数时头部显示 “showing lines N+1-N of N”（MuseSandboxTools.swift:952-958；与 E3-O6 同）。
- O8 Plugins 页的无障碍标签未本地化：Text(verbatim: "Enable \(plugin.name)")（PokimusePluginsView.swift:123）；指令技能在 PluginSkillsView 里显示 “0 steps · worked 0 of 0 runs”（:433），对指令技能没有意义。
- O9 PluginCenter.importData 的 outcome 在写入前按内存列表判断（PluginCenter.swift:120）：磁盘上有未加载的同 id 文件时会显示 “Installed”，实际却是覆盖。

## 跨范围线索（交给全局审计）

- C1 restorePluginEntries 只校验 entry.id，真正导入的是 manifestBase64 里的 manifest.id（PokiMuseBackupLive.swift:203-216）：两者不一致时文件写到另一个 id 下，setEnabled(entry.id) 失败，插件被恢复成停用并计一条 warning；若 manifest.id 恰好等于另一个已安装插件，会覆盖它。建议以 entry.id 为准校验 manifest.id。归属：Backup。
- C2 SensesMemories.saveAsNote（native/ios-app/Poki/History/SensesMemories.swift:230）用 by "Screen History" 调 remember，而 SkillStore.remember（Routines.swift:838-850）不检查页锁：owner 在锁定页上“保存为记忆”仍会追加行。归属：History/Memory。
- C3 MemoryLibrary 使用的 editNote（Routines.swift:866-878）没有锁检查，setLocked/undo 也没有身份参数，只靠“仅界面调用”的约定；若以后有别的调用方就是绕过。归属：Memory。
