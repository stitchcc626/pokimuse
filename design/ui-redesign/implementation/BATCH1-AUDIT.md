# BATCH1-AUDIT — PokiMuse iOS 第 1 批 UI 落地独立代码审计

- 审计角色：独立只读代码审计（未修改任何生产代码、测试或构建文件；仅新增本报告）。
- 审计时间：2026-12-22（Asia/Shanghai）。
- 仓库：`D:\workspaces\deepseekworkspace\pokimuse`；基线 `HEAD = d1bd681`（`docs: record final AtomGit-primary live update verification for 0.3.7-alpha`），改动均在未提交工作区。
- 参考规范：`design/ui-redesign/README.md:57-64`（首页改版意图）、`design/ui-redesign/DESIGN-SPEC.md:9-18`（方向/触控/可访问性）、`design/ui-redesign/assets/tokens.css:1-65`（亮/暗 token）。

## 1. 结论摘要

| 级别 | 数量 | 含义 |
| --- | --- | --- |
| P0 阻断 | **0** | 未发现确定的编译/类型错误或数据/业务逻辑破坏 |
| P1 必须修 | **1** | 小屏（iPhone SE 2/3，375×667）常规字号下建议区 2×2 网格与模式选择说明文字重叠（静态几何推算，需真机/模拟器复核并修复） |
| P2 建议 | **6** | 阴影/圆角 token 保真度、顶栏尺寸细节、自绘 overlay 命中测试、测试质量、死代码/过期注释、仅前 4 条建议的可见性取舍 |

**独立结论：有条件通过（conditional pass）。** 改动严格限定在预期的 5 个 iOS 文件，未改版本、未提交；`PokiTheme` API 与调用点一致，SwiftUI 结构、iOS 18 API、测试可编译性经静态核对未发现阻断；现有 Quick Actions / accessibilityIdentifier / 键盘让位 / 编辑-忘记链路保留。合入前应处理 **P1-1**（或提供 SE 尺寸模拟器亮/暗、英文/中文、Auto 模式与带 SetupHint 的截图证据证明不重叠）；其余 P2 可排期，其中测试补强建议在本批或紧随批次完成。

## 2. 审计范围与核对基线

### 2.1 Git 状态（`git status --short -- native/ios-app`）

```
 M native/ios-app/Poki/Chat/ChatView.swift
 M native/ios-app/Poki/Chat/HomeView.swift
 M native/ios-app/PokiTests/DeviceStrainTests.swift
?? native/ios-app/Poki/Design/      (仅 PokiTheme.swift，14135 bytes)
?? native/ios-app/PokiTests/PokiThemeTests.swift   (9036 bytes)
```

- `git diff --stat`：3 files changed, 154 insertions(+), 202 deletions(-)。
- `git diff --check -- native/ios-app`：退出 0，无空白错误（仅 CRLF 提示：DeviceStrainTests 工作副本为 LF）。
- `git diff --quiet -- native/ios-app/VERSION`：退出 0；`VERSION` 仍为 `0.3.7-alpha`。
- `native/ios-app` 下无 `.orig/.rej/.bak/~/.DS_Store/.tmp` 残留；未跟踪文件仅上述 2 个新 Swift 文件。
- `git reflog` 最新三条均为 2026-12-21 的既有 docs/release 提交，本批未产生 commit/push。
- 工作区另有未跟踪目录 `design/`、`generated-images/`、`poki-app-test/`，不在 `native/ios-app` 差分内，属设计/评审/试验产物范围（见 §5）。
- 新文件纳入目标：`native/ios-app/project-base.yml:37` 以 `sources: - path: Poki` 整目录纳入 App；`:184-187` 以 `sources: [PokiTests]` 纳入测试；`project.yml`/`project-external.yml` 均 include 该基线，重生成工程后自动包含新文件。

### 2.2 已读材料

