# e8-build 审查报告

## 结论摘要

- 审查范围：`native/ios-app/Poki/Updates`、Settings/About、`tools/pokimuse-build`、`native/ios-app/project*.yml`、`Shared/Localizable.xcstrings` 与 `Poki/InfoPlist.xcstrings`、`native/ios-app/scripts`、`VERSION`、`docs/releases`。
- 结论：**P0 = 0，P1 = 1，P2 = 16**（共 17 条）；另有若干可优化点与跨范围线索。
- 更新中心的核心防护设计是扎实的：同源校验、强制 SHA-256、路径白名单、HTTPS 主机白名单与重定向守卫都有对应实现和测试。
- 主要问题集中在：WSL 构建元数据不可信（E8-F1）、下载器生命周期与主线程校验（E8-F2/E8-F9）、版本单一事实源缺失（E8-F4），以及更新 UI 的本地化与资产管线（E8-F6/E8-F7）。
- 已对 `dist/PokiMuse-0.3.2-alpha.ipa` 做只读解包核对：Provider/Connector 图标不在 Assets.car，widget 扩展没有 Assets.car。

## 发现清单

### E8-F1 launcher fallback 在第二次构建起被误报为 real，且 fallback 静态库不会随源码重建
- 严重级别：P1
- 位置：tools/pokimuse-build/build-ipa.sh:57-65（对照 tools/pokimuse-build/README.md:35）
- 证据：
  ```
  57: LAUNCHER_LIB="native/launcher/target/aarch64-apple-ios/release/libpoki_launcher.a"
  58: LAUNCHER_KIND="real"
  59: if [ ! -f "$LAUNCHER_LIB" ]; then
  60:   LAUNCHER_KIND="fallback"
  62:   "$CLANG" -c tools/pokimuse-build/stubs/poki_launcher_stub.c ...
  63:   "$AR" --format=darwin rcs "$LAUNCHER_LIB" "$BUILD_ROOT/launcher_stub.o"
  64:   echo "note: using PokiLauncher fallback; ..."
  65: fi
  ```
  第一次没有真实库时会写入 stub 并标记 fallback；第二次该文件已存在，`[ ! -f ]` 为假，`LAUNCHER_KIND` 保持初始值 `real`。同一逻辑下 stub 源文件（tools/pokimuse-build/stubs/poki_launcher_stub.c）或头文件变化也不会重新编译。
- 根因：用“文件是否存在”代替“文件是否为真实产物”，并把 fallback 产物写进真实产物的路径。
- 影响面：`BUILD-INFO.json` 的 launcher 字段、更新中心的构建信息、发布说明里的“自动化可用”判断都会失真；依赖 Rust launcher 的自动化/签名在真机上失败却无人察觉。Codex Voice 的同类判断用“>1MB”启发式（build-ipa.sh:47-56），真实库小于 1MB 时也会误标 fallback。
- 修复方案：fallback 编到独立路径（如 build/fallback/），按 real/fallback 选择链接搜索路径；或用标记文件/符号探测判定；无论如何每次构建都重新编译 fallback。
- 验证方式：连续跑两次 build-ipa.sh，第二次的 dist/BUILD-INFO.json 仍应为 launcher=fallback；修改 stub 源文件后产物哈希应变化。

