# e9-tests 审查报告

## 结论摘要

- 范围：`native/ios-app/PokiTests`（167 个 Swift 文件）、`native/ios/PokiCore/Tests`（34 个文件）、`muse/tests`（1 个文件），以及全仓测试配置（XcodeGen 工程、SwiftPM、package.json、muse/bin、.github/workflows）。
- 基线：`cefe12c`（分支 `pokimuse`，0.3.2-alpha）。只读审查，未修改任何源码。
- 结果：**P0 = 0，P1 = 2，P2 = 11**。
- 最重要的两条：
  1. iSH/Muse 沙盒没有任何端到端 guest 测试——所有沙盒测试停在策略、UI、路由和参数校验层，没有一个测试启动 guest 内核并执行命令；0.3.1/0.3.2 记录里真实发生的 `do_execve("/bin/sh")` 失败因此完全漏检。
  2. 合并后的 Python/Node 测试套件没有任何 CI 入口：`muse/tests` 唯一的 smoke 测试、根目录 50 个 Node 测试、agent 22 个、poki-cli 8 个、cf-relay 1 个都不被任何工作流执行。
- 另有：PokiUITests（11 个文件）从未运行；27 处墙钟断言；`LocalRunnerTests` 有一处负值转 `UInt64` 会 trap；测试里有 14 个游离 `Task`，以及一批跨 actor 的谓词等待闭包。

## 发现清单

### E9-F1 Muse/Linux 沙盒没有端到端 guest 测试
- 严重级别：P1
- 位置：native/ios-app/PokiTests/（全部沙盒测试）；对照 native/ios/PokiCore/Tests 无相关测试
- 证据：
  - `grep -r "LinuxSandbox\.shared|ISHShellExecutor|LinuxShellExecutor\.run" native/ios-app/PokiTests` 返回 **0 个匹配**：没有任何测试真正启动 guest 沙盒。
  - MuseSandboxToolsTests.swift:149-236 只通过 `MuseSandboxTools.perform` 传非法参数，断言在启动 guest 之前就被拒绝；MuseSandboxRuntimeTests.swift 与 MuseSandboxExecutionChainTests.swift 只测终端/分组展示。
  - SandboxCapabilityAccessTests.swift:229-267 的 shell 前置守卫测试跑的是**宿主** `/bin/sh`（:252 `DevicePrivilege.spawnAndWait(argv: ["/bin/sh", "-c", script], timeout: 5)`），不是 guest busybox。
  - LinuxSandboxHealthTests.swift:68-151 只测 `LinuxSandboxRecoveryPolicy` 纯函数与 sqlite 健康库；PokimuseSandboxTests.swift 是宿主文件沙盒的路径约束，不是 iSH guest。
  - docs/merge/IMPLEMENTATION-0.3.2-alpha.md:9,16 记录真机上 `do_execve("/bin/sh")` ENOENT/EACCES、0.3.1 的自愈探针本身也要 exec 该路径；:49 明确写「未执行/未验证：真机上修复后 Muse shell_execute 实际恢复的端到端验证」。
- 根因：沙盒测试全部在 host 侧替身或纯逻辑上，没有一条路径真正启动 iSH 内核、挂载 rootfs、经 fakefs 执行 `/bin/sh` 并检查 exit code。
- 影响面：Muse 模式全部 `shell_execute` 与 guest 文件路径；此类回归会在测试全绿的情况下发布（0.3.1 已发生）。
- 修复方案：新增 integration 测试：启动 `LinuxSandbox`，执行 `id -u` 断言 exit 0 且输出 `0`，读 `/etc/motd`，再经 `/var/poki/workspace` 写读一个文件；失败时导出 `ISHShellExecutor` 日志。把「沙盒可执行」设为发布阻断项。
- 验证方式：在 0.3.1 的路由代码上跑该测试应复现 `exit_code -1`，在 0.3.2 修复后通过。

