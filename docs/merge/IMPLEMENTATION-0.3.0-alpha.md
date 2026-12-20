# pokimuse 0.3.0-alpha 实现、根因与验证记录

- 基线：0.2.4-alpha（`164c7bc`）；分支 `pokimuse`；版本 `0.3.0-alpha`（build 6）。
- 交付：`dist/PokiMuse-0.3.0-alpha.ipa`（81924009 B，SHA-256 `b217bc60d0ee5b5b727d42d4312f26e5c877f943d55a0ef6b45f3b5e7a51a2a7`）、`dist/BUILD-INFO-0.3.0-alpha.json`。
- 多智能体：lead 负责 UI 密度/浮层/用量条/图标/集成与发布；`muse-chain` 负责 Muse 执行链分组与状态条；`sandbox-skills` 负责沙盒全权限与技能/插件自建安装；`files-tab` 负责会话文件管理 Tab；`auditor` 独立代码/项目审计（`docs/merge/AUDIT-0.3.0-UI-SANDBOX-2026-12-20.md`）。

## 1. 顶部浮层避让与视图密度

- **根因**：`ChatTopBar`（会话列表按钮、助手头像/Poki 下拉、快捷菜单）经 `.topBar` 浮在滚动正文之上；iOS 26 的 `safeAreaBar(.top)` 让正文从栏下穿过，首行被遮挡；`ChatTranscript` 顶部只有 12pt。
- **改动**：`ChatView` 增加 `isScrolling` 状态，通过 `ChatTranscript.onScrollingChange` 接收 `onScrollPhaseChange`（`phase != .idle` 为滚动中）；滚动时 `ChatTopBar` 透明度 0、不可点击、无障碍隐藏，停稳后 0.18s 淡入；`ChatTranscript` 新增 `topContentInset`，iOS 26 为 96pt（56 头像 + 24 名称胶囊 + 间距/内边距），旧系统保持 12pt；`onDisappear` 复位。历史会话页复用 `ChatTranscript` 使用默认值不受影响。
- **视图开关**：新增 `Chat/ChatViewDensity.swift`（`poki.chat.viewDensity`，`detailed` 默认 / `compact`），快捷操作菜单新增「视图」二级菜单（详细视图 / 精简视图）。
- **用量条**：`ContextUsageStrip` 在详细视图保持完整卡片；精简视图只留细进度条 + 小图标，用量 ≥ 60% 自动展开提示，点击可手动展开；`ContextUsageVisibility` 为纯逻辑可单测。
- **测试**：`PokiTests/ChatViewDensityTests.swift`（默认值、key、可见性阈值 0.59/0.60、手动展开）。

## 2. Muse 执行链路分组折叠

- **根因**：`MuseSandboxStatusBar` 内嵌紧凑时间线把每个 thinking 段、每个工具调用各画成一行圆角卡片，一轮 5~6 行；空闲时状态胶囊常驻。
- **改动**：`MuseSandboxTimelineItem` 新增 `turnToken`（同一轮 thinking 与 command 共享，`startThinking` 开新轮）；新增 `MuseSandboxExecutionChain.swift`（分组器、标题「深度思考 N · 工具 M」、单行摘要、成功/失败/运行状态、按 `sessionID|turnToken` 的 UserDefaults 展开记忆）与 `MuseSandboxExecutionChainView.swift`（分组行 ▸、展开后单行明细再点开完整等宽可选中文本、「全部展开 / 全部收起」）。
- **状态条**：`MuseSandboxStatusBar(activityTitle:sessionID:)` 空闲收成一行细条，点击展开完整卡片（就绪状态、workspace、终端按钮、收起按钮）；运行中保持完整状态；精简视图空闲时不显示历史链面板；全屏终端 `MuseLinuxSandboxView` 改用 full 分组链。
- **测试**：新增 `MuseSandboxExecutionChainTests.swift`；更新 `MuseSandboxTimelineTests`、`MuseSandboxStatusBarTests`、`MuseSandboxRuntimeTests`、`PokiUITests/MuseSandboxLiveUITests`（空闲首次点击展开，再次点击/终端按钮打开终端）。

## 3. 沙盒全权限与技能/插件自建安装

