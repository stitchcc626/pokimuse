# BATCH1 — 方案 A UI 改动接手、修复与验证记录

- 日期：2026-12-22（Asia/Shanghai）
- 基线：`d1bd681`（分支 `pokimuse`，`VERSION=0.3.7-alpha`，未修改版本号/构建号）。
- 范围：接手原会话的 6 个文件改动并保留此前未提交的 `ModeController`/`MuseStatic` 等清理改动；两者在最终交付时一并提交。
- 设计依据：`D:/workspaces/deepseekworkspace/pokimuse/design/ui-redesign/` 的 `README.md`、`DESIGN-SPEC.md`、`assets/tokens.css`。
- 独立审计：`BATCH1-AUDIT.md`（接手前，P0=0/P1=1/P2=6）与工作区 `research/batch1/independent-audit.md`（最终复核）。

## 1. 修复结果（P1-1 与 P2-1..P2-6）

| 项 | 修复 | 代码位置 |
| --- | --- | --- |
| P1-1 小屏 2×2 遮挡 | 首页抽出 `HomePageLayout`：高度 < 720pt、AX 字号或 compact 高度优先进入 `ScrollView` 文档流；对常规高度再按实测 `headerHeight/gridHeight` 计算 `inset + header + 24 + grid + 34`，放不下时也转入流式。卡片改为布局流成员不再覆盖模式说明；`.ignoresSafeArea(.keyboard)` + `usesFlowingLayout` 防止键盘开合或收起瞬间切换布局分支。 | `Poki/Chat/HomeView.swift:620-713,740-777` |
| P2-1 token/阴影保真 | `PokiTheme.Elevation` 与 `PokiShadowModifier` 实现亮 `--shadow-1` 双层（r2/y1 + r8/y2）、暗色黑阴影 r10/y2 + 1pt `#78AAFF/.06` 外环、`--shadow-brand` 10/24/26；`Radius.button=14` 标注为组件自定值；Composer、卡片、按钮使用共享修饰器。 | `Poki/Design/PokiTheme.swift:109-131,304-415`、`Poki/Chat/HomeView.swift:1760-1806` |
| P2-2 顶栏 320pt/尺寸 | `ChatTopBarLayout` 统一三颗按钮为 44pt；右侧组宽 96pt，16pt 页面 inset 内把中心胶囊可用宽约束为 96pt（320pt 屏），390pt 屏为 166pt；`ViewThatFits` 放不下时去掉 chevron，按钮垂直对齐统一用 `controlSide`。 | `Poki/Chat/HomeView.swift:261-280,304-330,360-480` |
| P2-3 自绘描边命中 | Composer 的聚焦/普通描边 overlay、`PokiCardSurface` 描边与暗色外环均 `.allowsHitTesting(false)`，不拦截输入与按钮点击。 | `Poki/Chat/ChatView.swift:1798-1805`、`Poki/Design/PokiTheme.swift` |
| P2-4 测试补强 | `PokiThemeTests` 增加亮暗玻璃/阴影 RGBA、第二层接触阴影、冷蓝外环、语义别名/天空色、Elevation 数值与样式默认值断言；`DeviceStrainTests` 改为有序保留重复按钮的 AX 元素 + frame，断言四个卡片、两行两列、375×667 模式说明底部不越过首行卡片、低电量/热态真实到达 `resting/conservingGPU`；`ChatTopBarSlimTests` 增加 44pt/96pt 顶栏算术、流式阈值与测量公式、前四条建议顺序。 | `PokiTests/PokiThemeTests.swift`、`PokiTests/DeviceStrainTests.swift:20-91,120-205`、`PokiTests/ChatTopBarSlimTests.swift:70-125` |
| P2-5 死代码/注释 | `PerfSwitch.pillsStill` 删除；更新 `DeviceStrain`、`Glass`、`HomeMotion`、`Marquee`、`PillLook`、`ShortcutMenu` 的过期说明；`Marquee.swift`/`PillLook` 保留并标 Legacy（仍被现有回归测试使用，清理另开批次）。 | `Poki/App/{DeviceStrain,Glass,PerfSwitch}.swift`、`Poki/Chat/{HomeView,Marquee}.swift` |
| P2-6 仅前 4 条建议 | 保留设计规定的固定 2×2 首四条（`HomePageLayout.visibleSuggestions`），并以单测锁定顺序与上限；“全部建议”管理入口属于后续产品取舍，不在本批擅自扩展。 | `Poki/Chat/HomeView.swift:634-650`、`ChatTopBarSlimTests.swift` |

## 2. 构建与测试证据

