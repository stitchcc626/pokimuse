# pokimuse 0.3.3-alpha 实现与验证记录

- 基线：0.3.2-alpha（cefe12c）；分支 pokimuse；版本 0.3.3-alpha（build 9）。
- 交付：dist/PokiMuse-0.3.3-alpha.ipa（82049837 B，SHA-256 edce9a8d40f231fa3b4fe16fc049b292d6cbf4afb915f33c60e896d9b2e31650）。
- 构建：WSL Ubuntu-22.04（simbox/x86sim），POKIMUSE_VERSION=0.3.3-alpha POKIMUSE_CHANNEL=alpha POKIMUSE_BUILD_NUMBER=9 bash tools/pokimuse-build/build-ipa.sh；BUILD_EXIT=0，launcher=real，codex_voice=fallback。

## 一、方法与组织

1. 10 名领域专家（E1–E10）各自独立只读审查一个范围，报告写入 docs/merge/SWEEP-2026-12-20/E<n>-*.md；每条发现含文件:行号、代码片段/复现路径、影响面、修复方案与验证方式。
2. 全局审计 E11 独立读代码做架构审计，并逐条汇总 10 份报告：按根因合并、去重、定级、裁决冲突，产出 E11-global-audit.md（123 条统一清单、修复批次、10 项产品口径）。
3. 修复阶段 8 名 Batch 0 修复者（B0-A…B0-H，按文件切分、写作用域不重叠）与 6 名 Batch 1/跨范围修复者（B1-A…B1-E、B1-X）并发执行。
4. 修复后 E11 复审当前 diff：E11-global-audit-r2.md。

## 二、审查统计

- 原始发现 135 条（E1 16、E2 17、E3 9、E4 13、E5 8、E6 15、E7 16、E8 17、E9 13、E10 11）。
- 按根因合并 11 组（减少 12 条）→ 123 条：P0 = 1、P1 = 18、P2 = 104。
- 架构结论：分层骨架成立（PokiCore → Linux/iSH → Modes → Chat → App 基本单向），主要债为模式边界非单一闸口、进程级单例承担对话级状态、信任按目录而非来源、同一规则多处实现且漂移、失败路径静默、缺端到端门禁。

## 三、修复结果（Batch 0/1 共 19 项）

| 子批 | GA | 结果 |
| --- | --- | --- |
| B0-A | GA-001 | fixed（P0 关闭；宏 + _Static_assert，WSL clang 断言实测通过） |
| B0-B | GA-002、GA-003、GA-016 | fixed（PokiCore 全模块类型检查 16/16 断言） |
| B0-C | GA-005、GA-006 | fixed（新增 B0CTests） |
| B0-D | GA-007 | fixed（新增 B0DTests） |
| B0-E | GA-008、GA-009、GA-012 | GA-008/009 fixed；GA-012 主要数据丢失面 fixed，其余由 B1-A 收尾 |
| B0-F | GA-010、GA-014 | fixed（WSL 实跑回滚与流式哈希） |
| B0-G | GA-011 | fixed（跨启动删除重试；UI 提示仍缺） |
| B0-H | GA-013 | fixed（有界缓冲 + 限流；ObjC 人工复核） |
| B1-A | GA-004、GA-012 剩余、GA-006 direct、GA-016 ChatModel | fixed / GA-012 closed（数据丢失面） |
| B1-B | GA-017 | partial（poki/var 已修；文件/目录/命令/git 仍宽） |
| B1-C | GA-015 | fixed |
| B1-D | GA-018 | fixed（4/4 对照验证） |
| B1-E | GA-019 | partial（宿主替身集成测试 + 真机 smoke；未启动 iSH 内核） |
| B1-X | GA-007 UI、GA-002 页锁、GA-005 回退 | fixed |

## 四、复审结论（E11-global-audit-r2.md）

- 新引入 P0 = 0、P1 = 0；GA-001 的 P0 已关闭，当前 P0 存量为 0。
- 18 条 P1：15 closed、3 partial（GA-011、GA-017、GA-019）、0 still-open。
- GA-012 裁决：对“一次 Stop 杀掉无关对话/终端”的数据丢失面已足够关闭（任务取消按 command id，聊天与终端各有 owner）；建议后续删除已成空操作的 cancel(session:)、resetRootfs 的 drain 超时改为失败关闭、补 actor 级并发测试。

## 五、验证

- swiftc -parse：全部改动/新增 Swift 文件 PARSE_EXIT=0。
- 本地化：python tools/l10n/check_zh.py → 8 catalogs / 3459 keys / 0 gap / 0 unresolved。
- 构建：WSL xcodebuild 成功；App Intents App 12 actions + 2 Shortcuts，Widget 9 actions；launcher=real。
- IPA：467 entries；io.github.stitchcc626.pokimuse；0.3.3-alpha build 9；PokiMuse；MinimumOSVersion 18.0；arm64；无 _CodeSignature；含 PokiWidgets.appex、Metadata.appintents、alpine-rootfs.zip、libvdso.so.elf。

## 六、限制与残留（如实说明）

- 未执行 iOS Simulator/真机 XCTest、PokiUITests；新增测试仅做语法/部分逻辑实跑。
- iSH 内核、实时语音、越狱增强路径未真机验证；GA-019 的 guest 端到端无法在本机闭环。
- 104 条 P2 中只有少量被修复或由修复连带解决，其余保留在 E11 报告；partial 3 条见上。
- 仍待产品口径：语音与 Muse 互斥程度、Muse 下是否允许分屏、沙箱来源技能/插件信任、/var/poki/app 可写面、版本与品牌叙事、标识符双轨、keepUserData 语义、Documents 可见内容、Voice Off 语义、发布验证门槛（E11 报告 §3）。

## 七、文档索引

- 专家报告与统一清单：docs/merge/SWEEP-2026-12-20/
- 发布说明：docs/releases/0.3.3-alpha.md
- 构建信息：dist/BUILD-INFO-0.3.3-alpha.json

## 八、更新送达补齐（2026-12-20 晚）

- 现象：手机端收不到 0.3.3-alpha 更新。
- 根因：更新中心读取的是 GitHub/Gitee 的 Releases，本轮此前只推送了 pokimuse 分支与 v0.3.3-alpha 标签，没有 Release 与 IPA/BUILD-INFO 资产，因此应用内无版本可发现。
- 处理：创建 GitHub Release 490129050 与 Gitee Release 1485524（均 prerelease），上传 PokiMuse-0.3.3-alpha.ipa（82,049,837 B）与 BUILD-INFO.json（521 B）；按用户要求删除 Gitee 最旧的 v0.2.1-alpha（release 1481425，附件 IPA 81,482,312 B + BUILD-INFO），Gitee 版本数保持 7。
- 验证：两端资产已核对（GitHub uploaded、Gitee attach_files 可读）；WSL 编译运行真实 PokimuseUpdateService：SOURCE=gitee COUNT=7 LATEST=v0.3.3-alpha BUILD=9，0.3.2-alpha(8) → updateAvailable，0.3.3-alpha(9) → upToDate（UPDATE_LIVE_OK）；真实 PokimuseUpdatesModel：RELATION=updateAvailable HAS_UPDATE=true ERRORS=0（MODEL_UPDATE_OK）。
- 限制：Gitee 仓库体积仍超配额（1267MB > 1024MB），后续 git 推送次数受限；版本发现走 Gitee 主通道，GitHub 作为回退。