### E8-F2 下载器的 URLSession 强引用 delegate 形成循环，deinit 永不执行；注入 session 时又会误关别人的会话
- 严重级别：P2
- 位置：native/ios-app/Poki/Updates/PokimuseUpdateDownloader.swift:108-128
- 证据：init 中 `self.session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)`（122 行）；deinit 中 `session?.invalidateAndCancel()`（126-128 行）。在 Updates 范围内 grep 只有这一处 invalidate。
- 根因：URLSession 在显式 invalidate 之前强引用 delegate；downloader 又强引用 session，形成环，deinit 不可达。
- 影响面：每次创建 PokimuseUpdatesModel 都会泄漏一个 downloader + URLSession + OperationQueue；离开更新页面后未完成的下载仍在旧会话里继续，用户无法暂停/取消，也无法从 UI 看到。若外部传入 session（init 参数），downloader 析构时反而会把共享 session 整个 invalidateAndCancel。
- 修复方案：只对自建 session 负责；提供显式 `finish()`/`invalidate()` 由 model 在生命周期结束时调用（或使用弱 delegate 代理对象）；外部注入的 session 不得在 deinit 中失效。
- 验证方式：用 Instruments/Leaks 观察 About 页反复进入退出后 PokimuseIPADownloader 实例数应回落；注入共享 session 后释放 downloader，session 仍应可用。

### E8-F3 @State 初始值每次 view init 都构造一个重量级 PokimuseUpdatesModel（磁盘 IO + URLSession）
- 严重级别：P2
- 位置：native/ios-app/Poki/Chat/PokiDetailsView.swift:1090；native/ios-app/Poki/Updates/PokimuseUpdatesView.swift:272-278
- 证据：`@State private var updatesModel = PokimuseUpdatesModel()`；model init（PokimuseUpdatesModel.swift:45-66）会创建 downloader（URLSession）、读取 Documents/Updates、恢复 .partial 会话。
- 根因：@State 只保留第一次的值，但默认值表达式在每次 struct 初始化时都会求值；SwiftUI 会频繁重建 view 值。
- 影响面：About 页每次重建都做一次目录扫描和 URLSession 创建；与 E8-F2 叠加时每次泄漏一个会话。冷启动/低端机上有可感知卡顿。
- 修复方案：让 model 的构造变轻（lazy 初始化 downloader/磁盘状态），或用 `@State private var updatesModel: PokimuseUpdatesModel?` 在 `.task` 中创建一次。
- 验证方式：在 init 里加日志，反复触发 About 视图更新，日志应只出现一次。

### E8-F4 版本号有 5+ 处独立来源，User-Agent 三处硬编码，构建号有三套方案
- 严重级别：P2
- 位置：native/ios-app/VERSION:1；native/ios-app/project-base.yml:25-26；tools/pokimuse-build/build-ipa.sh:9,74；native/ios-app/Poki/Updates/PokimuseUpdateService.swift:135；native/ios-app/Poki/Updates/PokimuseUpdateDownloader.swift:454,487
- 证据：VERSION=0.3.2-alpha；project-base `MARKETING_VERSION: "0.3.2-alpha"`、`CURRENT_PROJECT_VERSION: "8"`；build-ipa 默认 `${POKIMUSE_BUILD_NUMBER:-8}`；三处 UA `PokiMuse-Updates/0.3.2-alpha (iOS)`；CI 用 GITHUB_RUN_NUMBER（.github/actions/build-ipa/action.yml:194），cut-release 用提交数（cut-release.sh:28）。docs/releases/0.3.2-alpha.md:17 把“User-Agent 同步”列为手工更新项。
- 根因：没有单一事实源，也没有构建期校验。
- 影响面：升版本时容易漏改 UA/工程配置，导致 About 显示版本、BUILD-INFO、UA、更新比较不一致；不同构建路径的 build 号不可比，更新中心可能误判“有新版本/已最新”。
- 修复方案：以 VERSION 为唯一源，用脚本生成 project 设置与 UA（UA 直接读 Bundle 版本），并在 build-ipa.sh 里断言 Info.plist 的 version/build 与 VERSION/POKIMUSE_BUILD_NUMBER 一致。
- 验证方式：改 VERSION 后不手工改其他文件，构建出的 Info.plist/BUILD-INFO/UA 应全部一致。

