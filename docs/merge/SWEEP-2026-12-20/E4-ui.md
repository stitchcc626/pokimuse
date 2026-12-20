# e4-ui 审查报告

## 结论摘要

- 范围：`native/ios-app/Poki/App`（23 个 Swift 文件）、Chat 的 HomeView / ChatView / MessageBubble / AnswerTable / AnswerCodeBlock、`Modes` 下的视图、Settings 视图层、`Shared/Typeface.swift`（本仓没有独立的 Design 目录，设计系统即 Typeface + App/Theme + App/Glass）。
- 基线：`cefe12c`（分支 `pokimuse`，0.3.2-alpha）。只读静态审查：未构建、未运行 XCTest/模拟器、未跑真机；唯一写入是本报告。
- 结果：**P0 = 0，P1 = 1，P2 = 12**。
- 最重要：
  1. **E4-F1（P1）** Auto 模式把任何含独立单词 "poki"（以及 "var"、"git"、"文件"、"指令" 等）的消息判为沙箱请求，可能把手机操作任务送进永远不会操作 iPhone 应用的 Muse 模式。
  2. **E4-F3（P2）** 切到 Files/Senses 后聊天页只是 `opacity(0)`，首页呼吸光与跑马灯建议仍在 30fps 渲染。
  3. **E4-F7（P2）** `WrappedAnswerText` 每次 body 都重跑全文字符级断行，流式长回答是 O(n²) 的主线程开销。
  4. **E4-F6（P2）** What's New 目录仍是上游 0.5.0，而 App 是 0.3.2-alpha，更新后新功能介绍永远不会出现。
  5. **E4-F4（P2）** Muse 终端页大量中文硬编码，英文界面下整页仍是中文。

## 发现清单

### E4-F1 Auto 模式把 "poki" 等常见词当成沙箱意图，任务被路由到无法操作手机的模式
- 严重级别：P1
- 位置：native/ios-app/Poki/Modes/ModeModels.swift:129-138（关键字表 :131、正则 :134）；调用点 native/ios-app/Poki/Chat/ChatModel.swift:849-852
- 证据：
  - ModeModels.swift:131 的中文关键字含 "文件"、"指令"、"目录"、"命令" 等通用词；:134 的正则 `(?i)(?<![a-z0-9_])(?:linux|shell|python|git|workspace|var|poki)(?![a-z0-9_])` 把独立单词 "poki" 也算作沙箱请求。
  - ModeModels.swift:114-124：Auto 先看显式标签，再看 QuickRequest（QuickRequest.swift:8-26 只匹配以 open/打开/launch 等开头的消息），然后 `requestsSandbox`，命中即返回 `mode: .muse`；ChatModel.swift:852 随即 `applyActive(.muse)`。
  - 可复现推演：Auto 模式下输入 "Poki 帮我记到备忘录"：无标签、QuickRequest 不匹配（不以 "打开" 开头）、正则命中 "poki" → Muse。而 ModeModels.swift:47-49 自己说明 Muse 只运行沙箱工具、绝不打开或操作 iPhone 应用。
- 根因：用词法关键字猜测意图，并把品牌词与通用词纳入沙箱集合，缺少上下文（如 `/var/poki` 路径、终端动词）。
- 影响面：Auto 模式下所有含这些词的消息；模式在无提示下被切换，用户看到 Muse 拒绝操作手机或答非所问。
- 修复方案：从沙箱正则移除 "poki"（如需路径语义，用 `/var/poki`、"poki 沙箱" 等带上下文的形式）；把 "文件/指令/目录" 收紧为更强的终端语境；保留 `@沙箱执行` 作为主通道。
- 验证方式：ModeRoutingTests.swift 增加反例，例如 `XCTAssertEqual(ModeRouting.resolve(preference: .auto, active: .poki, text: "Poki 帮我记到备忘录").mode, .poki)`；现有 "在终端运行 python 脚本" 用例应保持 .muse。

