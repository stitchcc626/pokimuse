# Code audit: relay removal and Auto cross-mode interop

- Auditor: c1-code-audit (code dimension, independent subagent)
- Date: 2026-12-21
- Repository: `D:/workspaces/deepseekworkspace/pokimuse`, branch `pokimuse`
- Baseline: `f5ffdaf`; target: `0.3.4-alpha` (build 10); uncommitted working tree
- Scope: the full working-tree diff (54 tracked files, +417/−2620), the new Swift files (`CrossModeAccess.swift`, `CrossModeAccessTests.swift`, `r1brelayuiTests.swift`, `r2relaycoreTests.swift`, `r3muserelayTests.swift`), and the deleted `Relay.swift` / `RelaySoakTests.swift`
- Method: read-only static review with `read`/`grep`/`glob` and `git diff`/`git status`. No source, test or configuration was changed; this report is the only file written. No `xcodebuild` (the lead builds in the background) and no subagents.
- Limitation: no Swift toolchain is available in this environment (checked WSL Ubuntu-22.04: no `swiftc`/`swift`), and the app needs UIKit/Xcode anyway. Nothing here was compiled or run; compile-level conclusions are static cross-reference checks only. The lead's build is the compile evidence.

## 结论摘要

1. **Relay removal, App side: no functional residue found.** Every removed surface is gone from the Swift sources: Settings relay page and connector pages, External Connections relay switch/address/agents, the Permissions relay row, the deep link `poki://setup?relay=`, the link-ask relay branch, the `MuseWebView` remote URL, the `ModeController` relay address/probe, the `Health` relay wording, and the PokiCore `RelayClient`/`RelayAddress`/`RelayState`. A repo-wide Swift scan for `RelayAddress|RelayStatus|RelayIdentity|ConnectorSecret|start(relay|accessHashes(|approveConnection|relayAppVersion` finds only test names and a queue label outside `RelayCheck`.
2. **Migration is correctly placed and idempotent by design.** `PokiApp.init` restores the settings vault (`SettingsVault.restoreAtLaunch`, PokiApp.swift:27) before `AppModel()` is constructed (PokiApp.swift:65), and `LiveCore.init` runs `RelayRemoval.run` (LiveCore.swift:21). The vault no longer keeps relay keys (`SettingsVault.swift` keys), so a restore cannot put them back after the cleanup. Cleanup removes 3 defaults keys and 2 Keychain accounts, migrates the old Ed25519 key to the local-link account first, and never touches sessions or chats. Repeated runs are no-ops (proved by `R2RelayCoreTests`).
3. **Auto cross-mode declarations match execution.** In Auto, `Harness.toolSpecs` returns the phone catalog plus `MuseSandboxTools.specs` (`museOnly` false), and `ChatModel.performCall` lets both domains run (ChatModel.swift:2076, 2104). Fixed preferences keep one domain in declarations (`museOnly: true` returns only sandbox specs) and are gated twice at execution: `ChatModel.performCall` and `AppModel.runToolInAutomationScope` (AppModel.swift:2900).
4. **Per-turn fixation is mostly right, with one gap.** `prepareSend` captures `CrossModeAccess` into `turnAccess` after routing and `applyActive` (ChatModel.swift:870-878), and `run`/`performCall` read `accessForTurn`. But three places in `runModel` still read the live `museActive` instead (P1-2).
5. **No P0 found statically.** One P1 is outside the app target (`RelayCheck`), one P1 is the live-mode read above. Neither proves the app fails to build or loses data.

## 重点核对项

