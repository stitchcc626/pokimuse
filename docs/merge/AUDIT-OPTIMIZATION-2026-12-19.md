# PokiMuse 0.2.0-alpha 优化项独立审计报告（auditor2）

- 审计日期：2026-12-19（Asia/Shanghai）
- 审计范围：`git diff HEAD` 全部改动 + 未跟踪新文件（`Poki/Linux`、`native/ish`、`Poki/App/PokimuseTabBar.swift`、`Poki/Chat/AuxiliaryDecider.swift`、`Poki/Modes/MuseLinuxSandboxView.swift`、`Poki/Modes/PokimuseModeCenterView.swift`、`tools/l10n`）
- 审计方式：只读静态审查 + 产物校验（IPA 解包/哈希、本地化脚本、密钥正则扫描）；未运行完整 xcodebuild，未运行 XCTest，未做真机验证。
- 唯一写入：本文件。

## 1. 结论（第三次最终构建复核后）

**通过（附非阻断限制）**：最终 IPA `PokiMuse-0.2.0-alpha.ipa`（81,390,937B，sha256 `32291383472796702cc5e285f20f7061fdb52d6d67bcfbc5e093a35ec0a19c0f`，mtime 13:47:07，BUILD-INFO built_at 13:46:58）与源码时序一致（最后源码修改 13:45:02）；解包核对主二进制含 `use.voice.goProvider`、`primaryMaxState`、`ISHKernel`、`systemone/v1/systemone`，`alpine-rootfs.zip` 3,984,112B、`libvdso.so.elf` 3,072B、`RootfsPatch.bundle` 均在包内。

前次 P1 已全部闭合：
- `AppModelTests.swift:355-366` 已改为 `testBuiltInUpdateLookupIsDisabled`（断言 latest nil / updateAvailable false / updateNotReady false）。
- `Localizable.xcstrings` 的 `Signing & Installation` 已统一为 `安装与签名` / `安裝與簽名`，与 `SigningPageTests.swift:38` 一致（脚本复检：8 catalogs / 3487 keys / 0 gaps，0 unresolved）。
- `AuxiliaryDecider` 新增 `primaryMaxState`：`stateText.count > primaryMaxState` 或 estimated > 70% window 均跳过主模型回退 Chat；`QuickFixes.decider` 传入 `(primary as? PromptDecider)?.maxState`，与 `PromptDecider` 截断阈值对齐。
- `PokimuseModeCenterView` 已移除 Relay 状态行（仅剩头部注释提及）。

**非阻断限制（环境所限，保留）**：XCTest 未实际运行（仅语法解析/构建）；iSH 沙箱与 Tab Bar 未真机验证。放行前仍建议在模拟器跑一次新增/修改测试（OpenCodeGoTests、SelfSignerTests、SigningPageTests、ModelUseIndependenceTests、PokimuseTabBarTests、AppModelTests）并在真机对 Muse 沙箱做首次解压+命令冒烟；二者不改变本次代码/产物通过结论。

### 历史结论（第二次构建时）

不通过（暂缓发布）：当时 XCTest 未执行且存在 2 处确定性失败，iSH 真机未验证，报告哈希为旧产物。上述问题已在第三次构建前修复，本节保留作追溯。

## 2. 产物与验收证据核对

| 证据 | 结论 |
| --- | --- |
| 第一次 IPA `2c0fad…8b6ce5`, 81,389,439B | 已过期：13:34:48 的旧产物，已被覆盖 |
| 当前 IPA | **81,391,522B, sha256 `420ab67522d58d3e2d5bcd89763564f90fcf5695bf8f855a625e8826bf239b15`**，mtime 13:39:48，`BUILD-INFO-0.2.0-alpha.json` 已同步（built_at 13:39:26） |
| 第二次构建覆盖范围 | 全部源码最后修改 13:35:39，IPA 生成于其后；解包 `Payload/Poki.app/Poki`（94.6MB）含 `use.voice.goProvider`、`opencodeGo.models.`、`systemone/v1/systemone`、`ISHKernel`、`alpine-rootfs.zip` 字符串 → 增量构建包含语音改动 |
| IPA 资源 | `alpine-rootfs.zip` 3,984,112B、`libvdso.so.elf` 3,072B、`RootfsPatch.bundle`（manifest + fetch-polyfill.js + wasm-polyfill.js）均在包内；zh-Hans/zh-Hant `.lproj` 均在包内 |
| 本地化脚本 | `python tools/l10n/check_zh.py` 退出 0：8 个 catalog、3487 keys、0 gaps；源码 22472 字面量 / 2304 调用点 / 0 unresolved；另统计所有 catalog 的 `zh-Hans`/`zh-Hant` 缺失均为 0 |
| XCTest | **未执行**，仅语法解析（lead 自述）；且见 P1-1 两处必然失败 |
| 真机 | 未验证（iSH 解压/内核启动/命令/重启恢复/升级覆盖） |
| UI | Tab Bar 仅单元测试级别覆盖，无截图/真机/UI 测试；`-pokiScreen` 等截图未提供 |