### E9-F2 合并后端的测试套件没有被任何 CI 执行
- 严重级别：P1
- 位置：muse/bin/muse-smoke.sh:7；muse/tests/test_muse_smoke.py；package.json:12；agent/package.json:11；poki-cli/package.json:18；deploy/cf-relay/package.json:9；desktop/app/package.json:9；.github/workflows/pr-checks.yml:77
- 证据：
  - `.github` 下 grep `pytest`、`npm test`、`vitest`、`muse` 均为 **0 匹配**；pr-checks.yml:77 只跑 6 个指定的发布契约 Node 文件。
  - muse/README.md:46-61 记载了 `bash muse/bin/muse-smoke.sh` 的完整测试清单（relay/agent 启动、401/200、静态资源、token 脱敏、hub 4001），但没有任何工作流调用它。
  - 现有但未接线的规模：根 `test/` 50 个 `*.test.mjs`、agent 22 个、poki-cli 8 个、cf-relay 1 个、desktop/app 3 个、muse 1 个。
- 根因：CI 只接入了 iOS/Rust 与 6 个发布脚本契约测试；合并进来的 Python/Node 套件没有接线。
- 影响面：relay/agent 鉴权、MCP/HTTP、模型目录、发布脚本等路径的回归不会被合并流程发现。
- 修复方案：加一个 ubuntu job：`bash muse/bin/muse-smoke.sh`、`npm ci && npm test`、`npm --prefix agent ci && npm test --prefix agent`、`npm --prefix poki-cli test`、`npm --prefix deploy/cf-relay ci && npm --prefix deploy/cf-relay test`；对 Windows 不友好的 muse 测试显式标注仅 WSL/Linux。
- 验证方式：CI 日志里出现各套件的通过计数；故意破坏一个被覆盖的函数应使 job 变红。