- 规范：`README.md`、`DESIGN-SPEC.md`、`assets/tokens.css`。
- 差分：`git diff -- native/ios-app` 全量（HomeView / ChatView / DeviceStrainTests）。
- 新增：`Poki/Design/PokiTheme.swift` 全文、`PokiTests/PokiThemeTests.swift` 全文。
- 关联实现：`Poki/Chat/HomeView.swift` 全文、`Poki/Chat/ChatView.swift:1580-1920`（ComposerInputView）、`Poki/App/Glass.swift:53-126`、`Poki/App/DeviceStrain.swift`、`Poki/Chat/Marquee.swift` 头部、`Poki/Modes/HomeModePicker.swift`、`Poki/Modes/ModeModels.swift`、`Poki/Modes/ModeController.swift:10-70`、`Shared/Typeface.swift:180-210`、`Poki/App/PerfSwitch.swift`（grep）。
- 关联测试：`HomeShortcutsTests.swift`、`HomeGreetingTests.swift`、`SensesSuggestionsTests.swift`、`ChatTopBarSlimTests.swift`、`ChatViewDensityTests.swift`、`DeviceStrainTests.swift`、`PokiThemeTests.swift`；另 grep 了 `PokiTests` 与 `PokiUITests` 对本次标识符的全部引用（`AppModelTests.swift:842-871`、`ChatHarnessTests.swift:582-629`、`PokiUITests/ComposerDraftFlowUITests.swift:18-28`、`PokiUITests/ChatContextUsageUITests.swift:12-21`）。

### 2.3 静态检查

- WSL `swiftc -parse`（Swift 6.4.3，`/home/simbox/.local/share/x86sim-dev/swift/usr/bin/swiftc`）对 5 个改动/新增文件逐个执行：`PokiTheme.swift`、`HomeView.swift`、`ChatView.swift`、`PokiThemeTests.swift`、`DeviceStrainTests.swift` 均 **exit 0，无语法错误**。
- `swiftc -typecheck`（带 iPhoneSimulator SDK）因本机工具链 6.4.3 与 SDK 内置 6.4.4 版本不匹配而无法执行（`failed to build module Swift ... SDK is not supported by the compiler`），未获得全量类型检查结果；类型一致性由人工逐符号核对（见 §3.A）。

## 3. 分项审计结果

### A. 编译 / 类型 / API 一致性（无 P0）

1. **调用点与定义逐项匹配**：
   - `HomeView.swift:342,426` 的 `PokiTheme.hitTarget` 与 `PokiTheme.swift:151`（`static let hitTarget: CGFloat = 44`）一致。
   - `ChatView.swift:1669` 的 `PokiTheme.hitTarget` 同上。
   - `ChatView.swift:1798-1804` 的 `PokiTheme.surface / brand / line / cardShadow` 均为 `static let … Color`（`PokiTheme.swift:49,60,74,109`），与 `.background(_:in:)`、`.strokeBorder(_:lineWidth:)`、`.shadow(color:radius:y:)` 参数类型吻合。
   - `HomeView.swift:811,816` 的 `ink2 / ink` 与 `PokiTheme.swift:67-68` 一致；`:847` 的 `.pokiCard(padding: 0)` 与 `PokiTheme.swift:384-398` 的默认参数（radius 20、fill surface、lineWidth 1、shadowed true）一致。
   - `PokiThemeTests.swift` 引用的全部符号（各颜色、`uiColor`、`surfaceGlass`、`brandShadow`、`Radius.*`、`Spacing.*`、`hitTarget`、`PokiCardSurface()` 及 `radius/padding/lineWidth/shadowed`、`PokiIconButtonStyle().background/.plain`、`PokiPrimary/SecondaryButtonStyle().fillsWidth`）都在 `PokiTheme.swift` 中以 internal 定义，`@testable import Poki` 可见。