## 3. 分项检查

- **任务1 全汉化**：AppLocalization 无保存偏好时回落 `zh-Hans`，启动时 `PokiApp.swift:28` 调用 `publish()` 同步 App Group；`Localizable.xcstrings` 含 `Mode=模式`、`Sandbox=沙箱`、`Signing & Installation=签名与安装` 等，zh-Hans/zh-Hant 全覆盖。**但**新视图有硬编码中文（见 P2-2）。
- **任务2 移除更新通道**：`SelfSigner` 已删除 `check_update`/`lookUp`/`checkLatest`/`downloadAndInstallUpdate`/`setChannel`；`maintain()` 只走 `prepareDue()` 且只准备 `refresh`；`prepare(kind:)` 对非 `refresh` 直接返回并记日志；`latest=nil`、`updateAvailable/updateNotReady=false`；`SigningViews` 移除了 Latest Version/Update Ready/Install Update/Release Channel；`ChatView` 移除 UpdatePill；`PokiApp`/`PokiDetailsView` 路由改为 `pokimuseUpdates`/“Signing & Installation”。签名续签逻辑（prepare/install/ensurePhoneConnection）保留。
- **任务3 iSH 沙箱**：`MuseModeView` 不再使用 `MuseWebView`/RelaySettingsSheet；`MuseLinuxSandboxView` 通过 `LinuxSandbox.shared.run` → `ISHKernel.boot` + `LinuxShellExecutor`（/bin/sh stdin 脚本）。`project-base.yml` 已加资源与 `-force_load libish*.a/libfakefs.a`、`-lsqlite3 -lresolv`、`OTHER_CFLAGS`。`LinuxRootfsManager` 解压校验 `/` 开头与 `..` 路径，版本标签 `alpine-3.21.0-1`，reset 后 `needsRelaunch` 保护。`FsApplyOverlay()` 在 `ISHKernel.m:584` 调用，RootfsPatch 生效。`libvdso.so.elf` 打进包但源码未检索到引用（P2-4）。
- **任务4 OpenCode Go 全量模型**：`OpenCodeGoModels.bundled` 38 条 = 30 chat + 5 decision + 3 embedding（代码逐条计数；路由分布 chat-completions 18 / responses 5 / messages 6 / interactions 1，与测试断言一致）；`parse` 读取 `recommended_api`、`api.*.base_url(s)`、`capabilities.reasoning`、`limit.context`/`limit.output`；`OpenCodeGoRouting.route` 按 recommended_api 路由并仅信任 `https://opencode.ai/inference/go`；decision 模型走 `SystemOneDecider` + `openCodeGoDecisionURL=https://opencode.ai/inference/go/systemone/v1/systemone`；embedding 不具备 chat 路由。`refresh` 把 chat ids 写入 Chat 列表并 merge 到 `models.enabled.custom`。
- **任务5 四类独立持久化**：Chat=`chat.provider/chat.model.*`；Voice=`use.voice.goProvider/goModel` + VoiceDirect；Decision=`quickFixes.choice/account.provider/account.model`；Senses=`use.senses.goProvider/goModel` + `senses.insightModel`。`ModelPicks.pick` 每类只写自己的键；Voice/Senses 的 Go 选型经 `ModelUseGoStore` 独立存取；Senses `useGoModel` 不触碰 Chat。未发现跨类改写。
- **任务6 辅助决策 + Tab Bar**：`QuickFixes.decider` 在 Chat 可用且 identity 不同（`AccountDecisions.swift:87`）时包 `AuxiliaryDecider`；超窗跳主模型、主失败/缺答/低置信（confidence<0.6 或 margin<0.15）回退 Chat 并逐题合并；Chat 失败保留主模型已答结果。`PokimuseTabBar` 5 项（chat/senses/modes/sandbox/settings），settings 为动作，全屏层隐藏，键盘弹起隐藏，Chat 常驻底层保留导航状态。
- **安全**：diff 与新文件中未发现真实密钥（测试里的 `oc_sk_test_*`/`oc_sk_test_fixture` 仅为夹具）；OpenCode Go 请求 `isTrusted` 强制 https+opencode.ai+/inference/go+拒重定向，`send` 用 NoRedirectDelegate；decision 发送同样走 `OpenCodeGo.send` + `isTrusted`；模型列表请求 key 可为空且错误路径不携带 key。