| 核对项 | 结论 | 证据 |
| --- | --- | --- |
| 固定模式是否真的无法拿到对方工具 | **App 内成立（声明 + 双层执行门控）**；`RelayCheck` 是独立包，不属 App | `Harness.toolSpecs` museOnly 分支 (Harness.swift:457)；`performCall` 门控 (ChatModel.swift:2076, 2104)；`museRefusal` (AppModel.swift:2875-2880, 2900)；`CrossModeAccessTests.testDeclaredToolsMatchTheAccess` |
| Auto 的 access 是否按轮固化、不会被中途切换扩大 | **主路径成立**：`prepareSend` 在主 actor 上同步捕获，`performCall`/`run` 读它；`applyActive` 只在 Auto 下改 active (ModeController.swift:138-144)。**缺口**：`runModel` 三处读实时值 | ChatModel.swift:406-409, 870-878, 1219, 1230, 1238, 1936, 2076, 2105 |
| 迁移是否在正确时机调用且不丢会话 | **成立**：PokiApp.init 恢复 → AppModel init → LiveCore init 清理；只删 3 defaults + 2 Keychain account；会话文件不涉及；密钥先迁移后删除 | PokiApp.swift:27,65；LiveCore.swift:21；RelayIdentity.swift:36-70；`R2RelayCoreTests` |
| 是否还有功能级 relay 残留 | **App Swift 源码无**；`RelayCheck` 包已坏（P1-1）；文档/本地化字符串/第三方 Web UI 有非功能残留（见下） | 全仓 Swift 扫描；`native/ios/RelayCheck/*`；`Shared/Localizable.xcstrings` |

## P0/P1/P2 清单

### P1-1 `native/ios/RelayCheck` 包不可编译（中继调用代码未移除）

- **位置**: `native/ios/RelayCheck/Sources/relay-check/main.swift:10,30,45,54-59`; `native/ios/RelayCheck/Sources/relay-check/NodeSocket.swift:7`; `native/ios/RelayCheck/Package.swift:10`
- **证据**: `main.swift:10` uses `RelayAddress`; `:30` implements `accessHashes()`; `:45` matches `case .relay(let state)`; `:54/56` call `core.start(relay:)`; `:59` calls `core.stop()`; `NodeSocket.swift:7` declares `NodeSocketFactory: WebSocketFactory`. All of these APIs are deleted in this diff (`Relay.swift` deleted, `Core.swift`, `Computer.swift`). `Package.swift:10` depends on the local `PokiCore`.
- **影响面**: `swift build --package-path native/ios/RelayCheck` fails. `AGENTS.md:12` still lists `RelayCheck` as one of the repo's Swift packages. Not part of the PokiMuse app target, so it does not affect the IPA build.
- **建议修复**: delete the package (the relay it checks is gone), or rewrite it as a LocalLink checker against `_poki._tcp`; update `AGENTS.md:12` either way.
- **注**: independently matches P1-4 in `docs/merge/SWEEP-2026-12-21/PROJECT-AUDIT-RELAY-REMOVAL.md`.

### P1-2 `runModel` 的三处仍读实时 `museActive`，而非本轮固化的 access

- **位置**: `native/ios-app/Poki/Chat/ChatModel.swift:1219` (`ChatTurnConnectors.resolve(museActive:)`), `:1230` (`ChatTurnCarryover.instructionSections(museActive:)`), `:1238` (`let museTimeline = museActive`)
- **证据**: `prepareSend` fixes `turnAccess` at :878, but `runModel` reads the live property `museActive` (`app.modes.active == .muse`, :403). `ChatTurnConnectors.resolve` returns connector AgentTools whenever `museActive` is false (`ChatModel.swift:52-66`), and the file's own comment (:43-46) says connector tools call MCP directly and would bypass performCall's Muse gate. So a mode switch between `prepareSend` and `runModel` (the window includes split-view planning and task setup awaits) can give a sandbox-only turn MCP connector tools plus restored Poki context/continuation.
- **影响面**: a race that needs the owner to switch the home mode mid-send. It does not open or operate iPhone apps (connectors are external MCP tools), but it breaks the 'a turn never widens' invariant this change is built around, and it injects Poki context into a Muse turn. The reverse switch only narrows.
- **建议修复**: in `runModel` derive everything from `prepared.access`: pass `allowsPhoneTools`/`isSandboxOnly` to `ChatTurnConnectors.resolve` (or gate on `prepared.access.allowsPhoneTools`) and to `ChatTurnCarryover.instructionSections`; use `prepared.access.isSandboxOnly` for `museTimeline`.

### P2-1 `turnAccess` 从不清空