### E8-F5 What’s New 目录仍是上游 0.5.0，与当前 0.3.2-alpha 永不匹配，About 入口和升级弹窗实际失效
- 严重级别：P2
- 位置：native/ios-app/Poki/App/WhatsNew.swift:37-38,183-190；native/ios-app/Poki/Chat/PokiDetailsView.swift:1095-1097,1129-1142；native/ios-app/PokiTests/WhatsNewDecisionTests.swift:286
- 证据：`static let current = WhatsNewRelease(version: "0.5.0", ...)`；`release(for:)` 要求 `normalized == catalog.version`；About 的 matchingRelease 用 `model.signer.installedVersion`（CFBundleShortVersionString=0.3.2-alpha）。测试还断言 `catalog.version == "0.5.0"`。
- 根因：合并时保留了上游 Poki 0.5.0 的 catalog，没有随 PokiMuse 版本更新。
- 影响面：About 的 What’s New 行永远不显示；升级后的 What’s New 弹窗永远不出现；用 `-pokiScreen whatsNew` 或 PokiApp.swift:412 的兜底 `?? WhatsNewCatalog.current` 会展示与 0.3.2 无关的 0.5.0 内容。
- 修复方案：每个版本更新 catalog（或从 docs/releases 生成），并加测试断言 catalog.version == VERSION。
- 验证方式：安装 0.3.2-alpha 后 About 应出现 What’s New 行，且内容与 docs/releases/0.3.2-alpha.md 一致。

### E8-F6 WSL 资产管线缺少 Provider/Connector 图标与 Live Activity 小熊，构建出的 IPA 里这些图片不存在（已对 0.3.2 IPA 验证）
- 严重级别：P2
- 位置：tools/pokimuse-build/make-assets-linux.py:30-75；tools/pokimuse-build/make-assets-fallback.py:14-30；native/ios-app/scripts/make-assets.sh:33-93,127-132；native/ios-app/project-base.yml:37-42；native/ios-app/Poki/Connectors/Connectors.swift:56-74；native/ios-app/Poki/Chat/PokiDetailsView.swift:1571-1579；native/ios-app/Shared/ActivityFace.swift:8-11
- 证据：Linux/fallback 脚本只生成 AppIcon、AccentColor、PokiIcon、Bear 与 Widget AppIcon；macOS 脚本还生成 Provider-*、Connector-*、Proxy-*、ActivityBear-*、Launch* 并写入 widget catalog。对 dist/PokiMuse-0.3.2-alpha.ipa 用 Python zipfile 读取 Payload/Poki.app/Assets.car，按 Latin1 和 UTF-16LE 搜索 `Provider-anthropic`、`Provider-openai`、`Connector-github`、`Connector-notion` 均为 False（同一方法能找到 `Bear`、`AppIcon`、`PokiIcon`）；IPA 中无 Provider-/Connector- 命名的条目（只有 anthropic.svg 等散装文件）；PokiWidgets.appex 内没有 Assets.car，也没有 ActivityBear-*.png。
- 根因：为了无 Xcode 的 Linux 构建重写了资产生成，但只覆盖了主图标，未移植其余 imageset；project-base 又把 ConnectorIcons 排除出 target。
- 影响面：连接器列表/详情退化为 SF Symbol，模型提供方 logo 空白；Live Activity/Dynamic Island 的小熊图片在 widget 扩展里为空（核心可见功能）；启动 wordmark 等也缺失。散装的 Provider SVG 被白白打进包。
- 修复方案：把 make-assets.sh 的 imageset 生成逻辑移植到 Linux（或提交预生成的 catalog / 在 fallback 中复制），并把 ProviderIcons 从 target 资源中排除；为 widget 生成 Bear/ActivityBear 资源。
- 验证方式：解包 IPA，app 与 appex 的 Assets.car 应包含 Provider-anthropic、Connector-github、ActivityBear-ready；或在模拟器打开 Live Activity 预览与连接器页面目视检查。

