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

## 说明

- 新图标由脚本重新绘制，`pokimuse-icon-1024.png` 是已生成的捆绑副本，供无 Pillow 环境生成 catalog。
- 生成出来的 `Poki/Assets.xcassets`、`Generated/`、`PokiExternal.xcodeproj` 与构建产物是上游 `.gitignore` 中的生成物，不进入版本库；以脚本为唯一入口即可重现。
- App Intents 元数据在 x86sim 处理器下会跳过（App Shortcuts 可能不注册），不影响安装与主要功能。