- **位置**: `native/ios-app/Poki/Chat/ChatModel.swift:406-409` (declaration), `:878` (set); no `turnAccess = nil` anywhere.
- **证据**: grep of `turnAccess` shows only the declaration, the fallback getter and the assignment in `prepareSend`.
- **影响面**: latent. Today every new turn goes through `prepareSend`, so the stale value is always overwritten first. Any future tool path that runs outside a prepared turn would silently inherit the previous turn's domains. Also, if a future change lets two sends prepare before the first executes, the last one wins for both (today `running` blocks that).
- **建议修复**: clear `turnAccess` when the turn ends (`ended`/teardown), or pass the access explicitly through the loop instead of a shared field.

### P2-2 `RelayRemoval` 把 Keychain 删除失败当作成功，永不重试

- **位置**: `native/ios-app/Poki/Connect/RelayIdentity.swift:60-68`; `Keychain.delete` at `:239-241`.
- **证据**: `Keychain.delete` is `try? remove(...)`, so it swallows every `OSStatus` error. `clean` sets `complete = true` and `doneKey` even if deleting `relay.secrets`/`relay.ed25519` failed. The next launch sees `doneKey == true` and no relay defaults, and returns without retrying.
- **影响面**: the removed relay's connector secrets could stay in the Keychain indefinitely (privacy residue, no reader left in the app). The legacy signing key is preserved on purpose.
- **建议修复**: use `try Keychain.remove` in the loop and set `complete = false` on failure, so the next launch retries; keep the key migration step first.

### P2-3 本地化目录仍保留整批 relay 字符串（死字符串）

- **位置**: `native/ios-app/Shared/Localizable.xcstrings` e.g. `:5526` "Agents and Relay", `:23975` "MCP Relay", `:37866` "Relay", `:37882` "Relay Address", `:53085` "Use This Relay?", `:53685` "Via Relay ›", plus ~40 more relay entries.
- **证据**: none of `Via Relay`, `Agents and Relay`, `MCP Relay`, `Use This Relay`, `Relay Address`, `RELAY ADDRESS` is referenced in any Swift file.
- **影响面**: dead catalog bloat; makes a future grep for relay look like a live feature; stale translations can be reattached by accident.
- **建议修复**: remove the unreferenced entries (coordinate with the translation owner), or record them as intentionally kept.

### P2-4 Auto 模式说明文案与新行为矛盾

- **位置**: `native/ios-app/Poki/Modes/ModeModels.swift:50-55` (`.auto.detail`), shown at `HomeModePicker.swift:92` and `PokimuseModeCenterView.swift:39`; also `ModeModels.swift:202` (`ModeDecision.instructions`, "Two strictly exclusive modes exist").
- **证据**: the Auto text still says '两种模式严格互斥，只运行各自的工具' ('Each mode runs only its own tools'), while Auto now declares and runs both tool sets in one turn (`Harness.toolSpecs` crossMode path, `ChatModel.performCall`).
- **影响面**: owner-facing misinformation; may make the owner expect that Auto cannot mix tools.
- **建议修复**: describe Auto as 'both tool sets in one turn, routed per message' in the three languages, and soften the 'strictly exclusive' wording in the decision instructions (the starting-mode decision is still one of two).

### P2-5 crossMode 指令桥接引用“最后一条限制”不准确

- **位置**: `native/ios-app/Poki/Chat/Harness/Harness.swift:326-328`; the overridden text is `MuseSandboxTools.swift:47`.
- **证据**: the bridge says 'The last restriction of the sandbox notes does not apply here', but the no-phone restriction ('Muse Sandbox mode has no phone tools: iPhone apps cannot be opened or operated from here...') sits mid-paragraph, and the last sandbox paragraph is about skills/plugins. The stronger statement stays in the prompt immediately before a weaker override.
- **影响面**: prompt-level only, but it can make the model keep refusing phone tools in Auto, which is exactly feature 2. No test can prove model behaviour.
- **建议修复**: make the override explicit (quote the no-phone sentence and say it is lifted for this turn), or pass a cross-mode flag into `MuseSandboxTools.instructions` so the no-phone sentence is omitted instead of contradicted. Put the override before the sandbox notes.