### E8-F7 更新中心/历史详情全部使用 Text(verbatim:) 硬编码中文，英文与繁体中文用户看到中文
- 严重级别：P2
- 位置：native/ios-app/Poki/Updates/PokimuseUpdatesView.swift（72 处 Text(verbatim:)）；native/ios-app/Poki/Updates/PokimuseStoredUpdateDetailView.swift（20 处）；native/ios-app/Poki/Updates/PokimuseRelease.swift:77-79,395-399；PokimuseUpdatesModel.swift:191,195,209,284,303,321,331,341；PokimuseUpdateService.swift:35-40,78-79,94-99
- 证据：`Text(verbatim: "检查更新")`、`Text(verbatim: "可用更新")`、`Text(verbatim: "历史版本")` 等；project-base.yml:66 声明 en/zh-Hans/zh-Hant，且三个语言的翻译完整（我检查了 3152 条 Localizable 条目，除 shouldTranslate=false 的 `Dream` 外无缺口）。
- 根因：更新模块从上游中文界面移植时没有迁移到 String Catalog。
- 影响面：About 页在英文/繁体环境下中英混排；更新错误、暂停、校验、历史版本详情等关键路径不可本地化。
- 修复方案：把这些字符串加入 Shared/Localizable.xcstrings（en/zh-Hans/zh-Hant），用 String(localized:) 替换 Text(verbatim:)。
- 验证方式：切换系统语言为 en 与 zh-Hant，About/更新中心无中文残留。

### E8-F8 BUILD-INFO 以 source://tag 为键永久缓存，同一 Release 重新上传后不会刷新
- 严重级别：P2
- 位置：native/ios-app/Poki/Updates/PokimuseUpdatesModel.swift:139-141,152,199-211；native/ios-app/Poki/Updates/PokimuseRelease.swift:45；对照 native/ios-app/PokiTests/PokimuseUpdatesTests.swift:729-732
- 证据：`guard buildInfos[release.id] == nil else { return }`；`id = "(source.rawValue)://(tag)"`；测试明确断言第二次 refresh 不再请求 BUILD-INFO。
- 根因：缓存键只含 tag/source，不含 asset URL、ETag 或修改时间。
- 影响面：发布者在同一 tag 下替换 IPA/BUILD-INFO（常见于热修）后，已运行过的 App 仍用旧 build/sha：更新状态显示旧 build，下载新 IPA 会被旧 SHA-256 拒绝，直到杀进程重启。
- 修复方案：手动“检查更新”时强制重取最新 release 的 BUILD-INFO（或按 asset URL+size+digest 缓存）；缓存条目随 release 资产变化失效。
- 验证方式：用 StubFetcher 模拟同 tag 第二次返回不同 BUILD-INFO，第二次 refresh 后 buildInfos 应更新。

### E8-F9 整包 SHA-256 校验在主线程同步执行，下载完成后界面会卡住；纯 Swift 实现还按 64 字节块分配数组
- 严重级别：P2
- 位置：native/ios-app/Poki/Updates/PokimuseUpdatesModel.swift:268-305；native/ios-app/Poki/Updates/PokimuseUpdateLibrary.swift:250；native/ios-app/Poki/Updates/PokimuseUpdateVerification.swift:96-120,136-146
- 证据：`apply(_:)`（@MainActor）在 .completed 时直接调用 completeTransfer，后者同步调用 library.store → PokimuseFileVerifier.verify → PokimuseSHA256.hexDigest(ofFileAt:)，逐块读完整 IPA。当前 IPA 约 82 MB。
- 根因：校验没有脱离主线程；哈希实现每个 64 字节块都新建 `[UInt32](repeating: 0, count: 64)` 和 `[UInt8]` 切片。
- 影响面：每次下载完成（以及“重试保存”）都会冻结 UI 数秒；后台切换/屏幕锁定期间更容易触发 watchdog；低端机更明显。
- 修复方案：在后台 actor/Task.detached 里做校验与移动（完成后回主线程更新状态）；Apple 平台用 CryptoKit SHA256，Linux 测试用现有实现；用 UnsafeBufferPointer 消除每块分配。
- 验证方式：对 82MB 文件测量 completeTransfer 的主线程占用应接近 0；用 Instruments Time Profiler 看校验在后台线程。