2. **命名冲突**：全 `native/ios-app` grep `PokiTheme|PokiPrimaryButtonStyle|PokiSecondaryButtonStyle|PokiIconButtonStyle|PokiCardSurface|pokiCard|ShortcutCard|ShortcutCardButtonStyle` 仅命中新定义与本次调用点（`HomeView.swift:789,841`、`PokiTheme.swift` 各处）；`PillLook` 保留（`HomeView.swift:903-908`，供 `Marquee.swift:55`），被删除的 `pillSpeeds / MarqueeRowSignature / MarqueeIdeaKey / ShortcutPill / PillButtonStyle / PillSheet / livePillGlass / pillButtonStyle` 在全工程 0 命中，无悬空引用。
3. **SwiftUI 结构**：`ChatTopBar` 的 `HStack(spacing: 8)` 包裹独立 Settings `Button` 与原 `Menu`（`HomeView.swift:338-440`），括号/修饰链由 `-parse` 验证；`Menu` 内部 `Button/Menu/ForEach/if let` 结构未改。`suggestions()` 返回 `Group { if ideas.isEmpty { Color.clear.frame(height: 0) } else { LazyVGrid(columns:alignment:spacing:) { ForEach(ideas) { … } } } }`（`:723-733`）是合法 `@ViewBuilder` 分支；`gridColumns` 返回 `[GridItem]`（`:743-747`）；`ShortcutCard` 的 memberwise 调用顺序与属性声明顺序一致（`:763-770` vs `:789-801`）。`PokiTheme.swift` 的 `@ViewBuilder` + `switch kind`（`:241-249`）、条件 `let` 初始化（`:253-271`）、`RoundedRectangle.strokeBorder`、`@ScaledMetric` 默认值引用 `PokiTheme.hitTarget` 均符合 Swift 5.9+/Xcode 27 工具链；项目 `SWIFT_VERSION: 5.0`（`project-base.yml:26`），未启用 Swift 6 严格并发或默认 MainActor 隔离，无隔离编译风险。
4. **iOS 18 兼容**：`UIColor(resolvedColor:)`、`UITraitCollection(userInterfaceStyle:)`（iOS 13+，`PokiThemeTests.swift:33-37`）、`Color(uiColor:)`/`UIColor(Color)`（iOS 14+）、`LazyVGrid/GridItem`（iOS 14+）、`.background(_:in:)`/`.strokeBorder`（iOS 15+）均在部署目标 iOS 18.0（`project-base.yml:6-7`）之内；`glassSurface` 的 iOS 26 分支仅影响被替换掉的调用点。
5. **测试可编译性**：`DeviceStrainTests.swift:66` 的 `.environment(\.accessibilityEnabled, true)` 与既有 `HomeShortcutsTests.swift:199`、`ChatScrollTests.swift:184` 等 20+ 处用法一致，是项目既有测试约定；`suggestionCards(in:)` 的 `responds(to:)/perform/accessibilityElements/accessibilityElementCount/accessibilityElement(at:)` 遍历与 `HomeShortcutsTests.swift:212-230` 同构；`@MainActor` 类内同步调用无隔离冲突。`PokiThemeTests` 的 `XCTAssertEqual(CGFloat, CGFloat, accuracy:)`、`XCTAssertTrue(resolved.getRed(...))` 与项目已有测试风格一致。

### B. 行为回归

- **顶栏入口**：会话抽屉按钮 `chat.threads` 保留（`HomeView.swift:327-336`）；设置从 `Menu` 末项提为独立 44pt 玻璃圆钮（`:339-350`），标识 `home.settings`、标签 `Settings`、大字号视图均保留；`Menu` 仍含新建 `home.newChat`（`:353-360`，`busy` 时禁用）、上下文用量 `home.contextUsage`（`:362-371`，仅非首页且 summary 非空）、模式子菜单 `home.modeMenu` + `home.mode.<rawValue>`（`:373-393`）、视图密度 `home.viewMenu` + `home.viewDensity.<rawValue>`（`:395-415`）、会话 `home.conversations`（`:417-424`）。更多按钮仍为 `home.quickActions`（`:432`），仅可见文案由“Quick Actions/快捷操作”改为“More/更多”（`:431,435`）。UI 测试按 identifier 查找 `home.quickActions`、`home.newChat`、`home.contextUsage`（`PokiUITests/ComposerDraftFlowUITests.swift:18-28`、`ChatContextUsageUITests.swift:12-21`），不受改名影响。
- **建议卡手势**：`Button { if !locked { pick() } }` + `ShortcutCardButtonStyle` + `simultaneousGesture(LongPressGesture(minimumDuration: 0.4))`（`HomeView.swift:804-829`）与原 0.4s 长按一致；`hold` 仅 `home && !busy` 时记录 `HeldShortcut`（`:765-769`），`busy = held != nil || editing != nil || editNext != nil`（`:774`）；`popover(item: $held, attachmentAnchor: .rect(.rect(menuAnchor)), arrowEdge: .bottom)` + `ShortcutMenu`（Edit/Forget）+ `onDisappear` 链式打开 `ShortcutEditor` 的逻辑未改（`:651-663, 874-901`）。`ScreenPlace` 探针改挂在 Button 外侧背景（`:828, 855-871`），取到的仍是卡片布局 frame，`menuAnchor` 逻辑不变（`:750-754`）。Edit 走 `shortcutStore.edit`、Forget 走 `shortcutStore.forget`（`:659, 770`），未触碰业务/存储层。
- **键盘让位 / 空态**：`showPills = !writing && !editorTyping`（`:667`）；非滚动布局保持挂载，仅 `.opacity/.scaleEffect/.offset/.allowsHitTesting/.accessibilityHidden`（`:704-716`）；滚动布局（AX 字号或 compact 高度）从流中移除并带原 transition（`:695-700`）。空列表时 `Color.clear.frame(height: 0)`（`:726-727`），不产生空 Marquee，也不崩溃。
- **数据来源与排序**：`Array(shortcutStore.shortcuts.prefix(4))`（`:724`），排序、过滤、本地化、privacy 过滤均在 `HomeShortcutStore`，本批未改；`SensesSuggestionsTests` 覆盖的 `SensesSuggestions` 逻辑未被触碰。
- **输入 dock**：仅把 `ComposerInputView` 外层容器的 `.glassSurface(..., fallback: .bar)` 换成 `PokiTheme.surface` 圆角填充 + 1pt `line` / 聚焦 2pt `brand` 描边 + `cardShadow` 阴影，并把 `buttonHitSide` 的常量 44 换为 `PokiTheme.hitTarget`（值仍为 44）（`ChatView.swift:1669, 1798-1804`）。`glassSurface` 本身只加背景/材质、不改变布局（`Glass.swift:87-101, 143+`），替换前后的 `.padding(controlInset)`、`.contentShape`、`.onTapGesture`、`.onGeometryChange`、`.coordinateSpace`、`.sheet`、键盘/焦点/草稿/附件/mention 状态全部原样（`ChatView.swift:1795-1905`），标识符与几何逻辑未变。
- **未破坏项**：`PokiHead`（`HomeView.swift:228-280`）与调用（`:443-447`）、`HomeModePicker`（`:677`）、`HomeGreetingView`（`:674`）、`PokiPortrait/BearCanvas` 的 DeviceStrain 逻辑（`DeviceStrain.swift`、`LiveBear.swift:385`）均未被本批修改。
- **唯一行为性风险**：见 **P1-1**。