### P2-6 兼容重载 `museRefusal(for:museActive:)` 是无生产调用者的误用陷阱

- **位置**: `native/ios-app/Poki/App/AppModel.swift:2882-2886`; used only by `native/ios-app/PokiTests/b1aownershipTests.swift:32-37`.
- **证据**: it maps `museActive == true` to `preference: .muse`, i.e. fixed Muse. In Auto a turn can be routed to Muse while phone tools stay allowed; a caller passing live `modes.active == .muse` would wrongly block every phone tool.
- **影响面**: no current bug; a future caller can reintroduce the exact bug this change removes.
- **建议修复**: delete the overload and update those tests to build `CrossModeAccess` directly.

### P2-7 Auto-Muse 轮仍按“纯 Muse”丢弃续接、恢复上下文与连接器

- **位置**: `native/ios-app/Poki/Chat/ChatModel.swift:876` (`turnMuse`), `:996` (`modelContinuation = turnMuse ? nil`), `:1005` and `:1230` (`ChatTurnCarryover.instructionSections`), `:1219` (`ChatTurnConnectors.resolve`); helpers at `:20-67`.
- **证据**: in Auto, `applyActive` can set active to `.muse`, so `turnMuse` is true even though `access.isCrossMode` is true and phone tools are declared. Carryover then resolves no continuation, injects no restored context, and connectors are skipped.
- **影响面**: narrowing, not a bypass: an Auto-Muse turn has phone tools but loses @connectors and task continuation. It is inconsistent with an Auto-Poki turn.
- **建议修复**: decide the policy (recommended: carry over whenever `access.allowsPhoneTools`), then key these branches on `access` instead of `active == .muse`.

### P2-8 未跟踪的 `generated-images/` 产物

- **位置**: `generated-images/image-20261220-091929-a-clean-modern-mind-map-infographic-abou.png`
- **证据**: `git status` shows it untracked; it is not a Swift file and not part of this feature.
- **影响面**: could be swept into the commit by a broad `git add -A`.
- **建议修复**: leave it out of the commit (or move it out of the repo).

## 测试缺口

1. **按轮固化没有测试**: `turnAccess` is private and no test changes the mode between `prepareSend` and tool execution. The `CrossModeAccess` matrix tests are pure-value tests and would pass even if `prepareSend` forgot to capture (the invariant lives in `ChatModel`). Add a `ChatModel` test (or a `@testable` seam) that switches the preference mid-turn and asserts the declared tools and the executed tools do not widen. This is the exact invariant lead asked about.
2. **执行门控只在 `AppModel.museRefusal` 层测试**: no test drives `ChatModel.performCall` in fixed Muse with a phone tool, or in fixed Poki with a sandbox tool, to prove the second gate. `CrossModeAccessTests` covers declarations and `museRefusal`, not `performCall`.
3. **连接器排除没有测试**: no test asserts connectors are never resolved in a sandbox-only turn (the P1-2 race would be caught by such a test if it used `prepared.access`).
4. **迁移失败路径没有测试**: `R2RelayCoreTests` covers success, idempotency, background run and vault filtering, but not a Keychain read/write failure (return false, no `doneKey`, retry next launch) or a failed delete (P2-2).
5. **Auto 指令路径没有端到端测试**: `testAutoInstructionsAppendSandboxToolsWithoutTheMuseIdentity` passes `crossMode: true` directly; no test builds it through `CrossModeAccess(preference: .auto, ...)` + `prepareSend` for a Muse-routed Auto turn.
6. **状态条没有 UI 测试**: `MuseSandboxStatusBar.showsStrip` in Auto (activity-driven visibility) is untested; only fixed-Muse behavior existed before.

## 有意保留的残留（非功能缺陷）