### E4-F2 切换 Tab 不复位聊天输入焦点：硬件键盘下按键进入隐藏的聊天输入框
- 严重级别：P2
- 位置：native/ios-app/Poki/App/PokiApp.swift:323-331（tabbedContent 只改 opacity/hit testing）、:367-369（onChange(of: tab) 只关抽屉）；native/ios-app/Poki/Chat/ChatView.swift:61（writing）、:261-277（ComposerInputView 的 focused 绑定）
- 证据：切 Tab 时 `mainNavigation` 不被移除，`ChatView` 的 `@State writing` 也不被任何 tab 变化复位；`PokimuseTabBarInset`（PokimuseTabBar.swift:143-153）只在收到软件键盘通知时隐藏底栏，接硬件键盘时没有通知，底栏仍在、可切 Tab。切到 Files/Senses 后隐藏的 composer 仍是 first responder，硬件键盘输入的字符进入聊天草稿（用户不可见），回到 Chat 后可能被误发。
- 根因：Tab 切换只做视觉隐藏，没有处理第一响应者/焦点。
- 影响面：外接键盘或 iPad 场景；文本进入不可见草稿，可能误发。
- 修复方案：RootView 在 `onChange(of: tab)` 时让聊天输入失焦（把 writing 提升为共享状态，或经 Environment 下发 dismiss 信号）；隐藏时同时 resignFirstResponder。
- 验证方式：模拟器接硬件键盘（或关闭软件键盘），Chat 输入框聚焦后切到 Files，输入字符不应进入草稿。

### E4-F3 切到其它 Tab 后隐藏的聊天仍在持续动画渲染
- 严重级别：P2
- 位置：native/ios-app/Poki/App/PokiApp.swift:323-331；native/ios-app/Poki/Chat/HomeView.swift:760-771（:768 的 active 条件）；native/ios-app/Poki/Chat/HomeBackdrop.swift:44-60（seen / breathing）
- 证据：`tabbedContent` 用 `.opacity(tab == .chat ? 1 : 0)` 保留 mainNavigation；HomeBackdrop 的 `seen = shown && scenePhase == .active && !covered` 只看抽屉/页面覆盖，不看当前 Tab；Marquee 的 `active: home && visible && scenePhase == .active && !covered` 同样不看 Tab。opacity 0 不会停止 TimelineView(.animation) 或跑马灯。
- 根因：可见性只用 opacity 表达，动画/时钟的开关没有接入 Tab 选择。
- 影响面：停留在 Files/Senses 页时，首页光网格（30fps MeshGradient + drawingGroup）与建议跑马灯继续工作；会话运行中聊天光晕也继续漂移。耗电、发热、挤占帧预算。
- 修复方案：给 mainNavigation 注入 `isFrontTab` 环境值，并并入 HomeBackdrop 的 seen 与 Marquee 的 active（或 tab != .chat 时暂停）；保留视图以保住状态，但停掉动画。
- 验证方式：`-pokiBackdropLog YES` 下切到 Files，backdrop.log 不再新增帧；Instruments 中 CPU 明显下降。

### E4-F4 Muse 终端界面中英混杂、整页中文硬编码
- 严重级别：P2
- 位置：native/ios-app/Poki/Modes/MuseLinuxSandboxView.swift:35,45-51,69-70,84,99-100,121,169,208,235,241,250-262,269,272,283,297,341,344；native/ios-app/Poki/Modes/MuseSandboxRuntime.swift:137,217,324；native/ios-app/Poki/Modes/MuseSandboxTimelineView.swift:69-70,117,217（该 View 目前未被实例化，仅记录）
- 证据：这些行直接写中文字面量，例如 MuseLinuxSandboxView.swift:35 `.navigationTitle(Text(verbatim: "Muse Linux 沙箱"))`、:45 `.confirmationDialog("重置 Linux 环境？", ...)`、:208 `Text(verbatim: "内置 Linux · iSH ARM64")`、:235 `.accessibilityLabel(Text(verbatim: "清空终端与时间线"))`；MuseSandboxRuntime.swift:137 `static let thinkingTitle = "深度思考"` 会成为思考卡片标题，:324 的退出行又是英文 "exit / timed out"；MuseSandboxTimelineView.swift:69-70 无障碍值拼接 "运行中"/"失败"。同模块其它文案都走 ModeCopy（如 MuseSandboxStatusBar.swift:45-64、139-156）。
- 根因：新沙箱页面直接写中文，没有接入 ModeCopy/AppLocalization。
- 影响面：英文界面用户；VoiceOver 在中英文界面读错语言；String Catalog 无法覆盖。
- 修复方案：所有可见与无障碍文案改走 `ModeCopy.text(en:zhHans:zhHant:)` 或 `AppLocalization`；运行期错误 detail 也按语言包装。
- 验证方式：`-AppleLanguages (en)` 启动并打开沙箱终端，检查无中文；中文界面回归。