### C. 可访问性与动态字体

- 触控：新 Settings / More 图标固定 44×44（`HomeView.swift:342,426,462-467`，`PokiTheme.hitTarget=44`）；`sizes.button = max(44, 48*scale)`（`:68`）；建议卡最小高 92、宽度为两列弹性（`:823-825`）；Composer `buttonHitSide = max(44, buttonDiameter)`（`ChatView.swift:1668-1669`）。均 ≥44pt。`PokiTheme` 按钮样式：文字按钮 `minHeight = max(44, scaledMinHeight)`（`PokiTheme.swift:232,279`），图标按钮 44×44（`:321`）。
- 标签/提示/操作：卡片保留 `accessibilityLabel([appName, text].joined(", "))`、`accessibilityHint`（Puts this in the message field）、命名动作 `Edit`/`Forget`、`accessibilityIdentifier("home.idea." + …)`（`HomeView.swift:830-835`）；新 Settings 保留 `.accessibilityLabel(Text("Settings"))`、identifier、Large Content Viewer（`:346-350`）；More 保留 Large Content Viewer（`:433-439`）。
- AX 单列：`typeSize.isAccessibilitySize` 时 `gridColumns` 单列 `flexible`（`:743-747`），文字行数上限放宽到 4 行（`:817`），并且 AX 字号走 `ScrollView` 分支（`:627-635`），4 张高卡片可滚动到达。
- Dynamic Type：标题/副标题改用 `.allo(.subheadline, .semibold)`/`.allo(.caption, .semibold)`（`HomeView.swift:809-819`），沿用项目 `Font.allo` 动态字阶（`Shared/Typeface.swift:180-189`）；图标 `@ScaledMetric(relativeTo: .subheadline) iconSide = 32` 仅上限截到 36（`HomeView.swift:801,806`），不会无限撑破两列布局。
- Reduce Motion：卡片按压动效在 `reduceMotion` 下关闭缩放/透明度动画（`HomeView.swift:848-850`），进/出场与隐藏偏移沿用原 `reduceMotion ? …` 分支（`:699, 709-715, 738-740`）；`PokiButtonLabel.pressScale` 与 `.animation` 同样尊重 Reduce Motion（`PokiTheme.swift:293-294, 329-336`）。未引入自动循环动画。
- 对比度（静态计算，WCAG 相对亮度）：卡片标题 `ink/surface` 亮 **17.29:1**、暗 **15.78:1**；副标题 `ink2/surface` 亮 **7.48:1**、暗 **8.76:1**；主品牌白字 `#006FE8` **4.73:1**、`#005CCB` **6.19:1**；暗色 `#4DA3FF` 对 `#0D1A2D` **6.65:1**，`on-brand #04101F` 对 `#4DA3FF` **7.28:1**。Composer 聚焦描边 `brand` 对 surface 亮 4.73:1 / 暗 6.65:1。均达标；未聚焦 1pt `line` 边线约 1.3:1 属 token 原值/弱边界设计取舍，不计缺陷。

