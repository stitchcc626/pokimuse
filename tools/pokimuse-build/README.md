# pokimuse 构建工具

这一组脚本用于在没有 Xcode 的 Linux/WSL 环境中产出 PokiMuse 的 arm64 无签名 IPA。

## 快速开始（WSL，仓库根目录）

```bash
bash tools/pokimuse-build/build-ipa.sh
```

输出：`dist/PokiMuse-0.0.1-beta.ipa` 与 `dist/BUILD-INFO.json`。脚本会：
1. 选择系统 `xcodegen` 或 `~/projects/XcodeGen/.build/out/Products/Release-linux-x86_64/xcodegen`；
2. 生成新的 pokimuse 品牌资源（优先用 Pillow 的 `make-assets-linux.py`，无 Pillow 时使用捆绑图标 + `make-assets-fallback.py`）；
3. 用 `project-external.yml` 生成 `PokiExternal.xcodeproj`（无 Network Extension，适配免费 Apple ID 与全能签）；
4. 有真实 `libpoki_launcher.a` 时优先使用，否则编译 C fallback；Codex Voice 缺省使用 C fallback；
5. 用 `xcodebuild`、`generic/platform=iOS`、arm64、关闭签名编译并打包。
6. 编译后用 `ensure-appintents-metadata.sh` 为 `Poki.app` 与 `PlugIns/*.appex` 生成并校验 `Metadata.appintents`（详见下文）。

## 依赖环境

与 `simbox-ios-build` 技能一致：simbox/x86sim、完整 Darwin SDK（normal，iOS 27.3）、sweetpad Swift Build 0.1.29、XcodeGen 2.49.1、LLD 23、Python 3。脚本会自行补齐 PATH。

## 真实 PokiLauncher（可选，强烈推荐）

```bash
# 在 Linux/WSL 中：先让脚本文件为 LF 行尾，并初始化 idevice 子模块
sed -i 's/\r$//' bin/setup native/launcher/fetch-idevice.sh native/patches/*.patch
bash native/launcher/fetch-idevice.sh
export PATH="$HOME/.cargo/bin:$HOME/ios-shim/bin:$PATH"
export CC_aarch64_apple_ios="$HOME/ios-shim/bin/clang"
export CARGO_TARGET_AARCH64_APPLE_IOS_LINKER="$HOME/ios-shim/bin/clang"
cargo build --release --locked --target aarch64-apple-ios --manifest-path native/launcher/Cargo.toml
```

产物 `native/launcher/target/aarch64-apple-ios/release/libpoki_launcher.a` 会被下一次 `build-ipa.sh` 自动采用。`dist/BUILD-INFO.json` 的 `launcher` 字段为 `real` 或 `fallback`。

## Codex Voice

`native/codex-voice` 的真实构建会下载并编译整套 codex-rs，本机没有纳入。`build-ipa.sh` 在库缺失时编译 `stubs/poki_codex_voice_stub.c`，订阅语音后端不可用；如已有真实 `libpoki_codex_voice.a`，脚本不会覆盖它。

## App Intents 元数据（App Shortcuts）

x86sim 0.15.0 的 `appintentsmetadataprocessor` 不支持字面量 `table: "Entry"` 参数和
`AppShortcutsProvider.shortcutTileColor`，拒绝时会触发 xcodebuild 以
`LM_SKIP_METADATA_EXTRACTION=YES` 重试，App 里就没有 `Metadata.appintents`，App Shortcuts 不会注册。
当前做法：

- `Shared/PokiEntry.swift`、`Poki/Entry/*.swift` 里 App Intent 的字符串表写作
  `table: nil ?? "Entry"`（运行期仍是 `"Entry"` 表，本地化不变）；这个表达式在 const-values 中记为
  Runtime，x86sim 会安全跳过它（字面量、成员引用、静态函数调用都会被拒绝）。
  `PokiShortcuts` 不再声明 `shortcutTileColor`。
- swiftc 会把同一个类型写进多个 `.swiftconstvalues`：`Entry/TalkHereIntent.swift` 只含 extension，却引用
  `Shared/PokiEntry.swift` 里的 `TalkHereIntent`，于是 `TalkHereIntent.swiftconstvalues` 里出现一个
  没有属性的重复 `Poki.TalkHereIntent`，处理器报 `appears in more than one const values file`。
  `appintents_metadata.py prune`（xcodebuild 前）和 `list` 会按「声明文件同名优先、属性多优先、较新优先」
  只保留完整定义，从其它文件删掉重复项。
- `build-ipa.sh` 先 prune 再 xcodebuild；若编译又写回重复项并导致该遍日志出现
  `LM_SKIP_METADATA_EXTRACTION=YES`，会保存该遍日志为 `build/pokimuse-xcodebuild.skip-pass-N.log`，
  重新 prune 后再跑（最多 3 遍）。最终 `build/pokimuse-xcodebuild.log` 若仍出现
  `LM_SKIP_METADATA_EXTRACTION` 则失败（退出码 4）。
- `ensure-appintents-metadata.sh <bundle> <objects-dir> [module]` 扫出该模块的
  `*.swiftconstvalues`，按 typeName 去重（增量构建留下的同名旧文件只保留较新的一个），写入
  `build/pokimuse-intents/<module>.SwiftConstValuesFileList`，再调用
  `x86sim tool appintentsmetadataprocessor` 写入 `Metadata.appintents`（日志在同目录 `<module>.processor.log`），
  最后校验 `extract.actionsdata`（含 SendTaskToPokiIntent、TalkHereIntent、ReconnectPokiIntent 与两条
  App Shortcuts）和 `version.json` 非空。
- `dist/BUILD-INFO.json` 的 `app_shortcuts` 记录提取到的 shortcut actionIdentifier。

手工只跑元数据步骤（在 WSL 仓库根目录）：

```bash
bash tools/pokimuse-build/ensure-appintents-metadata.sh \
  native/ios-app/build/pokimuse-external/Build/Products/Release-iphoneos/Poki.app \
  native/ios-app/build/pokimuse-external/Build/Intermediates.noindex/PokiExternal.build/Release-iphoneos/Poki.build/Objects-normal/arm64 \
  Poki
```

## 说明

- 图标来源：`tools/pokimuse-build/pokimuse-icon-1024.png` 是应用所有者提供的 1024×1024 源图（白底、蓝色渐变圆角菱形与浅蓝圆角外框）。`make-assets-linux.py` 以该源图居中裁剪并缩放，生成经典 iPhone/iPad/ios-marketing 分尺寸的 `AppIcon.appiconset`（15 个 PNG，`Icon-<size>@<scale>.png` 与 `Icon-1024.png`；x86sim 的 actool 不支持单张 1024 图标，否则 IPA 里的 AppIcon PNG 会是空白占位）、PokiIcon 与 Widget 图标，并把同一套 PNG 写入 `tools/pokimuse-build/appicon/`；`make-assets-fallback.py` 直接复制 `appicon/` 集合，供无 Pillow 环境使用。`build-ipa.sh` 每次构建都会重新生成资源，替换源图即可生效。
- 生成出来的 `Poki/Assets.xcassets`、`Generated/`、`PokiExternal.xcodeproj` 与构建产物是上游 `.gitignore` 中的生成物，不进入版本库；以脚本为唯一入口即可重现。
- 没有 AppShortcutsProvider 的扩展只要求 `extract.actionsdata` 有 action；`Poki.app` 还要求两条 App Shortcuts。