- **工具**：`MuseSandboxTools` 基础工具从 4 个扩到 10 个：`shell_execute/file_read/file_write/file_edit` + `skill_install/skill_list/skill_remove/plugin_install/plugin_list/plugin_enable`；elevated 再叠加 `host_exec/system_processes/system_tools/system_daemon` = 14 个。
- **技能**：新增 `Chat/Harness/PromptSkills.swift`，解析 SKILL.md（YAML front matter）或 JSON 指令技能，写入 App 的 `SkillStore`；`Skill` 增加向后兼容的可选字段 `kind`、`body`、`origin`（`isInstructionSkill`）。`Harness.taskInstructions` 与 `museSandboxInstructions` 通过 `PromptSkillLibrary.section` 把已安装指令技能与 `PluginCenter.shared.activeSkills` 以 low-priority `<skill_instructions priority="low">` 注入 Muse 与 Poki 提示词（总预算 24,000 字符、标签中和、不覆盖系统指令）。
- **插件**：新增 `Plugins/PluginMuseInstall.swift`，经现有 `PluginCenter.importData` / `PluginPackageReader` 校验安装（JSON/ZIP，4MB 上限、默认停用），`plugin_install enable:true` 或 `plugin_enable` 显式启用；安装后同一 `PluginCenter` 目录，在 App 的 Plugins 页面可见并在会话中生效。
- **沙盒全权限**：Muse 文件工具改为 `fileRoute` 分流——host bucket（`/var/poki/workspace|app|files|shared`，elevated 加 `system`）走宿主映射，其余任意绝对 guest 路径经 guest shell 读写（`..` 拒绝、NUL 拒绝、符号链接根外拒绝、basic 下 `/var/poki/system` 拒绝）；`LinuxSandbox.run` 新增 `outputLimit`（guest 文本读取放宽到 4MB）；Muse 指令声明完整 Alpine 能力（guest root、apk add、DNS/下载、后台进程）。并发上限、fork 内存 guard 等已在此前版本放开，本次审计确认未再新增限制。
- **测试**：`SkillPluginInstallTests.swift`（parser、安装/更新/持久化/删除、锁定与录制型冲突、prompt section 限制、插件默认停用→启用、非法 manifest 不改目录）；同步更新 `MuseSandboxToolsTests`（10/14 工具）、`DevicePrivilegeTests`、`MuseConnectorIsolationTests`、`SandboxCapabilityAccessTests`。

## 4. 会话文件管理 Tab

- **Tab**：`PokimuseTab` 增 `files`，顺序 聊天 / 文件 / 感知 / 设置；`PokiApp.secondaryTab` 渲染 `SessionFilesView`；chat 继续常驻挂载。
- **索引**：新增 `Sandbox/SessionFileRegistry.swift`：索引持久化 `Application Support/PokiMuse/SessionFiles/index.json`（原子写、容错加载、NSLock）；敏感名/扩展/目录过滤与 `AppFileStore.isSafeEntryName` 一致；符号链接拒绝；路径规范化 + 双向根包含校验；`.muse` 根只含 `LinuxSessions/<session>/workspace`（legacy `LinuxRootfs/data/var/poki/workspace` 属 fakefs 宿主存储，不列入可索引/可删除根，避免绕过 `LinuxFakefsMetadata`）；`.poki/.attachment` 限 Documents 与 `PokiMuse/Files`。
- **按会话归属**：`ChatModel` 在 Muse `file_write/file_edit/shell_execute` 调用前后台取 `museWorkspaceSnapshot()`，之后后台调用 `recordMuseWorkspaceChanges(sessionID:since:)`：只登记新增/大小或修改时间变化的文件，并在同一临界区内移除同一 path 在其它会话的条目（单路径唯一归属）。未登记的历史/终端文件由 `discover` 按会话时间窗归属，超出归「未归属」。
- **页面**：`SessionFilesView` 按会话分节（会话标题/时间/来源标签），搜索、预览（`FilePreviewSheet`）、分享、删除确认、空态；主线程刷新（通知 `record` 在主线程投递、视图 `receive(on: .main)`）。
- **测试**：`SessionFilesTests.swift` 16+1 项纯逻辑测试；新增双会话回归 `testWorkspaceChangesDiffAttributesOnlyChangedFilesAndKeepsSingleOwner`；`PokimuseTabBarTests` 更新为 4 Tab 顺序。