### D. 设计 token 一致性

逐项对照 `tokens.css`：

| 项目 | tokens.css（亮/暗） | PokiTheme.swift | 结果 |
| --- | --- | --- | --- |
| brand / brandStrong / brandInk / onBrand | `#006FE8/#4DA3FF`、`#005CCB/#7AB9FF`、`#075FCB/#9CCBFF`、`#FFFFFF/#04101F` | `:49-54` | 一致 |
| bg / bgElevated / surface / surface2 / surface3 | `#EEF4FB/#050B16`、`#F8FBFF/#08111F`、`#FFFFFF/#0D1A2D`、`#F4F8FD/#0A1628`、`#E9F1FA/#12253E` | `:58-62` | 一致 |
| ink / ink2 / ink3 / inkInverse | `#0E1B2E/#EDF4FF`、`#46566C/#A9B9D0`、`#5F6F86/#8496B0`、`#FFFFFF/#06101E` | `:67-70` | 一致（本批卡片实际用到 `ink`、`ink2`） |
| line / lineStrong / controlLine | `#DAE5F1/#1C3049`、`#BFD1E5/#2A4565`、`#7488A3/#5C7798` | `:74-76` | 一致（卡片与 Composer 边线） |
| surface-glass | `rgba(255,255,255,.80)` / `rgba(10,22,40,.82)` | `:63`（`#FFFFFF` .80 / `#0A1628` .82） | 一致（本批未直接使用） |
| green/red/amber 及 soft/ink/line、sky1-3 | tokens.css `:17-19,35-38,102-104` | `:80-104` | 逐值一致（本批未直接使用） |
| --shadow-1 | 亮两层 `0 2px 8px rgba(15,45,92,.06), 0 1px 2px rgba(15,45,92,.04)`；暗 `0 0 0 1px rgba(120,170,255,.06), 0 2px 10px rgba(0,0,0,.35)` | `:109` 仅取 `#0F2D5C` .06 / `#000` .35；`PokiCardSurface` `:372-377` 只画单层 y2（亮 r8 / 暗 r10） | **部分**：亮缺第二层、暗缺 1px 冷蓝环（P2-1） |
| --shadow-brand | `rgba(1,119,253,.28)` / `.36` | `:111` `#0177FD` .28 / .36 | 颜色一致；未用于本批页面 |
| --radius-* | 8/12/16/20/28/36/999 | `Radius` `:115-125` | 一致；另有 `Radius.button = 14` **不是** tokens.css 值（P2-1） |
| --sp-* | 4/8/12/16/20/24/32/40/48 | `Spacing` `:129-148` | 一致（别名为额外便利） |

实际落地映射：建议卡 `pokiCard(padding: 0)` → `surface` 填充、1pt `line` 边线、圆角 `Radius.lg=20`、`cardShadow`（`PokiTheme.swift:343-398`，`HomeView.swift:847`）；Composer → `surface` 填充、未聚焦 1pt `line`、聚焦 2pt `brand`、`cardShadow` r10 y2（`ChatView.swift:1798-1804`）。浅色 `#006FE8/#005CCB/#5F6F86` 与暗色 `#4DA3FF` 全部按 tokens 落地。

### E. 测试质量

