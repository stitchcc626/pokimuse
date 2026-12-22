# BATCH2 — 按设计稿落地可见 UI（Clear Sky Companion）

- 基线：`1fddd44`（Batch1）。
- 触发：用户反馈“UI 跟原来的没什么变化，按我们设计的 UI 来”，要求继续完成未完成的运行时验证。
- 设计依据：`D:/workspaces/deepseekworkspace/pokimuse/design/ui-redesign` 的 `README.md`、`DESIGN-SPEC.md`、`assets/tokens.css`、`app.html`、`screenshots/app-mobile-light.png`、`app-mobile-dark.png`、`app-chat-mobile-light.png` 及 `assets/ai/hero-poki.png`。
- 只读设计差距审计：`research/batch2/design-gap.md`（并发诊断，指出 Batch1 只改了 token/阴影，未换背景、顶栏、模式条、主视觉、字体、任务卡等骨架）。
- 运行时诊断：`research/batch2/sim-runtime.md`。
- VERSION 保持 `0.3.7-alpha`；未建 tag。

## 1. 为什么 Batch1 看起来没变化与 Batch2 的处理

| 设计稿可见元素 | Batch1 现状 | Batch2 落地 |
|---|---|---|
| 天空纸白/深海军蓝背景 + 轻云 | 旧纸白→底部高饱和蓝 mesh | 新增 `ClearSkyBackdrop` 并接入 `ChatView`：亮色淡天蓝→纸白→浅蓝云雾、暗色深海军蓝 + 克制的蓝色光池。 |
| 顶栏：左侧 40pt 圆形白熊 + `Poki · 在线` 胶囊；右侧仅会话、设置两个 44pt 圆按钮 | 左会话、右设置+⋯、中间小熊旧结构 | `ChatTopBar` 重写：首页为品牌胶囊+双圆按钮；对话页为会话纯图标 + 36pt 头像 + 名字/彩色状态两行 + 设置纯图标。 |
| 顶栏下常驻模式条 | 旧三段系统填充胶囊 + 长说明 | `HomeModePicker` 改为全宽胶囊轨、白色抬升选中块、品牌描边/图标/对勾；常驻首页与对话，滚动不隐藏。主界面显示设计稿两段 `Poki · 手机助手` / `沙盒 · AI 帮忙`；Auto 仍可长按模式条选择，Auto 状态/重试仍显示。选中 Muse 时保留沙盒终端入口。 |
| 居中 30pt 同色两行问候 | 28pt Allo Rounded 墨+灰两行 | `HomeGreetingView` 改 30pt 系统粗体、两行统一 `PokiTheme.ink`；文案与本地化 key 保持。 |
| 164pt 圆形主视觉 | 80pt 旧蓝底模型熊，上方居中 | 接入设计包 `assets/ai/hero-poki.png` 原图（按字节复制为 `Poki/Design/hero-poki.png`，随 App 打包），164pt 圆形裁切（紧凑 128pt），品牌线描边 + `shadow-2` 抬升。首页顶栏 40pt 头像与对话头像同样使用该设计图。 |
| 底部 2×2 图标任务卡 | 应用图标 + 应用名 + 小字，高 92 | `ShortcutCard` 改 30pt `brandSoft` 圆角图标砖 + 15pt 系统 semibold 任务标题，卡片圆角 20、最小高 84、内边距 12、阴影/暗环走 token；保留点击填词、长按 Edit/Forget、AX 标签与 identifier。 |
| 设计四句默认任务 | Slack/短信/Uber/星巴克旧例子 | `HomeIdea` 默认改为 日历“整理今天的日程”、备忘录“总结这份文档”、照片“找一张合适的配图”、外卖“订一份常吃的午餐”，并保留本地化与 app-backed prompt；其余默认条目补足原有数量。 |
| 悬浮输入 dock：磨砂白、灰蓝描边、深阴影、右侧蓝色发送圆钮 | 不透明面 + 细线 + 弱阴影，空态蓝底波形按钮 | Composer 使用 `.ultraThinMaterial` + `surfaceGlass`、`controlLine`、聚焦 brand 2pt、新增 `.elevated`（`shadow-2`）令牌；圆形主按钮：可发送时品牌蓝+白/深字+品牌阴影，空态 `surface3/ink3` 中性圆，运行仍为停止+进度环。plus/mic 改系统细图标；占位改“告诉 Poki 你要做的事…”；首页 dock 下显示“Poki 会先向你确认重要操作”。 |
| 用户蓝气泡、Poki 白卡气泡 | 旧 tint 蓝、18/6 圆角、系统分组灰白、Allo | 用户气泡 `PokiTheme.brand/onBrand` + 品牌柔影；助手气泡与聊天卡统一 `PokiTheme.surface`、`line` 描边、`pokiShadow(.card)`；主气泡文字 15pt 系统字体、圆角 20/小角 7。 |
| 任务卡/审批卡 | 运行中整张亮蓝卡、旧玻璃审批 | `TaskCard` 所有状态统一白色抬升卡；运行中=品牌色细边 + “Running”品牌 soft 徽章 + 品牌步骤节点；等待=amber 边/徽章；完成绿节点。`ApprovalAskCard` 改 `PokiCardSurface` 28pt 圆角白卡。保留原有步骤/审批逻辑与长按允许机制。 |