## 5. 应用图标替换

- 源图：用户提供的图（白底、蓝色渐变圆角菱形、浅蓝圆角方框）保存为 `tools/pokimuse-build/pokimuse-icon-1024.png`（1024×1024 RGB，SHA-256 `d4ef8aad0ee9631b99d557ef305a6fcfcb3d638a099a2886986b3966c8c1c2d7`）。
- `make-assets-linux.py` 删除旧 PM 渐变绘制逻辑，改为读取源图居中裁剪/缩放 1024，生成 `Poki/Assets.xcassets/AppIcon.appiconset/icon-1024.png`、`PokiIcon.imageset/icon@3x.png`（192）、`PokiWidgets/.../AppIcon.appiconset/icon-1024.png`；`make-assets-fallback.py` 直接复制源图。
- `build-ipa.sh` 改为每次构建都重新生成资源（不再仅在图标缺失时），并打印源图与生成图标 SHA-256，避免旧生成物掩盖新源图。资源集位于被 `.gitignore` 忽略的生成目录，由构建脚本重建。
- **构建链图标修复（新发现）**：核对历史 IPA（0.1.0–0.2.4）时发现 `AppIcon60x60@2x.png`/`AppIcon76x76@2x~ipad.png` 均为 550B/792B 的纯白占位图——x86sim 的 `actool` 不会把单张 1024 universal + platform: ios 图标渲染进松散 AppIcon PNG（直接运行 actool 复现）；改成经典 iPhone/iPad/ios-marketing 分尺寸 `AppIcon.appiconset`（15 个 PNG：`Icon-<size>@<scale>.png` + `Icon-1024.png`，Contents.json 18 条）后，actool 产出 8,051B/11,508B 的真实图标。`make-assets-linux.py` 由源图生成该经典集合，同时写入仓库内 `tools/pokimuse-build/appicon/` 供无 Pillow 的 `make-assets-fallback.py` 复制；构建 README 已同步说明。

## 6. 独立审计与修复

- 审计报告：`docs/merge/AUDIT-0.3.0-UI-SANDBOX-2026-12-20.md`（首轮 P0=1、P1=3、P2=12；复核 P0=0、P1=1（新增 P1-4）、P2 若干）。
- 已修复：P0-1 `PluginMuseInstall.describe` 调用改 `await MainActor.run`；P1-1 通知切主线程 + 视图 `receive(on: .main)`；P1-2 快照 diff + 单路径唯一归属 + 回归测试；P1-3 移除 legacy rootfs 可删除根；P1-4 快照改 `Task.detached` 后台执行；P2-13 合并登记临界区；P2-3 新增文案本地化（执行链/时间线无输出、用量条无障碍、删除确认标题）；P2-4 3 处 User-Agent 更新为 0.3.0-alpha、工具描述与自动模式提示更新、Harness 死代码清理、构建 README 与 BRANDING 更新；P2-5 构建脚本每次重建图标资源；P2-9 测试文案更新、回归测试补充、UI 测试补末尾换行。
- 保留 P2（未在本轮处理，记录为已知限制）：P2-1 执行链展开记忆无清理/每次重读 UserDefaults；P2-2 全屏终端 sessionID 仍为 `muse-mode`；P2-6 Files 页同步 discover 性能；P2-7 guest 4MB 写入 base64 走 argv；P2-8 prompt 技能数量与 trim；P2-10 front matter 边界/插件启用半状态提示；P2-11 附件来源未接入与终端产出依赖时间窗发现；P2-12 跨模式技能/插件提示注入的说明与预算。

## 7. 构建、发布与验证