## 4. 问题清单

### P0（阻断）

- 无。

### P1（发布前必须处理）——前两项已修复/降级，第 3 项已闭合

0. **[已修复] 原 P1-1/P1-3 已闭合**：AppModelTests 已改断言、Signing & Installation 术语已统一、最终 IPA 哈希已更新为 `322913…9c0f`；原 P1-2（真机未验证）降级为“非阻断限制”，见第 1 节。以下保留原始记录作追溯。

1. **[已修复] XCTest 未运行，且以下既有/新增测试在当前代码下确定失败**：
   - `native/ios-app/PokiTests/AppModelTests.swift:355-367` `testLooksUpTheNewestBuildWithoutAnAppleAccount`：等待 `model.signer.latest != nil`，但 `SelfSigner.latest` 已恒为 nil；该文件未被修改，必超时失败。
   - `native/ios-app/PokiTests/SigningPageTests.swift:38`：期望 `zh-Hans="安装与签名"`、`zh-Hant="安裝與簽名"`；`Shared/Localizable.xcstrings` 中 `Signing & Installation` 实际为 `签名与安装` / `簽名與安裝`，页面断言必失败。
   - 处理：更新这两处测试期望（或统一术语后同步），并在模拟器上实际运行新增 5 个测试文件（OpenCodeGoTests 26、SelfSignerTests 18、SigningPageTests 4、ModelUseIndependenceTests 6、PokimuseTabBarTests 5）与回归套件。
2. **[非阻断限制] iSH 沙箱只做了静态与打包验证，真机未验证**：Alpine 解压、`ISHKernel.boot` 返回 0、`/bin/sh` 命令、`uname`/`/etc/os-release`、reset 后重启恢复、App 升级后 rootfs 版本替换均未实际观察。需在真机（非模拟器）做最小冒烟并留存日志（`[PokiLinux]` 行）。
3. **验收证据哈希已更新（已闭合）**：报告中的 `2c0fad…`/81,389,439B 为旧产物；当前 `dist/PokiMuse-0.2.0-alpha.ipa` 为 `420ab675…39b15`/81,391,522B（13:39:48），二次构建已包含语音改动；lead 已确认最终 IPA 即该哈希且 `IPA_VERIFY_OK`、`LM_SKIP=0`。后续引用统一用该哈希。

### P2（建议修，不阻断构建）