## 2. 兼容与可发现性取舍

- 被移除的是顶栏可见的 `⋯` 按钮；其动作改为其他入口：模式在常驻模式条，新建会话在会话抽屉，设置齿轮直接进入设置；上下文用量、视图密度、新建会话移入**长按设置齿轮**的快捷菜单并保留 `home.newChat` / `home.contextUsage` / `home.viewDensity.*` / `home.viewMenu` 标识。旧 UI 测试若直接查找 `home.quickActions` 需按新交互更新。
- 设计稿主界面是两段模式（Poki/沙盒）。为不丢 Auto 功能，长按模式条可选择 Auto；Auto 的当前路由状态/重试仍在其下方显示；Muse 被选中时终端入口仍在。
- 保留业务数据层：`ModeController`、`ModeRouting`、`HomeShortcutStore`、`HomeShortcuts.rank`、角色/动画/任务执行、model/approvals/outfits 菜单均未重写；既有记忆/抽屉/沙盒执行能力不动。
- 本轮是首页/对话的**骨架级、核心可见层落地**，不是设计稿逐像素全量完成：`welcome.html`、`settings.html`、会话抽屉、独立高级沙盒/产物终端、完整任务交互与设计系统展示页仍属后续批次。

### 2.1 尚未完成的设计项（独立审计复核）

- ✅ 助手气泡左侧 28pt 圆形 `hero-poki` 头像已补齐：每个连续消息 run 首条显示头像，续条保留 28pt 列宽；Poki 气泡为白色圆角卡 + 行线 + 15pt 动态系统字体。
- ✅ 审批主按钮已改为品牌蓝胶囊、品牌软阴影与 `onBrand` 前景，主按钮放左侧且更宽；拒绝/先暂停为白底 `line` 描边胶囊。为保留安全语义，主按钮仍叫 `Hold to Allow`（0.7 秒按住允许，VoiceOver 可直接激活），尚未改为设计稿文案“允许并继续”的单击交互；`Don’t ask again` 仍是文字式次操作。
- ✅ Composer 已移除 `ModeQuickSwitch`，默认 dock 右侧仅保留麦克风与发送/语音主圆钮；输入展开或辅助字号时仍保留原有 model pill（有多项模型选择测试依赖，作为功能保留）。
- 首页 164pt hero 为静态设计图（点击入口移到左上品牌胶囊/`home.poki` 菜单）；旧版模型熊仍用于 strain 测试和旧动画后备。
- P2 已知小项：新补的审批按钮用固定 15/16pt 系统字号，未像前轮修改的问候/建议卡/气泡文字那样随 Dynamic Type 放大；`ModeQuickSwitch.swift` 当前不再被 Composer调用，文件暂留。
- 本轮是骨架级核心视觉落地，不能表述为逐像素全量按稿：model pill、审批文案/单击交互、欢迎/设置/抽屉/高级沙盒等仍属后续批次或产品决定。

## 3. 构建与验证