### E4-F5 代码块的展开/收起按钮与无障碍标签只有英文
- 严重级别：P2
- 位置：native/ios-app/Poki/Chat/MessageBubble.swift:626-639
- 证据：`Text(verbatim: expanded ? "Collapse" : "Show all")` 与 `.accessibilityLabel(Text(verbatim: expanded ? "Collapse code" : "Show all code"))`；同文件 :650 的 Copy 用的是可本地化的 `Text("Copy")`。
- 根因：按钮文案用了 verbatim 字符串。
- 影响面：中文/繁体界面中长代码块的按钮与无障碍标签仍是英文。
- 修复方案：改用 LocalizedStringKey（"Show all"、"Collapse"），在 Localizable.xcstrings 加中英繁条目。
- 验证方式：中文界面展开长代码块，按钮文字与 VoiceOver 均为中文。

### E4-F6 What's New 目录版本与 App 版本不一致，更新后的新功能介绍永不出现
- 严重级别：P2
- 位置：native/ios-app/Poki/App/WhatsNew.swift:37-38（`version: "0.5.0"`）、:184-191（`release(for:)` 版本不等返回 nil）、:283-293（isDueAtLaunch）、:453（显示 "Poki (release.version)"）；native/ios-app/VERSION 与 native/ios-app/project-base.yml:25（0.3.2-alpha）
- 证据：运行版本是 0.3.2-alpha，而目录是上游 Poki 的 0.5.0。`WhatsNewCatalog.release(for: "0.3.2-alpha")` 为 nil，`shouldPresent` 恒 false，更新后不会有 What's New；但 `-pokiScreen whatsNew` 预览时仍显示 "Poki 0.5.0" 的旧内容。
- 根因：合并后没有把上游发布说明目录改成本分支的版本。
- 影响面：更新流程的新功能介绍、About 里的版本说明、截图/UI 测试。
- 修复方案：把 current 改成当前版本并写本分支条目（可从 docs/releases 生成）；品牌与版本号同步改为 PokiMuse 当前版本。
- 验证方式：单测断言 `WhatsNewCatalog.release(for: "0.3.2-alpha") != nil`；未 seen 时 isDueAtLaunch 为 true。

### E4-F7 WrappedAnswerText 每次求值都重做字符级断行，流式长回答 O(n²)
- 严重级别：P2
- 位置：native/ios-app/Poki/Chat/MessageBubble.swift:743-753（body 内调用）、:777-802（breakable(String)）、:804-822（breakable(AttributedString)）；表格单元格同样使用 :31-33
- 证据：`Text(AnswerTextBreaker.breakable(content))` 直接在 body 里；breakable(AttributedString) 对每个 run 逐字符新建 `AttributedString(String(character))` 再 mergeAttributes。流式回答每个 token 都会让 MessageBubble 重新求值；AnswerBlocks/AnswerMarkdown 的缓存只缓存解析结果，不缓存断行。
- 根因：昂贵转换放在视图求值路径上，没有缓存。
- 影响面：长回答、含长 URL 或代码的回答在流式输出与滚动时主线程卡顿掉帧。
- 修复方案：把断行并入已按 source 缓存的 AnswerMarkdown.parse / AnswerBlocks.blocks，或给 WrappedAnswerText 增加按 content 的缓存；也可只在文本稳定后（非 streaming）断行。
- 验证方式：Instruments Time Profiler 对比长回答流式输出前后的主线程占用；或对 10k 字符 breakable 做单元计时。

### E4-F8 执行链路展开状态存储每次全量读 UserDefaults，条目永不清理
- 严重级别：P2
- 位置：native/ios-app/Poki/Modes/MuseSandboxExecutionChain.swift:290-339（loadEntries / loadSessionDefaults / isExpanded / expandedTokens）；native/ios-app/Poki/Modes/MuseSandboxExecutionChainView.swift:402-405（syncExpansion 在 onAppear/onChange(groupTokens)）
- 证据：expandedTokens 对每个 turnToken 调 isExpanded，而后者每次读取并重建整本字典（:312 loadEntries），miss 时再 loadSessionDefaults（:313）；N 个分组 = O(N) 次全字典拷贝。entries 只增不减（reset 仅测试调用），会话多、链路长时 UserDefaults 持续膨胀。
- 根因：没有内存缓存，持久层按条目查询；缺少清理策略。
- 影响面：长会话/多次运行的主线程开销与默认存储增长。
- 修复方案：一次读取后在内存计算集合；View 持有 store 实例；按会话或数量上限清理旧条目。
- 验证方式：单测构造 500 个 token 统计 UserDefaults 读取次数；检查 plist 大小随使用增长。