- **Release IPA 最终构建**：WSL Ubuntu 22.04（实际 24.04.5）/ simbox + x86sim + XcodeGen 2.49.1 + Swift Build；在隔离 ext4 暂存区对最终源码运行 `xcodegen generate --spec native/ios-app/project-external.yml` 与 `POKIMUSE_VERSION=0.3.7-alpha POKIMUSE_CHANNEL=alpha bash tools/pokimuse-build/build-ipa.sh`。结果：`xcodebuild succeeded.`，0 warning/0 error。
- **最终产物**：`dist/PokiMuse-0.3.7-alpha.ipa`，大小 `80,201,518` 字节，SHA-256 `bfd20f4d5eac62cdb8a7dfcedfbbf2f3524e23b5fe2fd35884cb31860b54e7e8`；`BUILD-INFO.json`：version `0.3.7-alpha`，build `13`，bundle id `io.github.stitchcc626.pokimuse`，`minimum_os=18.0`，`arch=arm64`，`signed=false`，`launcher=real`，`codex_voice=fallback`。IPA 解包核对 420 条目、版本/build/bundle/AppIntents 正确，旧 `MuseStatic` 条目为 0。`dist/BUILD-INFO.json` 与 `dist/BUILD-INFO-0.3.7-alpha.json` 已同步为本次构建；历史发布说明中的旧哈希保留为过去记录。证据：`research/batch1/evidence/build/`。
- **模拟器测试包编译**：`xcodebuild ... -destination 'generic/platform=iOS Simulator' ... build-for-testing` 成功（`** TEST BUILD SUCCEEDED **`），日志 `research/batch1/evidence/build/build-for-testing.log`。编译覆盖最终 `PokiTheme/HomeView/ChatView/DeviceStrainTests/PokiThemeTests/ChatTopBarSlimTests` 等。
- **XCTest 实际执行：未完成**。已下载安装 iOS 27.2 runtime（24B8117）与 XCTest platform；创建 `pokimuse-se`（iPhone SE 3rd gen，375×667）和 `pokimuse-18pro`。SE 首次启动被 x86sim `bootwatch` 判为缺少 AOT；执行 `x86sim aot update` 后镜像为 up-to-date，但随后 04:05:57、04:09:16、04:12:18 三次启动均以 `boot stalled (no CPU for 30 s, before home screen)` 中止（`jetsam.log` 显示守护进程反复清理/重建）。`x86sim test` 的实际结果停在 `Installing Poki.app`，无 `results.json`、无用例开始/通过记录。故 **不能声称 7 个测试类通过**；7 个测试类均已编入成功的测试包，待在可用 macOS Simulator/修复后的 x86sim 环境补跑。
- **亮/暗模拟器截图：未产出**。原因同模拟器启动失败，不拿仓库内设计稿或旧测试图片冒充。失败证据：`research/batch1/evidence/sim-bootwatch.log`、`sim-jetsam.log`、`research/batch1/test-run.log`、`sim-se-aot-boot.log`。
- **实际通过的本地检查**：`python tools/l10n/check_zh.py` exit 0（8 catalogs / 3459 keys / 0 gap；Swift literal/call sites 全部可解析）；所有改动 Swift 文件 `swiftc -parse` exit 0；`git diff --check` exit 0。
- **测试目标环境说明**：主仓 `PokiTests` 全目标存在 5 个与本批无关的既有编译错误（`PokimuseBackupTests.swift`、`PokimuseModesTests.swift`、`PokimusePermissionsTests.swift`、`LinuxFakefsRepairTests.swift`、`ModelUseIndependenceTests.swift`），仅为了在 WSL 验证本批，将它们在**WSL 暂存副本**临时移出工程生成；仓库源码未改这些文件。

## 3. 提交范围与限制

- 本批与既有未提交清理一起提交：`ModeController`/`MuseStatic` 清理（前序任务已完成并静态验证）、`PokiTheme`/`HomeView`/`ChatView`/`DeviceStrainTests`/`PokiThemeTests`、本批后续对 `DeviceStrain`/`Glass`/`PerfSwitch`/`Marquee` 及测试的修订、`dist` 新 IPA 与 BUILD-INFO、本记录及原审计报告。
- `VERSION` 保持 `0.3.7-alpha`；没有创建 tag；提交后推送当前 `origin/pokimuse`。
- 已知未闭环：XCTest 未实际执行、模拟器亮/暗截图未产出；次级测试覆盖（tap→填词、长按 Edit/Forget、真实键盘隐藏/AX 单列 frame）与 P2-6 产品取舍留待后续。
- 独立审计结论：`research/batch1/independent-audit.md`（源码 P0=0/P1=0；模拟器执行与截图按未验证记录，可提交判断以该报告为准）。