- **合理更新**：`DeviceStrainTests` 旧断言依赖 `MarqueeScrollView` 的 `running` 状态；该结构已从首页移除，改为断言无 Marquee、卡片标识稳定、热态仍降级熊渲染（`DeviceStrainTests.swift:20-60`），保留并继续验证了 DeviceStrain 对 3D 熊的核心行为（`:48-57`），不是删除覆盖。新测试在旧代码上会因 `marquees.isEmpty` 失败，具备回归意义。
- **不足（P2-4）**：
  1. `suggestionCards(in:)` 返回 `Set<String>` 标识符（`DeviceStrainTests.swift:87-106`）；同名 app 的多张卡会合并，`cards.count <= 4` 不能证明“恰好前 4 张/2 列/2 行”，`XCTAssertEqual(..., cards)` 只证明标识符集合未变，不能证明“stays mounted”（视图被重建也会通过）。
  2. `testTheSuggestionsAreAFixedGridWithNoMarqueeToRest` 中 Low Power 开/关的两段（`:28-36`）对不读取 `DeviceStrain` 的静态网格是恒真断言；删除 `lowPower` 的全部有效覆盖后，没有替代断言验证 `lowPower` 对 `HomeBackdrop`/`TalkEdgeGlow`/`LiveBear`（仍在用 `resting`）的影响。
  3. `PokiThemeTests` 规模可观但主要是“同一组十六进制字面量抄两遍”：测试不读取 `tokens.css`，只验证 `PokiTheme` 与测试内硬编码值相等；若 token 规范更新而两处都忘改，测试仍绿。未覆盖 `cardShadow` 颜色/alpha、`surfaceGlass` 颜色（仅 alpha）、`success/warning/danger` 别名、`sky1-3`、`brandShadow` RGB；`testStyleDefaultsUseSharedTokens`（`:186-197`）仅断言默认参数等于同文件常量，不验证样式实际产出的 44pt/描边/颜色；`testHitTargetIs44Points` 两条断言互为重复（`:181-184`）。
  4. 本批新增行为缺少针对性测试：顶栏 Settings 独立按钮可达/不拦截 PokiHead、More 菜单仍含全部旧项、卡片 tap 填词、0.4s 长按弹出 Edit/Forget、Forget 后消失、Edit 进入编辑器、空列表、AX 字号单列、键盘抬起时隐藏且不可点。既有无障碍测试 `HomeShortcutsTests.swift:190-245` 只点 Slack（第 1）与 Messages（第 3），二者恰好落在新 `prefix(4)` 内（排序见 `HomeShortcutsTests.swift:74-77`），因此**不会发现第 5 条以后建议不可达**；`AppModelTests.swift:865-871` 也仅匹配任意 `home.idea.` 前缀。
  5. `PokiThemeTests` 对 `Color → UIColor → resolvedColor(with:)` 的依赖（`:36-45`）未在本次审计环境运行；若 `UIColor(Color(uiColor: dynamic))` 不保留动态 provider，测试会直接失败（不是假阳性），需在模拟器确认。

### F. 范围与规范

- 改动文件与预期完全一致（§2.1）：仅 3 个修改 + 2 个新增 iOS 文件；`ChatView.swift` 仅 `ComposerInputView` 视觉两处（`:1669, 1798-1804`）；未改 VERSION、业务/模型/沙盒逻辑、其它无关文件；无 commit/push。✔
- 未新增/修改本地化字符串表：新可见文案 “More/更多” 走既有 `ModeCopy` 内联三语模式（`HomeView.swift:431,435`），与设计批处理风格一致；如后续要求全部进 String Catalog，可另行补录（不计本批缺陷）。

## 4. 问题清单（证据）

### P0（阻断）— 无

未发现确定性的编译/类型错误、数据破坏、业务逻辑改动或既有标识符丢失。

### P1（必须修）

#### P1-1 小屏常规字号下，底部固定的 2×2 建议网格与模式选择区/提示行重叠

