# pokimuse 0.3.4-alpha 实现与验证记录

- 基线：0.3.3-alpha（f5ffdaf）；分支 pokimuse；版本 0.3.4-alpha（build 10）。
- 交付：dist/PokiMuse-0.3.4-alpha.ipa（81886322 B，SHA-256 457b59351418d9cc74c104cddd79a9c43f99a4cd05cf05f292faba0e4abc7e2a）。
- 构建：WSL Ubuntu-22.04（simbox/x86sim），POKIMUSE_VERSION=0.3.4-alpha POKIMUSE_CHANNEL=alpha POKIMUSE_BUILD_NUMBER=10 bash tools/pokimuse-build/build-ipa.sh；BUILD_EXIT=0，launcher=real，codex_voice=fallback。

## 一、任务与方法

用户要求：彻底移除两个中继（以现有实现为准），并在 Auto 模式下打通 Muse 与 Poki 的双向调用；多智能体执行，至少 1 个项目审计 + 1 个代码审计。范围卡确认：仅 Auto 双向、只在 iOS App 工具/执行层、中继彻底移除、旧配置迁移清理。

执行组织：
- 中继移除：r1a-relay-state、r1b-relay-ui、r2-relay-core、r3-muse-relay 四路并发，文件互不重叠。
- 收口：relay-cleanup 清理跨范围类型残留（AppModel/AppLog/WelcomePanel/测试）。
- 打通：i1-crossmode-core 实现 CrossModeAccess、工具装配、执行门控与 AppModel 闸口。
- 呈现：lead 调整 MuseSandboxStatusBar 在 Auto 下按活动显示。
- 审计：p1-project-audit（项目维度）与 c1-code-audit（代码维度）独立执行。

## 二、中继移除

- 删除 MCP Relay：AppModel 的 relayAddress/relayEnabled/activeRelay/setRelay/relayStatus、Health 的中继状态、SettingsView 的 RelayView 与 Agents/连接器、PokiDetailsView 的 MCP Relay 区块、Permissions 的 Relay 行与探针、LinkAsk 的 relay 分支、深链；PokiCore 的 Relay/LocalLink 中继部分、Core 的 relay API、LiveCore/CoreBridge 接线。
- 删除 Muse relay：ModeController 的 relayURL/relayStatus/probe/setRelayAddress、ModeModels 的 RelayAddressRules/RelayConnection/RelayHealth、MuseWebView 的远程加载分支、ModeCenter 的中继状态。
- 身份与迁移：RelayIdentity 改为 LocalLinkKey；新增 RelayRemoval，在启动路径幂等清理三个 UserDefaults 键与两个 Keychain 账户，旧 Ed25519 身份先迁移为 localLink.ed25519；Keychain 删除失败不标记完成，下次重试。
- 开发包：native/ios/RelayCheck 已删除（引用已删 API，不再可编译）。
- 文档：README 的 Muse Relay 描述已更新；docs/ios-core.md 顶部标明中继已移除、以下为历史协议。

## 三、Muse ↔ Poki 双向打通

- 新增 CrossModeAccess（纯逻辑）：只看保存的 preference；Auto → allowsPhoneTools + allowsSandboxTools；固定 Poki → 仅 phone；固定 Muse → 仅 sandbox。
- ChatModel：prepareSend 一次性计算 access 并存入 PreparedSend（按轮固化）；工具装配 Auto 同时包含手机工具与 MuseSandboxTools.specs；固定模式维持原样；指令在 Auto 追加沙箱工具说明与桥接句；performCall 按 access 双域放行；QuickRequest 与 Split View 规划按 allowsPhoneTools。
- Harness：toolSpecs 支持同时声明两套工具；taskInstructions 支持 crossMode。
- AppModel：museRefusal 改用 CrossModeAccess，Auto 不再因 active=Muse 误拒手机工具。
- 状态条：固定 Muse 常显；Auto 下仅在沙箱工具活动期间显示，结束后立即隐藏。

## 四、审计结论

- 项目审计（p1-project-audit）：P0=0，实质 P1=2（文档未同步、RelayCheck 不可编译），P2=12；两者已在本轮处理。
- 代码审计（c1-code-audit）：P0=0，P1=2（RelayCheck；ChatModel 三处读实时 museActive），P2=8。
- 已修：RelayCheck 删除；ChatModel 连接器/指令/时间线改为 prepared.access；RelayRemoval 失败重试；README/ios-core 文档同步。

## 五、验证

- WSL xcodebuild：BUILD SUCCEEDED，launcher=real，App Intents App 12 actions + 2 Shortcuts，Widget 9 actions。
- IPA：467 entries；io.github.stitchcc626.pokimuse；0.3.4-alpha build 10；PokiMuse；MinimumOSVersion 18.0；arm64；无 _CodeSignature；含 PokiWidgets.appex、Metadata.appintents、alpine-rootfs.zip、libvdso.so.elf。
- 本地化：python tools/l10n/check_zh.py → 8 catalogs / 3459 keys / 0 gap / 0 unresolved（中继移除后未新增缺口）。
- Swift：全部改动文件 swiftc -parse 通过；PokiCore swiftc -typecheck 通过。

## 六、限制与残留（如实说明）

- 未执行 iOS Simulator/真机 XCTest 与 UI 测试；Auto 双向调用、固定模式隔离、沙箱、语音、越狱增强未真机走查。
- 代码审计遗留 P2（如 turnAccess 未清空、Auto 模式说明文案仍写严格互斥、迁移失败重试路径缺测试）保留在报告中。
- Gitee 仓库超配额（1267MB > 1024MB），git 推送可能被拒；GitHub 为主。
- deploy/cf-relay 服务端源码、desktop 与 third_party 中的 relay 代码不在 App 移除范围，保留并在审计中说明。

## 七、文档索引

- 项目审计：docs/merge/SWEEP-2026-12-21/PROJECT-AUDIT-RELAY-REMOVAL.md
- 代码审计：docs/merge/SWEEP-2026-12-21/CODE-AUDIT-RELAY-INTEROP.md
- 上一轮统一清单：docs/merge/SWEEP-2026-12-20/E11-global-audit.md
- 发布说明：docs/releases/0.3.4-alpha.md；构建信息：dist/BUILD-INFO-0.3.4-alpha.json

## 八、发布与更新送达（2026-12-21）

- Release：GitHub 490276398（v0.3.4-alpha）、Gitee 1486101；两端均上传 PokiMuse-0.3.4-alpha.ipa（81,886,322 B）与 BUILD-INFO.json（522 B）。
- GitHub 分支与标签已推送（4dc86be / v0.3.4-alpha）；Gitee git 推送被配额拒绝（1346MB > 1024MB），Gitee 分支仍为 f793231，但 Gitee Release 资产已上传。
- 更新实测：SOURCE=gitee COUNT=8，LATEST=v0.3.4-alpha，BUILD=10；0.3.3(9)→updateAvailable，0.3.4(10)→upToDate（UPDATE_LIVE_OK）。