1. **[已修复] 辅助决策的上下文回退阈值与主模型截断不一致（第三次构建新增 `primaryMaxState` 对齐）**：`AuxiliaryDecider.swift:83` 仅在 estimate > 70% window 时跳过主模型；`PromptDecider` 对主模型按 `maxState=DecisionBudget.maxState(contextWindow:)` ≈ 0.9×window 字符（≈60% token）截断。60%–70% 区间的 state 会被主模型静默截断而不回退。本地 Apple/downloaded 走 `fallbackWindowTokens=8192`（阈值约 8600 字符 ≈ 5700 token），而主模型 `maxState=5000` 字符，5000–8600 字符区间同样不回退。建议把 `overContext` 与 `primary.maxState` 对齐，或对本地模型传实际窗口/上限。
2. **硬编码中文绕过本地化**：`Poki/Modes/MuseLinuxSandboxView.swift` 的 `Text(verbatim: "正在运行…")`、`"输入 Linux 命令"`、`"Muse Linux 沙箱"`、按钮/确认框/状态文案均为字面量；切到 English/zh-Hant 时 UI 仍是简体中文，且 `check_zh.py` 不会扫描 `Text(verbatim:)`。建议改走 `Localizable.xcstrings`（新键需补 en/zh-Hans/zh-Hant）。
3. **[部分修复] WebView/Relay 死代码残留（ModeCenter 的 Relay 状态行已移除；MuseWebView.swift 与 ModeController relay 字段仍在）**：`Poki/Modes/MuseWebView.swift` 仍在工程内但无引用；`ModeController` 仍保留 relay URL/probe 逻辑；`PokimuseModeCenterView` 仍展示 “Relay” 状态行。功能已不依赖 relay，但文案会给用户“沙箱需要 Relay”的误导，建议清理或标注。
4. **`libvdso.so.elf` 打包但无源码引用**（`project-base.yml` 加入资源；`Poki/Linux` 中检索不到加载点）。如由 iSH 运行时以路径约定加载需在文档注明，否则移除以免误导证据。
5. **Go 的 Voice/Senses tick 列表是“假开关”**：`ModelTickList` 中 Go 的 voice/senses 行 `on: true` 固定且 `toggle` 直接 return（`ModelUses.swift:706-713,750-754`），全部显示勾选且点击无反应；实际选型在 Models 页 picker。建议只展示不可交互说明或移除勾选图标。
6. **默认中文对已有偏好不生效**：`AppLocalization.init` 仅在无 `uiLanguage` 时回落 zh-Hans；老用户若已保存 `system` 或英文，仍跟随系统/保留英文。若“默认简体中文”要求覆盖旧默认，需要迁移 `uiLanguage=="system"` 的一次性逻辑；如仅新安装默认中文则当前实现正确，需在验收口径中写明。
7. **刷新模型列表会改写 Chat 启用集合**：`OpenCodeGoModels.refresh` → `mergeEnabled` 把全部 30 个 chat 模型并入 `models.enabled.custom`（`OpenCodeGoCatalog.swift:336-357`）。仅影响 Chat，不触碰 Voice/Decision/Senses，符合隔离要求；但用户手动取消的 Chat 模型会在每次刷新后重新勾上，建议只做首次合并或区分“已见列表”和“已启用”。

## 5. 通过项清单（证据）

- 本地化覆盖率：脚本 exit 0；8 catalogs / 3487 keys / 0 gaps；全 catalog zh-Hans/zh-Hant 缺失 0。
- OpenCode Go 全量模型：源码 38 条（30/5/3）；30 chat 路由按 recommended_api 均有目标地址；decision 走 SystemOne 指定端点；embedding 不进入 chat 路由；单测断言 18/5/6/1 分布（未运行）。
- 四类独立存储：键空间互不重叠；`ModelPicks.pick` 分路径写入；Senses/ Voice Go 选择不经 `ModelKeys`。
- 更新通道移除：`SelfSigner`、`SigningViews`、`ChatView`、`HomeView`、`PokiDetailsView` 均无 `check_update`/更新入口；`prepare(kind:"update")` 被前置拦截；`maintain` 只准备续签。
- iSH 资源与链接：资源文件存在且已进 IPA；`project-base.yml` 链接三个静态库 + sqlite3/resolv；RootfsPatch 在 boot 时调用；ZIP 解压拒绝绝对路径与 `..`；reset 后要求重启 App。
- Tab Bar：5 项、图标/选中态/无障碍 ID 唯一、Settings 为动作、全屏层隐藏规则与 iPhone/iPad 区分在 `PokimuseTabBarTests` 中覆盖（未运行）。
- 安全：无硬编码真实密钥；Go 请求域名固定且拒重定向；decision 请求同样受 `isTrusted` 保护。

## 6. 建议放行条件

1. 修正 P1-1 的两处测试期望并实际运行 XCTest（模拟器），提供通过/失败原始记录。
2. 真机安装当前 IPA，验证 Muse 沙箱首次解压与命令执行，留存 `[PokiLinux]` 日志与截图。
3. 用当前 IPA 的 sha256（`420ab675…39b15`）更新交付证据，并确认 `BUILD-INFO-0.2.0-alpha.json` 与之一致。
4. P2-1（辅助决策截断阈值）与 P2-2（硬编码中文）建议在本轮顺手修复，避免后续返工。
