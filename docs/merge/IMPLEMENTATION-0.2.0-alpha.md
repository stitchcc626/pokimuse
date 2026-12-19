# pokimuse 0.2.0-alpha 优化实现与验证记录

- 基线：`df26a72`（0.1.0-alpha 最终提交）；分支 `pokimuse`。
- 构建：WSL Ubuntu 22.04 / simbox / x86sim；Release arm64 无签名；版本 `0.2.0`（build 1），channel alpha。
- 交付：`dist/PokiMuse-0.2.0-alpha.ipa`（81,390,937 B，SHA-256 `32291383472796702cc5e285f20f7061fdb52d6d67bcfbc5e093a35ec0a19c0f`）、`dist/BUILD-INFO-0.2.0-alpha.json`。

## 逐项落地

| 项 | 实现 | 验证 |
| --- | --- | --- |
| 1 全汉化 | `AppLocalization` 默认简体中文（显式 `system`/其他语言仍尊重）；`Localizable.xcstrings` 新增 159 个 key（zh-Hans/zh-Hant）；`tools/l10n/check_zh.py` 可复跑审计 | 8 目录 3487 key、0 缺口；源码 22468 字面量/2304 调用点/0 未解析；退出码 0 |
| 2 更新通道 | `SigningViews` 删除最新版本/更新安装/Release Channel；`SelfSigner` 停用 `check_update`/update prepare，保留续签 `refresh`；`ChatView/HomeView` 移除 UpdatePill；`PokiApp` 更新深链/提示指向 `PokimuseUpdatesView` | 源码搜索无 `check_update`/update UI/`setChannel`；签名续签 18 项测试文件；构建通过 |
| 3 Muse Linux | 新增 `native/ish/**`（iSH 静态库、头文件、Alpine rootfs、RootfsPatch、许可）；新增 `Poki/Linux/**`；`MuseModeView` 改为 Linux 终端；新增 `MuseLinuxSandboxView`；`project-base.yml` 加资源、头路径、iSH cflags 与 force_load 链接；桥接头加入 ISH 头 | IPA 含 `alpine-rootfs.zip`/`libvdso.so.elf`/`RootfsPatch.bundle`；二进制含 `ISHKernel` 符号与日志；`IPA_VERIFY_OK` |
| 4 Go 模型/端点 | `OpenCodeGoCatalog` 全量 38 解析/缓存，刷新将 30 chat 并入 `models.enabled.custom`，`decisionModels/embeddingModels/allModels/chatModels`；`OpenCodeGoRouting` 覆盖所有 recommended_api 并优先用 limit 值；`AccountDecisions` 为 decision 类型使用 Go System One 端点（固定 opencode.ai、拒重定向） | 真实接口 38 模型（30/5/3）与 context 值实测；`OpenCodeGoTests` 26 项（fixture 38、路由、重定向、刷新启停）；构建通过 |
| 5 四类独立 | `ModelUseGoStore` 独立保存 Voice/Senses Go 选择；`ModelUses` 各用途 current/pick 只读写自身存储；`SensesModel` 使用自己的 Go 选择；`ChatModel.send(spoken:)` 用 Voice 临时模型，`FastVoiceActions` 与 `VoiceModel` 读 Voice 选择；Decision 仍独立 QuickFixes | `ModelUseIndependenceTests` 6 项（四类互不改写、重读持久化、辅助决策回退）；构建通过；XCTest 未执行 |
| 6 上下文/辅助/底栏 | `OpenCodeGoRouting` 以 `limit.context` 配置 Model.contextWindow；`DecisionBudget` 按上下文窗口计算字符预算；`AuxiliaryDecider` 在超长/报错/低置信/低 margin 时调用 Chat 模型逐题合并；`QuickFixes.decider` 包装主决策器与 Chat 辅助；新增 `PokimuseTabBar`（聊天/感知/模式/沙箱/设置）并集成 RootView，键盘弹出隐藏，全屏层隐藏 | `AuxiliaryDeciderTests` 6 项；`PokimuseTabBarTests` 5 项；IPA 构建成功；底栏真机排版未验证 |

## 构建与产物

- 最终构建日志：`/home/simbox/projects/pokimuse-ios/build/pokimuse-xcodebuild.log`；`LM_SKIP_METADATA_EXTRACTION`=0，`BUILD SUCCEEDED`。
- App Intents：`Poki.app` 12 actions / 2 App Shortcuts（TalkHereIntent、SendTaskToPokiIntent）；Widget 9 actions / 0 App Shortcuts。
- `verify-ipa.sh`：`IPA_VERIFY_OK`、`signature=none`、arm64。
- 首次完整构建与包含语音独立链路修复的第二次增量构建均成功；最终产物为第二次构建。

## 未执行与如实说明

- 未在 iOS Simulator 或真机执行 XCTest；新增测试文件只做语法解析/随工程编译验证（测试 target 未运行）。
- iSH 真机运行（首次 rootfs 解压、JIT、终端输入/输出、重置）未验证；当前环境无可用真机。
- `AppLocalization` 默认中文已实现；新文案通过 String Catalog 补齐，切换英文/繁体时仍可工作。
- 未执行 git commit/push（按要求只本地交付）。