- **位置**：`native/ios-app/Poki/Chat/HomeView.swift:624, 686-687, 694-717, 720-747, 803-825`；对照 `native/ios-app/Poki/Modes/HomeModePicker.swift:12-27, 43-44, 90-99`；调用点 `ChatView.swift:191-197`。
- **机制**：非 AX、非 compact 高度走 `scrolls == false`，建议区放在整页 `VStack` 的 `.overlay(alignment: .bottom)` 中（`:704-716`），**不参与父布局高度计算**，因此不会把上方内容顶开；网格高度由两张 92pt 卡片 + 10pt 行距 + 2pt 顶距 = **196pt**（`:824` minHeight 92，`:729` spacing 10，`:734` top padding 2），再加 `.padding(.bottom, 34)`（`:709`），占据屏幕底部约 230pt。
- **量化（iPhone SE 2/3，375×667，iOS 18 仍支持）**：`inset = max(24, min(112, 667×0.29−72)) = 112`（`:624`）；顶部内容先 `padding(.top, 112)` 再 `offset(y: 112−24=88)`（`:686-687`），头像顶边落在 y≈200。随后：头像 80+4 → 284；spacing 12 → 问候（两行 28pt，约 66pt）→ ~362；spacing 12 → `HomeModePicker` ~374 起。默认模式 `.poki`（`ModeController.swift:40`）会显示 `.caption` 说明文字，英文原文约 190 字符、宽度 ≤330、`lineLimit(3)`（`HomeModePicker.swift:90-99`），3 行 ≈48pt；含 44pt 分段控件、间距与顶部 2pt，picker 高约 100pt → 底部约 **y≈474**。而网格顶边 = 667 − 34 − 196 ≈ **y≈437**。→ 英文默认态重叠约 **37pt**，覆盖模式说明文字最下 2 行左右；中文约 2 行说明时仍重叠约 **20pt**；`.auto` 模式（额外状态行+帮助文案）、显示 `SetupHintLine` footer（`ChatView.swift:193-196`）或稍大非 AX 字号会进一步扩大重叠。因为 overlay 在 ZStack 顺序中位于主内容之上，卡片会**盖住文字并优先接收该区域触摸**，导致模式说明被遮挡/点不中。
- **为何旧版没有**：旧版两行胶囊高度约 48×2+8=104（加上 2pt 顶距 106），顶边约 y≈527，与内容底 ~474 仍有 ~53pt 余量；本批卡片最小高 92、总高 196 是直接诱因（diff 中 `ShortcutPill`→`ShortcutCard` 与 `.overlay` 结构未变，但高度近翻倍）。
- **验证状态**：以上为基于源码常量的静态几何推算（未在 SE 模拟器截图实测）；结论对 375×812 以上机型不成立（812 时网格顶边 582，余量 >100pt）。
- **修复建议（任选其一并加 SE 回归证据）**：① 将 `scrolls` 条件扩为按可用高度阈值切换（例如 `geometry.size.height < 750` 时也走 `ScrollView` 流式布局），让网格进入文档流；② 或对非滚动布局按高度动态缩小 `inset`/顶部偏移（如 `height*0.29-72` 不再被下限 112 抬高），给底部让出 ≥196+34 的空间；③ 或在低高度下缩小卡片 `minHeight`/改横排紧凑卡片。修复后请在 **iPhone SE (3rd gen) 模拟器** 覆盖：英文/简体中文、Light/Dark、模式 Poki/Auto、含/不含 SetupHint、常规字号，确认无遮挡、无越界点击。

### P2（建议，不阻断）

1. **P2-1 token 保真度与文档表述**：`PokiTheme.swift:6` 声称 Every value mirrors tokens.css，实际 `PokiCardSurface`（`:372-377`）与 Composer（`ChatView.swift:1804`）只实现了单层投影——亮色缺 `0 1px 2px rgba(15,45,92,.04)`，暗色缺 `0 0 0 1px rgba(120,170,255,.06)` 冷蓝环；Composer 亮色半径 10 而 `--shadow-1` 亮色为 8px；`Radius.button = 14`（`:124`）在 `tokens.css` 无对应变量（`Radius` 为 8/12/16/20/28/36/999）。建议把 14pt 标注为组件自定常量或改回 12/16 token，并在文档注释中明确阴影为近似实现；若设计验收要求逐像素对齐 CSS，应补上第二层阴影/暗色描边。
2. **P2-2 顶栏尺寸细节与极窄宽度**：新 Settings / More 的 glyph 固定 `side: 44`（`HomeView.swift:342,426`），而左侧 `chat.threads` 仍用 `sizes.button`（默认 48，随 Dynamic Type 可到 ~58，`:328,462-467`），首页默认字号下右上两钮比原来 48 的 More 缩小 4pt，且三钮在放大字号下尺寸不一致；另外 `PokiHead` 居中胶囊 `PokiMuse`（`HomeView.swift:259-270`）在 **320pt 宽**（iPad Slide Over）且 Dynamic Type 放大时，其可见胶囊右缘约 x≈220，而右侧控件组起点 = 320−16−(44+8+44)=208，可能发生约 10–12pt 视觉/触摸重叠（375pt 及以上无此问题）。建议评估将新按钮也改用 `sizes.button`（或统一全部 44），并在 320pt 宽/大字号下检查 `PokiHead` 与右侧组的间距（必要时缩小胶囊 padding 或调整布局）。
3. **P2-3 装饰性描边 overlay 参与命中测试**：`ChatView.swift:1799-1803` 在 Composer 容器外层加了无 `.allowsHitTesting(false)` 的 `RoundedRectangle().strokeBorder(...)` overlay。按 SwiftUI 命中规则，装饰 Shape 位于内容之上会接收其描边区域内的触摸，圆角外圈约 1–2pt 的点击可能不再落到原 `.onTapGesture`（`:1797`）上；影响极小但属于事件路径改动。建议在 overlay 内加 `.allowsHitTesting(false)`（并确认焦点描边出现时不影响 `composer.main` 等内部按钮）。
4. **P2-4 测试补强**：见 §3.E 具体 5 点。优先补：① 对 4 张卡片做“恰好 4 个按钮/两列 frame 对齐（同 y、左右两列）”几何断言，并增加 AX 字号下每行 1 张的断言；② 用可区分的 accessibilityIdentifier 或统计 `.isButton` 元素数量避免 Set 去重；③ 新增卡片 tap→`pick(idea.prompt)`、长按→菜单出现→Edit/Forget 的单元/UI 测试；④ 新增对 `resting` 消费者（HomeBackdrop/LiveBear）在 Low Power 下的行为断言；⑤ `PokiThemeTests` 增加 `cardShadow`、`surfaceGlass` RGB、别名/天空色断言，或直接解析 `tokens.css` 做单一事实来源比对。
5. **P2-5 死代码与过期注释**：`Marquee.swift` 仍整文件保留但全工程已无 `Marquee(` 实例化；`PillLook`（`HomeView.swift:903-908`）仅被 `Marquee.swift` 使用；`PerfSwitch.pillsStill` 已无引用（`Poki/App/PerfSwitch.swift`）。`DeviceStrain.swift:4-8` 仍写 The home page's suggestion rows ... all read it here，`Glass.swift:14-17` 仍称 the message field and the suggestion pills are glass，`HomeMotion` 头部注释仍描述 pills 顶部/底部两行（`HomeView.swift:13-14`）；本批后均与实现不符。建议后续清理批次移除（或标注 deprecated）并同步注释，避免调试开关/文档误导。
6. **P2-6 仅前 4 条建议可达（设计取舍，请产品确认）**：`prefix(4)`（`HomeView.swift:724`）后第 5 条起既不显示也无“查看全部”入口，用户只能通过 Forget 已显示项让后面的卡片递补，无法直接编辑/忘记被隐藏的习惯或默认示例。`README.md:59-64` 的改版意图是“固定 2×2、可预期、可直接点”，与实现一致；此处仅提示可见性/可管理性下降属于已知产品取舍，若要保留全部建议的管理入口，后续需在抽屉或设置提供列表。

