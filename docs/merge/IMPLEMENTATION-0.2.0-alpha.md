# pokimuse 0.2.0-alpha 优化实现与验证记录

- 基线：`df26a72`（0.1.0-alpha 最终提交）；分支 `pokimuse`。
- 构建：WSL Ubuntu 22.04 / simbox / x86sim；Release arm64 无签名；版本 `0.2.0`（build 1），channel alpha。
- 交付：`dist/PokiMuse-0.2.0-alpha.ipa`（81,453,132 B，SHA-256 `e6cb46576793666affc8f405ff8ec9e14abd66308d86c8cd5cd0fd57a45c6952`）、`dist/BUILD-INFO-0.2.0-alpha.json`（2026-12-20 启动/决策/Muse 入口/关于合并修复重建）。

## 逐项落地

| 项 | 实现 | 验证 |
| --- | --- | --- |
| 1 全汉化 | `AppLocalization` 默认简体中文（显式 `system`/其他语言仍尊重）；`Localizable.xcstrings` 新增 159 个 key（zh-Hans/zh-Hant）；`tools/l10n/check_zh.py` 可复跑审计 | 8 目录 3487 key、0 缺口；源码 22468 字面量/2304 调用点/0 未解析；退出码 0 |
| 2 更新通道 | `SigningViews` 删除最新版本/更新安装/Release Channel；`SelfSigner` 停用 `check_update`/update prepare，保留续签 `refresh`；`ChatView/HomeView` 移除 UpdatePill；`PokiApp` 更新深链/提示指向 `PokimuseUpdatesView` | 源码搜索无 `check_update`/update UI/`setChannel`；签名续签 18 项测试文件；构建通过 |
| 3 Muse Linux | 新增 `native/ish/**`（iSH 静态库、头文件、Alpine rootfs、RootfsPatch、许可）；新增 `Poki/Linux/**`；`MuseModeView` 改为 Linux 终端；新增 `MuseLinuxSandboxView`；`project-base.yml` 加资源、头路径、iSH cflags 与 force_load 链接；桥接头加入 ISH 头。2026-12-19：Muse 模式全屏打开并保留顶部返回，不再自动弹键盘 | IPA 含 `alpine-rootfs.zip`/`libvdso.so.elf`/`RootfsPatch.bundle`；二进制含 `ISHKernel` 符号与日志；`IPA_VERIFY_OK` |
| 4 Go 模型/端点 | `OpenCodeGoCatalog` 全量 38 解析/缓存，刷新将 30 chat 并入 `models.enabled.custom`，`decisionModels/embeddingModels/allModels/chatModels`；`OpenCodeGoRouting` 覆盖所有 recommended_api 并优先用 limit 值；`AccountDecisions` 为 decision 类型使用 Go System One 端点（固定 opencode.ai、拒重定向） | 真实接口 38 模型（30/5/3）与 context 值实测；`OpenCodeGoTests` 26 项（fixture 38、路由、重定向、刷新启停）；构建通过 |
| 5 四类独立 | `ModelUseGoStore` 独立保存 Voice/Senses Go 选择；`ModelUses` 各用途 current/pick 只读写自身存储；`SensesModel` 使用自己的 Go 选择；`ChatModel.send(spoken:)` 用 Voice 临时模型，`FastVoiceActions` 与 `VoiceModel` 读 Voice 选择；Decision 仍独立 QuickFixes | `ModelUseIndependenceTests` 6 项（四类互不改写、重读持久化、辅助决策回退）；构建通过；XCTest 未执行 |
| 6 上下文/辅助/底栏 | `OpenCodeGoRouting` 以 `limit.context` 配置 Model.contextWindow；`DecisionBudget` 按上下文窗口计算字符预算；`AuxiliaryDecider` 在超长/报错/低置信/低 margin 时调用 Chat 模型逐题合并；`QuickFixes.decider` 包装主决策器与 Chat 辅助；新增 `PokimuseTabBar`（聊天/感知/设置）并集成 RootView，键盘弹出隐藏，全屏层隐藏；输入框右侧 `ModeQuickSwitch` 切换三模式；底栏按布局流预留高度避免遮挡输入区 | `AuxiliaryDeciderTests` 6 项；`PokimuseTabBarTests` 5 项（3 Tab）；IPA 构建成功；底栏真机排版未验证 |

## 构建与产物

- 最终构建日志：`/home/simbox/projects/pokimuse-ios/build/pokimuse-xcodebuild.log`；`LM_SKIP_METADATA_EXTRACTION`=0，`BUILD SUCCEEDED`。
- App Intents：`Poki.app` 12 actions / 2 App Shortcuts（TalkHereIntent、SendTaskToPokiIntent）；Widget 9 actions / 0 App Shortcuts。
- `verify-ipa.sh`：`IPA_VERIFY_OK`、`signature=none`、arm64。
- 首次完整构建与包含语音独立链路修复的第二次增量构建均成功；最终产物为第二次构建。

## 未执行与如实说明

- 未在 iOS Simulator 或真机执行 XCTest；新增测试文件只做语法解析/随工程编译验证（测试 target 未运行）。
- iSH 真机运行（首次 rootfs 解压、JIT、终端输入/输出、重置）未验证；当前环境无可用真机。
- `AppLocalization` 默认中文已实现；新文案通过 String Catalog 补齐，切换英文/繁体时仍可工作。
- 2026-12-19 UI 修复重建已提交并推送至 GitHub 与 Gitee（用户后续要求默认推仓库）。