### E4-F9 大字号下模式选择器仍强制三列一行，模式名被截断
- 严重级别：P2
- 位置：native/ios-app/Poki/Modes/HomeModePicker.swift:14-22（HStack、maxWidth 340）、:35-43（lineLimit(1)、minimumScaleFactor(0.8)）
- 证据：三个选项固定在 340pt 一行，文本是可缩放的 `.allo(.footnote, .semibold)`；无障碍字号下每项约 113pt，扣掉图标与内边距只剩几十点，"Poki 自动化"/"Muse 沙箱" 必然被截断（lineLimit 1，最小 0.8 倍）。
- 根因：没有针对无障碍字号的布局分支。
- 影响面：大字号用户无法分辨模式；HomePage 与 ModeCenter 都受影响。
- 修复方案：`typeSize.isAccessibilitySize` 时改为 VStack 或 Menu，并取消 lineLimit。
- 验证方式：模拟器 AX5 截图；或按字号计算每项可用宽度。

### E4-F10 底部 Tab 栏文字使用固定字号，不随 Dynamic Type 缩放
- 严重级别：P2
- 位置：native/ios-app/Poki/App/PokimuseTabBar.swift:103-114（:105 `.font(.system(size: 18, weight: ...))`、:108 `.font(.system(size: 10.5, ...))`、:110 minimumScaleFactor、:114 固定高度 48）
- 证据：图标与标签都是固定 point 大小，没有 relativeTo / ScaledMetric；同一 App 的其它控件普遍使用 .allo(...) 或 @ScaledMetric。
- 根因：新 Tab 栏没有接入字体缩放。
- 影响面：大字号用户看到 10.5pt 的极小标签，与系统 Tab 栏行为不一致。
- 修复方案：改用 .allo 或 @ScaledMetric，并给高度留自适应空间。
- 验证方式：AX5 截图对比。

### E4-F11 同一状态同时驱动 fullScreenCover 与 sheet，窗口跨阈值时呈现可能丢失
- 严重级别：P2
- 位置：native/ios-app/Poki/App/PokiApp.swift:351-356（detailsOpen）、:408-427（whatsNewOpen）
- 证据：`Binding(get: { detailsOpen && !showsSidebar }, ...)` 与 `Binding(get: { detailsOpen && showsSidebar }, ...)` 挂在同一个状态上；showsSidebar 由 onGeometryChange 随窗口宽度变化。iPad 旋转/分屏、iPhone Duo 折叠时两者会在同一次更新中互相切换，SwiftUI 对同一视图同时 dismiss/present 常丢弃后一个呈现（Attempt to present ... while a presentation is in progress）。
- 根因：用两个互斥 presentation 表达一个状态。
- 影响面：窗口尺寸变化后 detailsOpen=true 但什么都不显示；What's New 同理。
- 修复方案：只用一种 presentation（iPad 上用 sheet + presentationSizing(.page)），或在 onDismiss 里再呈现目标形态。
- 验证方式：iPad 模拟器打开设置后反复旋转/进入分屏，检查呈现与关闭。

### E4-F12 发送后 1 秒内重新输入相同文本会被清空
- 严重级别：P2
- 位置：native/ios-app/Poki/Chat/ChatView.swift:1878-1880（onChange(of: input)）与 :2364-2380（发送后的延迟清理 Task）
- 证据：发送时 `sent = (text, Date())`、input 清空；随后任何 `input == sent.text` 且 1 秒内的变更都会执行 `input = ""`；120ms 的 Task 又用 `if input == text` 再清一次。本意是撤销输入法（拼音/联想）在 Send 之后的延迟提交，但无法区分「输入法提交」与「用户重新输入同一句」。
- 根因：用文本相等 + 时间窗近似输入法提交。
- 影响面：用户重发同一条消息、或快速重打同一文本时输入被吞。
- 修复方案：依据 editorBridge 的 marked text / 提交代次判断（已有 `editorBridge.isComposingMarkedText`、`willReplaceTextExternally`），而不是文本相等；或缩短到键盘提交的明确回调。
- 验证方式：模拟器发送 "hi" 后立即再输入 "hi"，字符应保留；输入法延迟提交仍应被撤销。