- **PokiCore 协议名**: `RelayKey`, `RelayRequest`, `RelayResponse`, `connectorHeader` are kept as the transport-neutral MCP plumbing names (documented in the diff).
- **命名残留**: `nz.zheha.poki.relay-removal` queue label (RelayIdentity.swift:42), `RelayIdentity.swift` file name (now `LocalLinkKey`/`RelayRemoval`), `HealthRelayLoopbackTests.swift` file name (class renamed `HealthLoopbackTests`), test method names such as `testAStoredMuseRelayAddressIsIgnored`.
- **第三方 Web UI**: `native/ios-app/Poki/Modes/MuseStatic/assets/*.js` still contains nanoMuse's own 'relay'/'nanoMuse Cloud' wording. It is the bundled third-party web UI served read-only by `MuseAssetResponder`; not this app's relay.
- **备份策略**: `BackupSettingsPolicy.swift:32` keeps 'relay' in its deny prefixes and `PokimuseBackupTests` still asserts relay keys are never backed up or restored. Defense in depth, intentional.
- **范围外**: `deploy/cf-relay`, `desktop/` relay UI, `muse/`, `third_party/nanoMuse`, docs (`README.md`, `docs/ios-core.md`, `CHANGELOG-round.md`, `native/ios-app/README.md`) per the lead's scope. The project audit already covers docs.

## 需要 lead 决策的事项

1. **RelayCheck**: delete the package or rewrite it as a LocalLink checker? Either way `AGENTS.md:12` needs the same change. (P1-1)
2. **P1-2 fix**: may I hand a one-line change to the owner of `ChatModel.runModel` (use `prepared.access` in :1219/:1230/:1238)? It is the only P1 inside the app target.
3. **Auto-Muse carryover policy** (P2-7): keep the strict-Muse carryover, or carry over whenever phone tools are allowed? Recommended: carry over when `access.allowsPhoneTools`.
4. **Session start without any model key**: `checkSessionStartPreconditions` (AppModel.swift) no longer requires a model key or relay, so a fresh install starts a session with no model. Defensible now that local MCP agents can connect, but it is a visible behavior change; confirm it is intended.
5. **Dead localization strings** (P2-3): remove now, or leave them to the translation owner?
6. **Release gate**: with P1-1 outside the app target and P1-2 a race in a narrow window, is the build shippable once the lead's `xcodebuild` passes? My recommendation: ship only after P1-2 is fixed or explicitly accepted.

## 附：本轮 diff 的静态一致性检查

- Deleted symbols have no remaining references in the app target: `RelayAddress`, `RelayStatus`, `RelayIdentity`, `ConnectorSecret`, `WebSocketFactory`, `CoreEvent.relay`, `ShellEvent.relay`, `RelayState`, `CoreSession.start/stop`, `CoreHost.accessHashes/approveConnection`, `ModeController.relayURL/relayStatus`, `AppModel.identity/relayAddress/relayEnabled/relayStatus/activeRelay/noRelay`, `PermissionsRelay`, `PermissionsItemID.relay`, `SettingsRoute.relay/connector`, `LinkAsk.Kind.relay`.
- Extra `accessHashes()` implementations that remain in test doubles and `poki-sim-check`/`poki-core-mac`/`ios-gym` are harmless extra methods (the protocol no longer requires them); `RestartingHost` calls `FakeHost.accessHashes()` on the concrete type, which still exists.
- `project-base.yml` uses directory sources (`sources: - path: Poki`, `sources: [PokiTests]`), so the new `CrossModeAccess.swift` and the new test files are picked up by XcodeGen.
- Version strings are consistent: `VERSION`, `project-base.yml` (`MARKETING_VERSION`/`CURRENT_PROJECT_VERSION`), update User-Agent strings, and the `build-ipa.sh` default build number all say 0.3.4-alpha / 10.
- `RelayRemoval` order: vault restore (PokiApp.swift:27) → AppModel (PokiApp.swift:65) → LiveCore (`RelayRemoval.run`, LiveCore.swift:21). The vault no longer keeps relay keys, and `RelayRemoval.run` re-checks on every launch when relay defaults reappear.
- `LocalLinkKey.load` and `RelayRemoval.clean` share one `NSLock`; `AppCoreHost.signingKey` takes its own `keyLock` then the key lock (no reverse order anywhere), so no deadlock.