- 构建：WSL Ubuntu-22.04 simbox/x86sim，`POKIMUSE_VERSION=0.3.0-alpha POKIMUSE_CHANNEL=alpha POKIMUSE_BUILD_NUMBER=6 bash tools/pokimuse-build/build-ipa.sh`；`BUILD SUCCEEDED`、`LM_SKIP_METADATA_EXTRACTION=0`、`IPA_VERIFY_OK`。
- 交付：`81924009` 字节，SHA-256 `b217bc60d0ee5b5b727d42d4312f26e5c877f943d55a0ef6b45f3b5e7a51a2a7`；`BUILD-INFO-0.3.0-alpha.json`（0.3.0-alpha / build 6）。
- Release：GitHub 与 Gitee `v0.3.0-alpha`（prerelease），资产 IPA + `BUILD-INFO.json`。
- 发布核验：GitHub Release id 489589762（prerelease，资产 `PokiMuse-0.3.0-alpha.ipa` 81,924,009 B + `BUILD-INFO.json` 528 B）；Gitee Release id 1481823（prerelease，同名资产）；两端 IPA 下载 HEAD 200 且 Content-Length=81,924,009；分支 `pokimuse` 与标签 `v0.3.0-alpha` 已推送两端（标签指向发布提交 `6aeac59`，文档收尾提交在其后）。
- 独立审计终审（报告第 7 节）：P0 = 0、P1 = 0，静态审计“可发布（附未验证项）”。
- IPA 校验：包内 464 条目；`Payload/Poki.app/Info.plist` 版本 0.3.0-alpha / build 6 / `io.github.stitchcc626.pokimuse` / 最低 iOS 18.0；含 `PokiWidgets.appex`、App/Widget `Metadata.appintents`、`alpine-rootfs.zip`；`AppIcon60x60@2x.png`（7,611B）与 `AppIcon76x76@2x~ipad.png`（10,884B）为真实图标，与源图缩放逐像素平均差 0.0（修复了此前 IPA 中 AppIcon 为纯白占位的问题）。
- 已执行：`python tools/l10n/check_zh.py`（8 catalogs / 3459 keys / 0 缺口 / 0 未解析 key）；33+ 个改动/新增 Swift 文件 `swiftc -parse` 0 失败；WSL `xcodebuild` 成功；IPA 校验；`verify-updates-live.swift` / `verify-updates-model-live.swift` 线上更新验证（见发布记录）。
- 未执行/未验证：iOS Simulator/真机上的 XCTest 与 PokiUITests（本机无模拟器/真机）；真机 UI 交互（顶部浮层滚动隐藏、执行链展开、文件页预览/分享/删除、图标显示）；G6 的「正文可视高度提升 30%~50%」未实测；iSH guest 全权限（apk add、后台进程、任意 guest 路径文件读写）未实机运行；首轮审计的 P2 体验/性能项未复测。

## 8. 验收对照（任务卡 G1–G12 / A1–A6）

| 项 | 状态 | 证据 |
| --- | --- | --- |
| G1 顶部浮层避让 | 已实现，待真机 | ChatView isScrolling + topContentInset 96/12；ChatTopBar 隐藏/淡入 |
| G2 执行链路分组折叠 | 已实现（静态+单测） | MuseSandboxExecutionChain*.swift；按会话记忆；全部展开/收起 |
| G3 用量条按需展开 | 已实现（单测） | ContextUsageVisibility 60% 阈值；ChatViewDensityTests |
| G4 沙箱卡仅执行中显示 | 已实现 | MuseSandboxStatusBar 空闲细条/展开/折叠；UI 测试更新 |
| G5 视图开关 | 已实现 | ChatViewDensity + ChatTopBar「视图」菜单 |
| G6 密度指标 | 结构实现，未实测 | 5~6 行→每组 1 行；30%~50% 可视高度未测量 |
| G7 沙盒全权限 + 技能/插件 | 已实现，未实机 | 10/14 工具、PromptSkills、PluginMuseInstall、Harness 注入 |
| G8 会话文件 Tab | 已实现（单测） | 4 Tab、SessionFileRegistry/View、快照 diff、单归属 |
| G9 多智能体 + 审计 | 已完成 | 并发子代理 + 独立 auditor 首轮/复核报告 |
| G10 收尾 0.3.0-alpha / build 6 | 进行中 | 版本三处一致；IPA、推送、Release 与文档见本节 |
| G11 自建/安装技能插件可用 | 已实现（静态） | skill_install/plugin_install → App 存储 → Harness 注入 |
| G12 图标替换 | 已完成 | 源图 1024 PNG、生成器改写、App/Widget/PokiIcon 一致 |
| A6 IPA 图标一致 | 已验证 | IPA 内 AppIcon60x60@2x.png / AppIcon76x76@2x~ipad.png 与源图缩放平均差 0.0 |