## 5. 未覆盖与限制

- **未运行 Xcode 构建、Simulator 或真机**：本环境为 Windows + WSL（无 Xcode），且本机 Swift 6.4.3 与 iPhoneSimulator SDK 6.4.4 不匹配，`swiftc -typecheck` 未成功；仅有 5 个文件的 `swiftc -parse`（语法）通过与人工类型/符号核对。真实编译、SwiftUI 运行时布局、动态颜色解析、VoiceOver 实际朗读与无障碍树抓取需在 macOS/Simulator 验证。
- **P1-1 为静态几何推算**（未截图实测）；请在 iPhone SE 3 模拟器复核并附修复前后截图。`AGENTS.md` 要求的 UI 改动亮/暗前后截图未随本次工作区 diff 提供，本审计未能验证该交付项。
- **视觉验收未做**：Light/Dark 两套实际渲染、Release 编译、iPad Slide Over 320pt 下胶囊与右侧按钮是否真的重叠、`UIColor(Color)` 动态 provider 保留情况，均未运行验证。
- **未审计**：`design/`、`generated-images/`、`poki-app-test/` 三个未跟踪目录内容及其历史来源；未审计本批之外的既有文件；未实际执行 UI 测试与 `PokiThemeTests`。

## 6. 建议的合入前最小验证清单

1. 在 macOS/Xcode 27 + iOS 18/26/27 模拟器 `xcodegen generate` 后全量构建 `Poki` 与 `PokiTests`，实跑 `PokiThemeTests`、`DeviceStrainTests`、`HomeShortcutsTests`、`HomeGreetingTests`、`SensesSuggestionsTests`、`ChatTopBarSlimTests`、`ChatViewDensityTests`。
2. iPhone SE (3rd gen)（375×667）与 iPhone 16（或任一 390+ 宽）亮/暗 × 英文/中文 × 模式 Poki/Auto，检查首页模式说明、footer、2×2 卡片是否遮挡（P1-1）。
3. 首页点第 1–4 张卡片 → 草稿填入不自动发送；长按 0.4s → Edit/Forget 可达；键盘弹出 → 卡片隐藏且不可点；AX 字号 → 单列且可滚动；空建议 → 无占位残留。
4. 对话页：顶栏会话 / 设置 / 更多三入口均可达，菜单内新建/上下文/模式/视图/会话全部可用；旧 UI 测试 `home.quickActions`/`home.newChat`/`home.contextUsage` 选择器保持有效。
5. Composer：聚焦/失焦描边切换、深色/浅色可读、`composer.main` 等按钮点击无误触（关注 P2-3）。