- 测试包：按改动的多轮增量 `build-for-testing` 均成功，最终日志 `research/batch2/build-for-testing-final.log` 尾部 `** TEST BUILD SUCCEEDED **`；`research/batch2/build-for-testing-batch2.log` 记录了重生成工程后对 HomeView/ChatView/TaskCard/HomeModePicker 等与 `hero-poki.png` 资源的完整编译。最终改动的 staging 源码哈希与仓库一致。仓库内 5 个与本批无关的既有坏测试仅在 WSL 暂存副本临时排除（列表见 BATCH1.md）。
- 审计响应：动态字号改用 `@ScaledMetric`（卡片标题、消息正文、模式条标题/副标题/图标/对勾）；模式条提供 VoiceOver hint 与命名 Auto action；`TaskCardSkillLine` 在运行白卡上不再用深色底；旧 UI 测试改为长按 `home.settings` 后点 `home.newChat` / `home.contextUsage`；zh-Hant 卡片测试按新可见任务标题的 accessibilityLabel 更新。
- 本地检查：`python tools/l10n/check_zh.py` 通过（0 unresolved）；`git diff --check` 通过。
- **XCTest 实际运行**：**未执行，七类测试没有任何运行通过记录。** 测试包成功编译（见上），但 x86sim 0.15（原 SE、fresh SE、18 Pro）与升级后的 x86sim 0.18（`X86SIM_JETSAM=0`、全新 `pokimuse-se-v18`）均未到主屏；最后补完 v0.18 完整 AOT（1744MB code、1031 chunks、9,253,303 blocks、current=true）后在 119 秒仍见 CPU 375%→3%、53 进程、`home:false`，确认不是单个功能开关或旧设备缓存可解。证据：`research/batch2/sim-runtime.md`、`research/batch2/v18-aot-full.log`、`research/batch2/v18-boot-full.log`。后续又对整个 WSL 执行 `wsl --shutdown` 冷重启、恢复 9GiB swap 后，以 simbox 用户重试 v0.18：bootwatch 自动重启一次，第二轮观测 `cpu_pct=5`、53 进程、`state=starting`、`home=false`（uptime 78,560ms），仍未到主屏；记录见 `research/batch2/evidence/cold-restart-v18-observation.txt`。 经用户授权又尝试 GitHub 托管 macOS 验收：新增手动工作流 `.github/workflows/batch2-runtime.yml`（仅构建并运行七类 XCTest、截取 SE/常规机型亮暗图）。`macos-14` 运行创建即被 GitHub 取消；`macos-15` 最新运行 `51070029983` 排队 15 分钟后以 failure 结束，jobs API 显示 `runner_name` 为空、steps=0、artifacts=0，GitHub 未分配 runner，故同样无测试/截图产物；记录见 `research/batch2/evidence/cloud-actions-observation.txt`。
- **模拟器亮/暗截图**：**未产出。** 模拟器没有主屏帧，无法安装/启动 App 截图；未伪造或用设计原型截图替代。详见 `research/batch2/sim-runtime.md`。

- **最终 Release IPA**：**已重建成功（含助手头像、审批按钮与 Composer 精简三项补齐）。** 2026-12-22 07:04:14（+08:00）由最终源码经 XcodeGen + `build-ipa.sh` 生成：`PokiMuse-0.3.7-alpha.ipa`，**81,727,350 bytes**，SHA-256 `1c63551c15ed7fcbe7b22c4bcef51ce1636137fda2c4b7b20319014c24c0e7c8`；版本/build `0.3.7-alpha (13)`，bundle `io.github.stitchcc626.pokimuse`，最低 iOS 18.0，arm64，无签名，launcher real / codex_voice fallback。构建日志 0 warnings / 0 errors、`xcodebuild succeeded.`；`verify-ipa.sh not found; skipped external verification.`，已用 Python zipfile/plistlib 核对 418 条目、版本/build、旧 MuseStatic 为 0、内嵌 `hero-poki.png` 1,564,479 bytes 且 SHA-256 `0b38e469…fe6a4` 与设计原图相同；Mach-O strings 含 `ClearSkyBackdrop`、`ClearSkyHero`、`HomeModePicker`、`pokiShadow`、`Running`。`dist/PokiMuse-0.3.7-alpha.ipa`、`dist/BUILD-INFO.json`、`dist/BUILD-INFO-0.3.7-alpha.json` 已同步；证据在 `research/batch2/evidence/build/`。

## 4. 证据索引

- 设计差距：`research/batch2/design-gap.md`
- 模拟器：`research/batch2/sim-runtime.md`、`research/batch2/evidence/`、`research/batch2/v18-aot-full.log`、`research/batch2/v18-boot-full.log`、`research/batch2/evidence/v18-full-aot-observation.txt`
- 测试包构建：`research/batch2/build-for-testing-final.log`
- 最终 IPA：`dist/PokiMuse-0.3.7-alpha.ipa`、`dist/BUILD-INFO.json`、`dist/BUILD-INFO-0.3.7-alpha.json`、`research/batch2/evidence/build/`
- 说明：Batch1 的工作区归档 `research/batch1/evidence/build/build-for-testing.log` 在后续增量重建时被覆盖；Batch1 提交时的构建结论保持不变，Batch2 独立使用 `research/batch2/` 下日志。v0.18 完整 AOT 后启动只有控制台观察（119 秒 home:false/cpu 3%/53 进程），记录见 `research/batch2/evidence/v18-full-aot-observation.txt`，不是完整 bootwatch 文件。
- 独立最终审计：`research/batch2/independent-audit.md`