### E4-F13 Typeface 的系统字体回退不随 Dynamic Type 缩放，与注释和 Allo 分支不一致
- 严重级别：P2
- 位置：native/ios-app/Shared/Typeface.swift:122-126
- 证据：Allo 分支 `Font.custom(face.family, size: size, relativeTo: style)` 会缩放；`usesAllo == false` 时返回 `.system(size: size, weight: weight)`，是固定字号，而注释写的是 "growing with style under Dynamic Type"。
- 根因：回退分支少了 UIFontMetrics。
- 影响面：Widget extension 在非英文（usesAllo=false）下，所有用 Prominent.font(size:relativeTo:) / .allo(size:relativeTo:) 的文字不随系统字号缩放；App 内（POKI_APP）不受影响。
- 修复方案：回退分支改为 `Font(UIFontMetrics(forTextStyle: style.uiKit).scaledFont(for: .systemFont(ofSize: size, weight: weight.uiKit)))`。
- 验证方式：Widget 预览在大字号下对比。

## 可优化点（非 bug）

1. **AppIconStore.bundleIDs(namedIn:)**（AppIconStore.swift:237-283）在每个字符位置对每个应用名做 `Array(name)`。虽然不在每条气泡的渲染路径上，但每次发消息都会经 ChatModel.swift:963、Harness.swift:308、TaskApps.swift:53 调用。预计算名称的字符数组并按首字符建索引可显著减少分配。
2. **HomeView.swift:903-932**：`PillLook.drawnByDefault = true` 与上方注释 "Not yet the default … Until then the pills stay live glass" 矛盾；更新注释或回退默认值，否则后来者会按错误前提改代码。
3. **ChatView.swift:1224-1251**：ChatTime.header/row 每次渲染都做 Date.FormatStyle 格式化并新建 AttributedString；长转录里每个时间分隔行都重复。可在 TranscriptLayout 里按 entry 缓存。
4. **FirstRun.swift:191-300**：WelcomeHello（以及仅供它使用的 LaunchArt 渲染路径）没有被 FirstRunGuide 使用（开始页用的是 StartHello，:153），约 110 行死代码；LaunchArt 仍有测试引用。删除或接线。
5. **MuseSandboxRuntime.swift:429-433、340-345**：lines/timeline 到上限后每条都 removeFirst（O(cap) memmove）；流式输出频繁时可用环形缓冲或批量裁剪。
6. **AnswerMarkdown / AnswerBlocks 缓存**（MessageBubble.swift:129-143、371-386）以完整源码为 key，流式过程中每个前缀都保留到 300 条；长回答时内存可观。可只缓存已完成（非 streaming）的答案。
7. **MuseSandboxExecutionChainView.swift:24-25、MuseSandboxTimelineView.swift:123**：expandedDetailHeights 只增不删，item 移除后仍保留；按当前 id 集合裁剪。
8. **HomeGreetingView**（HomeView.swift:558-580）只在 home 显示时刷新 greetedAt（:690），停留在首页跨过整点时问候语不更新；可用 TimelineView 或定时刷新。
9. **PokiPicture**（HomeView.swift:136-143）在缩放到 36pt 的图上仍用 7-8pt 阴影半径，没有按 side 缩放，会话顶栏视觉偏重。
10. **ChatView.swift:84、125、129、133** 等在 body 里多次读取 UserDefaults（sampleScene），可只读一次存为属性（主要影响 Debug/示例路径，但每次渲染都读）。

## 跨范围线索（交给全局审计）

1. **LinuxRootfsManager.reset(keepUserData:false)** 由 MuseLinuxSandboxView.swift:336-346 的确认对话框直接触发，而 iSH 内核可能已启动、其它会话命令可能在途；这是 0.3.1 审计 P1-2 / P2-2 的邻近区域，请 Linux/沙箱审计确认重置与在途命令、已启动内核的交互。
2. **MuseSandboxTools.swift**（1031 行：文件读写、技能/插件安装、提权路径）只做了调用面浏览，未逐行审查；属于沙箱/权限范围。
3. **HomeBackdrop 的逐帧 MeshGradient 与 Marquee 动画开销**（HomeBackdrop.swift:230-272）属于性能审计；本报告只指出它们在隐藏 Tab 下仍在运行。
4. **品牌残留**：HomeView.swift:191 `"Poki, " + ...`、MuseModeView.swift:32 返回按钮文字 "Poki"、WhatsNew.swift:453 "Poki \(release.version)" 等，交给全局品牌审计统一口径。
5. **SetupStep.title/summary/hint**（App/SetupState.swift:155-198）是英文硬编码；部分可能已由 SetupView 的 rowTitle/pageSummary 取代，请 Setup/本地化审计确认是否仍有活路径。
6. **PokiDetailsView / ModelSettingsView / ComposerTaskSettings / ComposerAddSheet / VoicePage** 等 Chat 下其它视图不在我被告知的文件清单内，未纳入本次审查；如需覆盖请另派范围。