## 2026-12-19 UI 修复重建

- 底栏：`PokimuseTabBarInset` 改为 `VStack` 布局流为底栏预留高度；输入区/发送按钮不被遮挡；键盘弹出时底栏隐藏。
- 模式与沙箱：移除“模式”“沙箱”独立 Tab；`ModeQuickSwitch` 置于输入框右侧，复用 `ModeController.select` 持久化三种模式；Muse 沙箱改为 Muse 模式全屏打开。
- 沙箱键盘：`MuseLinuxSandboxView` 不再在 `boot()` 自动聚焦；新增状态栏 Done、键盘工具栏 Done、`scrollDismissesKeyboard(.interactively)`、点击终端收起、`onDisappear` 取消聚焦；顶部返回由 `MuseModeView.hideMuseForNow()` 提供。
- 首页右上角：`ChatTopBar` 右上角改为 `Menu`（`ellipsis`）：新对话（保留 `home.newChat` 菜单项标识）、模式子菜单、会话列表、设置；`home.quickActions` 为新触发器标识。
- 验证：`python tools/l10n/check_zh.py` 退出码 0（3487 keys、0 缺口、源码 0 未解析）；改动文件 `swiftc -parse` exit 0；WSL `xcodebuild` `BUILD SUCCEEDED=1`、`LM_SKIP=0`、`errors=0`；`IPA_VERIFY_OK`；IPA 81,411,863 B，SHA-256 `702cbca77f81804683e9565f2d858f3eb9bef4a88c5ee58b66fff7bd92ed5426`。
- 未验证：XCTest 未在模拟器/真机运行（本机无 iOS 模拟器）；三处交互未在真机实机走查。

## 2026-12-20 启动/决策回退/Muse 工具/关于合并

- **启动与模式入口**：`ModeController` 移除 `museHiddenByUser`/`showsMuse`/`hideMuseForNow`/`homeCaption`；`select(.muse)` 只持久化并激活 `.muse`；`PokiApp` 移除 Muse 全屏 overlay，新增 `openMuseTerminal` 环境动作与 `fullScreenCover(MuseModeView)`；`MuseModeView` 改为 `dismiss()`；`ModeQuickSwitch` 增加显式“Linux 终端”菜单项，`HomeModePicker` 在 Muse 模式显示“Muse 沙箱终端”按钮。
- **Muse 沙箱工具**：新增 `Poki/Modes/MuseSandboxTools.swift`（4 工具 schema、instructions、执行分发、参数校验、`shellQuote`、`sliceRead`、`applyEdit`）；`Harness.toolSpecs`/`taskInstructions` 增加 `includeMuseSandbox`/`museSandbox` 参数（默认关闭）；`ChatModel` 以注入的 `app.modes.active == .muse` 判定并传入 loop、direct 路径与 `performCall`，执行前按 `MuseSandboxTools.handles` 与模式门控；`PiLoop` 新增 `museSandbox` 并参与 loop 复用判断；文件工具走 `PokiFsRouter` 宿主机 API 并仅允许 `/var/poki/workspace`（拒绝 `..`、符号链接逃逸、二进制、非 UTF-8 与 >4MB），读取全量切片、写入 `.atomic`/FileHandle 追加；停止任务时取消 `LinuxSandbox` 会话，`LinuxSandbox.run` 响应 Task 取消；聊天工具与终端统一 `workspaceSession = "muse-mode"` 共享工作区；新增 `MuseSandboxToolsTests` 并覆盖工具名门控与越界路径拒绝。
- **决策回退**：`QuickFixes.makeDecider(in:)`/`combined(...)` 抽出可测逻辑；同 identity 也包 `AuxiliaryDecider`；选择过决策模型但 primary 不可构建时返回 `ChatOnlyDecider`；`AuxiliaryDecider` 增加 decisions 诊断日志；`AccountDecisions.chatDecision/ask` 透传 storage 并修正自定义/Go provider 的 key 解析；`ModelUseIndependenceTests` 追加 `DecisionFallbackTests`（回退、逐题替换、交还、同模型、不可用 chat-only）。
- **关于与更新合并**：`PokiDetailsView` 删除更新中心入口行与 `.pokimuseUpdates` 路由；`PokimuseUpdatesSections` 从 `PokimuseUpdatesView` 抽出并在 `AboutSettingsView` 嵌入（`showCurrentVersion: false`），关于页添加刷新按钮、`.refreshable`、首次加载 `.task` 与后台 `pauseDownloadIfNeeded`；`PokiApp` 更新深链改为 `DetailsRoute.about`。
- **验证**：`python tools/l10n/check_zh.py` 退出码 0（3487 keys、0 缺口、源码 0 未解析）；全部改动/新增 Swift 文件 `swiftc -parse` exit 0；WSL `xcodebuild` `BUILD SUCCEEDED=1`、`LM_SKIP=0`、`errors=0`（增量重建日志 661 行）；`IPA_VERIFY_OK`；IPA 81,453,132 B，SHA-256 `e6cb46576793666affc8f405ff8ec9e14abd66308d86c8cd5cd0fd57a45c6952`；`launcher=real`、`codex_voice=fallback`。
- **审计**：独立代码审计智能体复核见 `docs/merge/AUDIT-UI-FIX-2026-12-20.md`。
- **未验证**：XCTest 未在模拟器/真机运行；Muse 工具与决策回退真实网络/真机交互未实际走查。