### E8-F10 PokimuseVersion 违反 Comparable 契约：1.2 与 1.2.0 比较相等但 == 为 false
- 严重级别：P2
- 位置：native/ios-app/Poki/Updates/PokimuseRelease.swift:298-300,346-378,380-382
- 证据：`struct PokimuseVersion: Equatable, ...` 的 == 由 components/prerelease 合成；compare 用 `max(components.count, ...)` 并把缺失分量补 0（347-351 行），所以 compare("1.2","1.2.0") == .orderedSame，而 == 为 false。
- 根因：Equatable 与 Comparable 两套实现不一致。
- 影响面：Set/Dictionary 会把语义相同的版本当成两个；XCTAssertEqual 之类断言行为反直觉；isNewerFirst 第 121 行 `a != b` 为真后 `a > b` 为假，会退化为按发布日期排序。
- 修复方案：在 init 中裁掉末尾 0 分量，或显式实现 `==` 为 `compare(other) == .orderedSame`。
- 验证方式：新增 XCTAssertEqual(PokimuseVersion(parsing: "1.2"), PokimuseVersion(parsing: "1.2.0"))。

### E8-F11 开始下载另一个版本会静默删除已暂停的续传数据或已校验待保存的 IPA
- 严重级别：P2
- 位置：native/ios-app/Poki/Updates/PokimuseUpdateDownloader.swift:162-166,197-200；native/ios-app/Poki/Updates/PokimuseUpdatesModel.swift:224-244；native/ios-app/Poki/Updates/PokimuseUpdatesView.swift:464-479
- 证据：start() 对 .paused/.failed/.completed 且 key 不同的旧传输执行 removeSavedResume(previousKey) 与 removeItem(stagingFileURL(previousKey))；model.download 只在 downloadSnapshot.isActive（仅 .downloading）时阻止另一个版本；其他 release 卡片仍显示“下载安装包”。
- 根因：单传输设计没有把“已有未完成/未保存传输”视为需要确认的状态。
- 影响面：用户暂停 A 后点 B，A 的断点被删；若 A 已下载并校验通过但保存失败（如磁盘满），点 B 会把已验证的 IPA 直接删掉，只能重新下载。
- 修复方案：在 start()/download() 里对已有 paused/failed/completed 传输弹确认或排队；completed 且 stagingURL 非空时必须先保存或显式丢弃。
- 验证方式：模拟 pause A → download B，.partial/A 文件应保留或先提示；模拟 store 失败 → download B，staging 文件不应被删除。

### E8-F12 cut-release.sh 仍按上游 Poki 的分支与 tag 方案工作，在本仓库会从已退役分支切出双 channel 的 tag
- 严重级别：P2
- 位置：native/ios-app/scripts/cut-release.sh:8,18,24,27-30
- 证据：默认 `ref="${2:-$remote/poki/ios-integration}"`；AGENTS.md:102 明确把 poki/ios-integration 列为 retired；version 直接取自 VERSION（0.3.2-alpha），再拼 `app-$version-$channel.$build`，得到 `app-0.3.2-alpha-alpha.N`，而 docs/release-channels.md:13 的 Alpha tag 是 `app-X.Y.Z-alpha.N`；第 24 行用 `git branch -r --contains | grep "^ *$remote/"`，非 origin 远端名会误判。
- 根因：脚本随上游 Poki 一起合入，未按 PokiMuse 的实际发布流程（v0.3.2-alpha tag）调整。
- 影响面：直接运行会从退役分支发布、生成与环境不一致的 tag，可能触发错误的 channel-release 流程；docs/releases 与实际 tag 继续分叉。
- 修复方案：默认 main/当前分支；从 VERSION 拆出 base version 与 channel；统一 tag 方案（vX.Y.Z-<channel> 或文档化的 app- 方案）；远端检查用 git ls-remote。
- 验证方式：DRY_RUN=1 时 tag 应为预期的单 channel 形式，ref 应为当前分支。