### E9-F3 PokiUITests 从未被任何工作流执行
- 严重级别：P2
- 位置：native/ios-app/project-base.yml:249；.github/workflows/ios-app.yml:359-362；native/ios-app/PokiUITests/*.swift（11 个文件）
- 证据：scheme 的 test action 同时包含 `PokiTests` 与 `PokiUITests`（project-base.yml:249），但唯一一次 `xcodebuild test` 带 `-only-testing:PokiTests`（ios-app.yml:361）；`.github` 下 grep `PokiUITests` 为 0；docs/merge/IMPLEMENTATION-0.3.2-alpha.md:49 记录 PokiUITests 未跑。
- 根因：UI 测试目标存在，但没有任何执行入口。
- 影响面：记忆编辑、输入框、模型选择、Muse 状态栏/终端、语音设置、衣柜分类等纯 UI 流程没有自动化保障（MuseSandboxLiveUITests.swift 等已写出，却从不运行）。
- 修复方案：新增 simulator job 跑 `-only-testing:PokiUITests`（可只在 manual/nightly），或在 README 明确其为手工测试并移出 scheme。
- 验证方式：CI 报告里出现 UI 测试的 Executed 计数。

### E9-F4 27 处墙钟时间断言在共享 runner 上不稳定
- 严重级别：P2
- 位置：最紧的：native/ios/PokiCore/Tests/PokiCoreTests/PerformanceContractTests.swift:178（35 ms）、:303（350 ms）、:623（750 ms）；native/ios-app/PokiTests/LaunchWatchdogTests.swift:226（250 ms）、:227（1.5 s）、:259（100 ms）；LaunchWatchdogBaselineTests.swift:94（150 ms）；ProbeTests.swift:37（300 ms）；MacSimulationWaitTests.swift:21,37（350 ms）；LiveActivityTests.swift:1148,1166（900 ms）；LookDoTests.swift:901,932,1087,2334；HumanizeTests.swift:111；QuestionNoticeAsyncTests.swift:16；AppNamesTests.swift:276；LocalRunnerTests.swift:70,101,122；SoakTests.swift:134 等
- 证据：都是 `ContinuousClock.now`/`systemUptime` 前后差值对固定阈值断言，运行在共享 macOS runner 与模拟器上。
- 根因：用墙钟时间做正确性断言，没有考虑调度抖动、模拟器负载和并发 CI。
- 影响面：随机红灯、重跑后通过，最终被忽略。
- 修复方案：阈值放宽 5-10 倍，或改为事件顺序/调用次数断言；必须保留的性能契约用 `measure(metrics:)` 或显式环境开关。
- 验证方式：同一提交在负载下重复运行 10 次应稳定通过。

### E9-F5 LocalRunnerTests 负值转 UInt64 会运行时 trap
- 严重级别：P2
- 位置：native/ios/PokiCore/Tests/PokiCoreTests/LocalRunnerTests.swift:102
- 证据：`try await Task.sleep(nanoseconds: UInt64((answers - now() + 1) * 1_000_000_000))`。循环条件只保证进入循环时 `now() < answers - 2`，而循环体里一次 tap 自己允许最慢 4.5 s（:101 的断言）再加 0.5 s 睡眠（:97），`now()` 可以超过 `answers + 1`；此时 Double 为负，`UInt64(_:)` 运行时 trap，整个测试进程崩溃。
- 根因：没有钳制下界；同仓 LookDoTests.swift:1479 已用 `UInt64(max(0, seconds) * 1e9)` 防过同样的问题。
- 影响面：慢机器/模拟器上随机崩溃并中断整个测试进程。
- 修复方案：`let remaining = max(0.2, answers - now() + 1); try await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))`。
- 验证方式：把 action cap 调大或注入慢 tap 复现 trap；修复后正常结束。

### E9-F6 测试中的游离 Task：既不 await 也不 cancel
- 严重级别：P2
- 位置：native/ios/PokiCore/Tests/PokiCoreTests/CoreTests.swift:1457、1715、1744、1942、2141、2245、2260；FaultTests.swift:113、189、1263；PokiFrontTests.swift:17；native/ios-app/PokiTests/LoopbackRecoveryTests.swift:143；ChatHarnessTests.swift:2388、2424、4783
- 证据：`Task { for await e in core.events { events.update { $0.append(e) } } }` 没有保存句柄；对照同一仓库里正确写法 FaultTests.swift:12-13 与 CoreTests.swift:2056-2057 都有 `defer { ... .cancel() }`。`defer { Task { await gate.release() } }`（ChatHarnessTests:2388、2424）与 `defer { Task { ... app.runTool ... } }`（:4783）同样是即发即忘。LoopbackRecoveryTests:143 的 Task 在测试结束后仍会执行 `f.answer(true)`、`f.returnConnected()` 和 `XCTAssert...`。
- 根因：测试里把非结构化并发当成 fire-and-forget 使用。
- 影响面：Task 及其捕获的 core/model/fixture 一直存活到进程结束；后一个测试的断言可能记到前一个已结束的测试上；事件收集器被串写；长套件内存增长。
- 修复方案：保存句柄并 `defer { task.cancel() }`；defer 里的清理改为 `addTeardownBlock` 并 await，或直接 `await gate.release()`。
- 验证方式：用 deinit 探针或 `-parallel-testing-enabled` 跑，观察断言归属与进程任务数。

### E9-F7 谓词等待闭包没有 actor 隔离，却读取 @MainActor 状态
- 严重级别：P2
- 位置：VoiceTestSupport.swift:23-25（`waitForCondition`）；AppModelTests.swift:664-668；LaunchWatchdogTests.swift:189-193；IdleReturnTests.swift:66-70；谓词里的 `MainActor.assumeIsolated`：ChatHarnessTests.swift:922-924、HealthRelayLoopbackTests.swift:110-112、150-154、749-754；读取 @MainActor 状态的调用点：VoiceModelTests.swift:779、3911；VoiceAudioLifecycleTests.swift:390、697；VoiceUtteranceGoalTests.swift:295
- 证据：`@escaping () -> Bool` 没有 actor 隔离，`XCTNSPredicateExpectation` 在内部线程周期性求值；闭包直接读 `model`、`voice`、`h.link` 等 @MainActor 状态。`MainActor.assumeIsolated` 一旦不在主 actor 上求值就是 `fatalError`。
- 根因：用谓词轮询代替主 actor 上的 async 轮询。
- 影响面：数据竞争（读侧无同步）、随机崩溃、超时抖动。
- 修复方案：写一个 `@MainActor func waitFor(timeout:_ condition:) async`，内部 `while !condition() { try? await Task.sleep(...) }`（TestWindowHost.settleAsync 已是这种写法），或先把状态快照成 Sendable 值再判断。
- 验证方式：开启 Strict Concurrency/TSAN 跑 PokiTests 观察相关告警。

### E9-F8 ModelServerStub 的静态状态一半加锁、一半裸写
- 严重级别：P2
- 位置：native/ios-app/PokiTests/TestSupport/TestHTTPStubs.swift:96-123
- 证据：`answer`/`failure`/`responder`/`additionalHosts` 声明为 `nonisolated(unsafe)`；`clear()`（:105-113）与读端（:135-136、:143-152）都用 `lock`，但 `withStub` 在 :122-124 直接赋值 `Self.additionalHosts = additionalHosts`、`Self.answer = answer`、`Self.responder = responder`，不持锁。
- 根因：同一组变量一半加锁一半不加。
- 影响面：测试线程写与 URLSession 线程读之间的数据竞争；TSAN 直接报错；上一测试的残留 responder 可能影响下一测试。
- 修复方案：所有读写统一走 lock，或改成不可变配置对象在 register 时一次性传入。
- 验证方式：TSAN 运行相关测试。

### E9-F9 BearClipsTests 用 try! 与强解包，且一次模拟 120 万帧
- 严重级别：P2
- 位置：native/ios-app/PokiTests/BearClipsTests.swift:8、73、78
- 证据：`private let clips = try! BearClips(json: ...)`；:78 `(starts.last! - starts.first!) / Double(starts.count - 1)` 在无 blink 或只有一个 blink 时崩溃；:73 `for frame in 0..<(20_000 * 60)` 是 120 万次模拟。
- 根因：测试夹具用 try!/强解包，并用超长时间轴验证统计性质。
- 影响面：夹具一坏就整个测试进程崩溃，其它测试一起中断；120 万帧循环拖慢套件。
- 修复方案：`try XCTUnwrap` 放进 throwing setUp；先 `XCTAssertGreaterThan(starts.count, 100)` 再取首尾；缩短时长或降低帧率。
- 验证方式：把 JSON 改成非法，应得到单条失败而不是进程崩溃。

### E9-F10 AppLogSnapshotsTests 在 async 测试里用信号量阻塞协作线程
- 严重级别：P2
- 位置：native/ios-app/PokiTests/AppLogSnapshotsTests.swift:18-35
- 证据：async 测试里 `oldStarted.wait(timeout: .now() + 5)`（:33）阻塞协作线程最多 5 s，writer 回调里 `newWritten.wait(timeout: .now() + 1)`（:27）再阻塞 1 s。
- 根因：用 DispatchSemaphore 在 async 上下文里做跨队列同步。
- 影响面：协作线程池被占满时死锁或超时抖动。
- 修复方案：改用 continuation/expectation 的 async 版本，或把测试改成同步 XCTest 方法。
- 验证方式：在并发度受限的运行器上重复跑。

### E9-F11 sessionTiming 门控测试永远不会运行
- 严重级别：P2
- 位置：native/ios-app/PokiTests/AppModelTests.swift:2248-2249
- 证据：`XCTSkipUnless(UserDefaults.standard.bool(forKey: "sessionTiming"), "explicit simulator timing run only")`；全仓 grep `sessionTiming` 只命中本文件，没有任何脚本或 CI 设置该 key（对照 `passcodeFallbackGate` 有 native/ios-app/scripts/passcode-fallback-tests.sh:57）。
- 根因：门控键没有配套运行入口。
- 影响面：首屏输入时延回归测试永远不会执行，却看起来存在。
- 修复方案：补一个 runner 脚本设置 `-sessionTiming YES -sessionTimingEntry ...`，或在 README 记录手工命令；否则从 PokiTests 移出，避免误以为有覆盖。
- 验证方式：按脚本启动后该测试出现在 Executed 里。

### E9-F12 app-tests.sh 硬编码 300 秒总超时且无法筛选测试
- 严重级别：P2
- 位置：native/ios-app/scripts/app-tests.sh:30
- 证据：`timeout 300 xcrun simctl launch ...`。整个 PokiTests 套件有 167 个文件，其中 AppModelTests.swift:2271、2304 等单个测试就有 60 s 的 fulfillment 超时，ChatHarnessTests、LiveActivityTests、LocalRunnerTests 里还有大量 5-20 s 的真实等待；脚本也不透传 `-only-testing` 参数。
- 根因：固定总超时，没有考虑套件规模或子集运行。
- 影响面：跑全集时很可能被 SIGTERM 截断，表现为「测试失败」而不是「超时」，只有日志尾部能看出。
- 修复方案：超时改为参数/环境变量（默认更大，如 1800），并把额外参数透传给 `simctl launch`，便于只跑子集。
- 验证方式：跑一次全集记录实际耗时。

### E9-F13 withDeadline/ResumeOnce 只有超时路径测试
- 严重级别：P2
- 位置：native/ios/PokiCore/Sources/PokiCore/Deadline.swift:12-47；native/ios/PokiCore/Tests/PokiCoreTests/CoreTests.swift:34-43
- 证据：唯一测试只覆盖超时路径，且操作是一个忽略取消的死循环（`hang()`）；没有成功路径测试，也没有「操作完成与超时同时发生」的竞态测试，而 `ResumeOnce`（Deadline.swift:12）的全部意义就是这种去重。全仓测试 grep `ResumeOnce` 为 0。
- 根因：只测了最容易复现的分支。
- 影响面：`ResumeOnce` 双重 resume 或丢结果的回归不会被发现（双重 resume 会直接崩，丢结果会挂起）。
- 修复方案：新增两个测试：成功返回值；用受控 continuation 让操作在 timeoutTask 唤醒的同一时刻完成，断言恰好一次 resume 且返回正确结果。
- 验证方式：故意去掉 ResumeOnce 的去重应导致双重 resume 崩溃。

## 可优化点（非 bug）

- **重复的 waitFor 实现**：AppModelTests.swift:664、LaunchWatchdogTests.swift:189、IdleReturnTests.swift:66、VoiceTestSupport.swift:23 各自实现一遍谓词等待，可合并成一个 @MainActor 的 async helper（同时解决 E9-F7）。
- **用假时钟替代真实 sleep**：PokiTests 里有 199 处 sleep；VoiceTestSupport 已提供 FakeTime/ControllableSleep。LocalRunnerTests 单个文件就有 :71（6 s）、:73（2.5 s）、:102（最长 16 s）、:145（9 s）、:161（6/10 s）的真实等待，整包耗时大头在这类测试。
- **eventually 每 10 ms 忙轮询**：native/ios/PokiCore/Tests/PokiCoreTests/Fakes.swift:231-235 可用 AsyncStream/continuation 代替轮询。
- **巨型测试文件**：ChatHarnessTests.swift 325 KB、VoiceModelTests.swift 301 KB、AppModelTests.swift 167 KB、FastVoiceEndToEndTests.swift 181 KB、GeminiVoiceTests.swift 166 KB。按功能拆分可显著缩短单文件编译与检索成本，也更容易发现重复。
- **muse/tests 的可移植性与隔离**：:32-35 的 `free_port()` 有 TOCTOU，可让服务端绑定端口 0 再读实际端口；测试依赖 bash/POSIX（`os.killpg`），没有 `pytest.ini`/`conftest.py` 或跳过标记；`base_env`（:79-96）只清 4 个 MUSE_* 变量，宿主上的其它 MUSE_* 环境变量会影响结果。
- **IsolatedDefaultsSuite.init 用 `UserDefaults()` 调 removePersistentDomain**：TestStorageSupport.swift:41，语义上容易误解，建议用 `.standard` 或直接省略（suite 名是新的 UUID）。
- **AppNameTests 覆盖有限**：docs/merge/AUDIT-0.3.2-FIX-2026-12-20.md:54 已指出；可加三语 CFBundleDisplayName 与主屏名的断言，而不只是静态字符串。

## 跨范围线索（交给全局审计）

- **发布门槛**：docs/merge/IMPLEMENTATION-0.3.2-alpha.md:49 明确记录发布前未跑 iOS Simulator/真机 XCTest 与 PokiUITests；这是发布流程层面的验证门槛问题（同文档 :41 也把「沙盒真机可执行」列为阻断未验证项）。
- **BGTask 生命周期无测试**：native/ios-app/Poki/Runtime/BackgroundRefresh.swift:22-40 的注册、过期处理、`task.setTaskCompleted` 无法在单元测试里驱动；其中 `task.expirationHandler = { work.cancel() }` 在创建 Task 之后才赋值，属于产品侧并发细节。
- **上游测试未接入**：third_party/nanoMuse 自带 126 个 pytest 文件（docs/merge/nanomuse-analysis.md:18），合并层没有把它们接入任何运行；是否需要在上游目录跑，交给全局审计。
- **OpenAIStub 静态状态无锁**：native/ios-app/PokiTests/VoiceTestSupport.swift:189-200（`session`、`responsesReply`）与 E9-F8 同类，影响 voice 测试稳定性。
- **PokiCore 包注释声称可在 Linux 构建测试**：native/ios/PokiCore/Package.swift:2-3；但 PathTests/LookDoTests 的关键路径是 `os(macOS)` 才编译（PathTests.swift:2、LookDoTests.swift:322 等），Linux 上会静默少跑这些测试。