### E8-F13 build-ipa.sh 只写 dist/BUILD-INFO.json，而发布文档使用 dist/BUILD-INFO-<version>.json；版本化文件靠手工复制，仓库里的 BUILD-INFO.json 仍是 0.0.1
- 严重级别：P2
- 位置：tools/pokimuse-build/build-ipa.sh:147；tools/pokimuse-build/README.md:11；docs/releases/0.3.2-alpha.md:9；dist/BUILD-INFO.json:3-4
- 证据：脚本写入 `"$OUT_DIR/BUILD-INFO.json"`；README 写输出 `dist/BUILD-INFO.json`；发布说明引用 `dist/BUILD-INFO-0.3.2-alpha.json`；dist 里同时存在 0.3.2 的版本化文件和 0.0.1 的旧 BUILD-INFO.json。
- 根因：版本化命名是发布流程的手工步骤，没有脚本。
- 影响面：上传 Release 时容易拿错 manifest（旧 BUILD-INFO.json 与新 IPA 不匹配），或 IPA 与 BUILD-INFO 的 sha/size 不一致；更新中心会拒绝下载。
- 修复方案：build-ipa.sh 同时写 `BUILD-INFO.json` 与 `BUILD-INFO-$VERSION.json`（或只用版本化名），并校验两者与 IPA 的 sha/size 一致。
- 验证方式：构建后 dist/BUILD-INFO-0.3.2-alpha.json 的 size_bytes/sha256 应等于 IPA；旧 BUILD-INFO.json 不应再被发布。

### E8-F14 “可用更新”区块在已是最新或本地版本更新时仍然显示，并允许下载旧版本
- 严重级别：P2
- 位置：native/ios-app/Poki/Updates/PokimuseUpdatesView.swift:19-27（relation 在 44-50、124-138 计算）
- 证据：`if let latest = model.latestRelease { Section { PokimuseReleaseCard(...) } header: { Text(verbatim: "可用更新") } }`，没有用 relation 过滤；卡片里的下载按钮只判断 ipaAsset 与当前下载状态。
- 根因：最新版本列表与“是否有更新”是两套判断。
- 影响面：上面一行显示“已是最新版本/当前版本较新”，下面却写“可用更新”并提供旧 IPA 下载，容易误降级；历史版本已有回滚入口。
- 修复方案：仅在 relation == .updateAvailable 时显示该区块，或改标题为“最新发布”并在非更新状态隐藏下载按钮。
- 验证方式：安装 0.3.2-alpha、远端最新也是 0.3.2-alpha 时不应出现“可用更新”下载卡。

### E8-F15 Release IPA 使用 SWIFT_COMPILATION_MODE=incremental 构建，关闭 whole-module 优化并依赖增量缓存
- 严重级别：P2
- 位置：tools/pokimuse-build/build-ipa.sh:75（同时 15、41-42 复用 derived data）
- 证据：`SWIFT_COMPILATION_MODE=incremental` 直接传给 xcodebuild 的 Release 构建。
- 根因：为了构建速度覆盖了 Release 默认的 wholemodule。
- 影响面：发布 IPA 的运行性能/包大小不如 WMO；构建结果依赖 derived data 的增量状态，复现性变差（也是 const-values 重复问题的来源之一）。
- 修复方案：Release 不覆盖该设置（或显式 wholemodule）；CI/发布构建强制 clean derived data。
- 验证方式：对比 WMO 与 incremental 的二进制大小和启动/基准测试。

### E8-F16 历史文件名去重后缀被当成版本号解析（sidecar 丢失时）
- 严重级别：P2
- 位置：native/ios-app/Poki/Updates/PokimuseUpdateLibrary.swift:118-128,131-146,217-223
- 证据：uniqueFileName 生成 `PokiMuse-0.3.2-alpha-2.ipa`；parse(fileName:) 只剥离 `-buildN`，返回 version `0.3.2-alpha-2`；storedUpdates 在没有 sidecar 时使用该结果。
- 根因：解析函数不知道去重后缀的存在。
- 影响面：历史版本行显示错误版本；按版本比较/回滚时选错。
- 修复方案：解析前先剥掉末尾的 `-<digits>`（且仅当剩余部分仍以 PokiMuse- 开头），或把去重后缀改成可识别格式并在解析时处理。
- 验证方式：新增 parse("PokiMuse-0.3.2-alpha-2.ipa") == ("0.3.2-alpha", nil) 的测试。

### E8-F17 PokimuseUpdateDownloader.retry() 的 else 分支不可达；expectedAssetURL 为空时“重试”无任何效果
- 严重级别：P2
- 位置：native/ios-app/Poki/Updates/PokimuseUpdateDownloader.swift:268-279
- 证据：
  ```
  let hasExpected = expectedAssetURL != nil
  let url = expectedAssetURL
  ...
  if hasExpected { resume() } else if let url { start(assetURL: url, suggestedFileName: name) }
  ```
  hasExpected == false 蕴含 url == nil，所以 else if 永远不执行。start() 在 URL 被策略拦截时只设置 snapshot.assetURL（142-147 行），expectedAssetURL 为 nil；此时 failedView 的“重试”按钮调用 retry()，什么也不做。
- 根因：同一条件判断了两次。
- 影响面：被拦截 URL 的失败状态无法通过重试恢复，按钮看似失效。
- 修复方案：用 snapshot.assetURL 作为回退，或在 expectedAssetURL 为空时直接重新 start(snapshot.assetURL)。
- 验证方式：单元测试构造 blockedURL 失败快照，调用 retry() 应重新进入 start 或给出明确错误。

## 可优化点（非 bug）

1. **版本正则每次调用都重新编译**：PokimuseRelease.swift:329-339 的 NSRegularExpression 在每次 PokimuseVersion(parsing:) 时创建，而 PokimuseRelease.version 是计算属性（52-55），更新页一次渲染会调用多次。改成 static let 缓存。
2. **ByteCountFormatter 每次调用都新建**：PokimuseUpdatesView.swift:803-815；进度回调可能每秒多次。缓存一个 formatter。
3. **BUILD-INFO 等待用 50ms 轮询**：PokimuseUpdatesModel.swift:153-158、204-206。改成共享 Task 或 continuation。
4. **下载器没有单元测试**：PokiTests/PokimuseUpdatesTests.swift 覆盖解析/版本/校验/库，但没有任何 PokimuseIPADownloader 的测试（grep 0 命中）。续传/重启/暂停是最复杂的状态机，建议注入 session 或抽出状态机测试。
5. **App Intents 后处理对无 intent 的扩展会硬失败**：appintents_metadata.py:86 在没有任何 const-values 时 return 1，:119-120 要求 actions 非空；ensure-appintents-metadata.sh:73,87 在 set -e 下会中断整个构建。新增一个没有 App Intents 的扩展就会构建失败，建议跳过并打印说明。
6. **App Intents 中间目录全局共享**：ensure-appintents-metadata.sh:70-72 使用 build/pokimuse-intents；并行构建会互相覆盖 `<module>.SwiftConstValuesFileList` 与 .filtered，建议用 mktemp。
7. **构建脚本硬编码工具链路径**：build-ipa.sh:19、45-46 写死 llvm-18、~/ios-shim/bin/clang、/usr/local/bin；换 LLVM 版本或没有 ios-shim 的机器直接失败。建议从 PATH 解析并给出明确报错。
8. **make-assets-linux.py 每次重写已提交的 appicon/ 目录**：47-51 行；构建会脏化工作树，不同 Pillow 版本生成的 PNG 字节也不同，影响可复现性。建议默认写 build/，显式 --update-fallback 才更新提交副本。
9. **CFBundleLocalizations 硬编码**：project-base.yml:66,225；新增语言时容易漏改。建议从 xcstrings 生成或加检查。
10. **发布列表与 BUILD-INFO 没有 HTTP 缓存/条件请求**：PokimuseUpdateService.swift:127-152 每次打开 About 都全量请求；GitHub 匿名 API 有速率限制。可用 ETag/If-None-Match 与本地缓存。
11. **restoreSavedSession 只恢复一条记录且不清理**：PokimuseUpdateDownloader.swift:329-356；多个 .partial 记录会长期占用磁盘，建议清理过期项。
12. **probe 失败不自动回退到重下**：PokimuseUpdateDownloader.swift:395-445；HEAD 返回 405/403 时用户只能取消。
13. **storedUpdates 不合并 sidecar 与文件名信息**：PokimuseUpdateLibrary.swift:213-223；sidecar 缺 version/build 时会丢掉文件名里可解析的信息。
14. **独立更新页 PokimuseUpdatesView 已是死代码**：PokimuseUpdatesView.swift:269-311 只被注释和 preview 使用（grep 只找到定义），与 About 内嵌 sections 重复，建议删除或让 About 也走它。
15. **备注每次访问都重新解析 Markdown**：PokimuseRelease.swift:65-66 与 PokimuseUpdateLibrary.swift:47 的 noteBlocks 是计算属性，长 release body 会反复解析。
16. **About 当前版本行不显示 build**：PokiDetailsView.swift:1117-1125 只显示 installedVersion，而更新判断依赖 build；用户无法在 About 看到 build 号。
17. **GNU timeout 依赖**：app-tests.sh:30、automation-startup-tests.sh:22、auto-unlock-deletion-tests.sh:22、passcode-fallback-tests.sh:55；stock macOS 没有 timeout，建议检测 gtimeout 或自带超时逻辑。
18. **Gitee 主源缺少校验信息时没有切换 GitHub 的入口**：PokimuseUpdateService.swift:172-206 只按 feed 回退，PokimuseUpdatesModel.swift:189-222 会因为缺少 SHA 拒绝下载；如果 GitHub 同一 Release 完整，用户无法选择。建议按 release 回退或提供来源选择。

## 跨范围线索（交给全局审计）

- **版本叙事不一致**：AGENTS.md 说 iOS App 目标是 0.5.0（native/ios-app/VERSION），实际 VERSION=0.3.2-alpha，WhatsNew catalog 也是 0.5.0。请全局审计确认以哪个为准。
- **标识符双轨**：project-base.yml:22-23 的 bundle id/app group 是 io.github.stitchcc626.pokimuse，但 URL name、Keychain service、队列名等大量使用 nz.zheha.poki（project-base.yml:100-101、RelayIdentity.swift:241、ModelKeys.swift:332）。身份/迁移审计请判断是否有意保留。
- **ATS 例外域写成 CIDR**：project-base.yml:111-118 的 NSExceptionDomains 键是 "100.64.0.0/10"；ATS 的 exception domain 通常是域名，网络审计请确认 Tailscale/CGNAT 的 HTTP 是否真的被覆盖。
- **UIBackgroundModes 含 screen-capture**：project-base.yml:87；请确认该值在目标 iOS 版本是否合法，还是应删除。
- **App Intents 元数据在 xcodebuild 之后直接改 bundle**：build-ipa.sh:112-133；当前无签名所以没问题，一旦启用签名会使签名失效，签名流程审计请留意。
- **dist/ 大二进制入库**：dist/PokiMuse-*.ipa 与 BUILD-INFO 都被 git 跟踪（git ls-files dist），仓库体积持续增长；全局审计可决定是否迁移到 Release-only。
- **ProviderIcons 散装 SVG 被打进包**：project-base.yml:37-42 只排除了 ConnectorIcons，ProviderIcons 作为资源进入 IPA 但代码按 Provider-* 名字查找 catalog，二者对不上（见 E8-F6）。

