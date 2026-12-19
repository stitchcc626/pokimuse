# Muse 内置 Linux 沙箱（iSH-ARM64 + Alpine）

## 来源与许可

- 内核/运行时：nanoMuse 使用的 iSH-ARM64（OpenMinis/ish-arm64 分支）；本仓库 `native/ish/libs/{libish.a,libish_emu.a,libfakefs.a}`、`native/ish/include/ish/**`、`native/ish/resources/{alpine-rootfs.zip,libvdso.so.elf,RootfsPatch.bundle}`。
- 保留 `native/ish/LICENSE.iSH-GPL-3.0.md`、`LICENSE.iSH-IOS` 与补丁文件。
- 集成参考：`poki-freefall/native/ios-app/Poki/Linux/**`（同一 iSH 接入方式），适配到 pokimuse 品牌与路径。

## 架构

- `Poki/Linux/ISH/ISHKernel.{h,m}`：挂载 fakefs、初始化 PID 1、设备节点、procfs、TTY 驱动、DNS、路径翻译 hook。
- `Poki/Linux/LinuxRootfsManager.swift`：从 Bundle 解压 `alpine-rootfs.zip` 到 `Application Support/Poki/LinuxRootfs`；校验架构/版本；支持 `reset(keepUserData:)`。
- `Poki/Linux/LinuxSandbox.swift`：actor 生命周期（prepare、命令并发上限 3、取消、输出 64KB 截断）。
- `Poki/Linux/LinuxShellExecutor.swift`：通过 `/bin/sh` 执行脚本，stdout/stderr 合并、超时杀进程组、退出码。
- `Poki/Linux/PokiFsRouter.swift`：`/var/poki/{workspace,attachments,offloads,browser}` 会话目录映射。
- `Poki/Modes/MuseLinuxSandboxView.swift`：可嵌入终端（状态条、命令输入、清空、重置 rootfs 提示）；进入不再自动聚焦输入框，状态栏与键盘工具栏提供「完成」收起键盘，支持下滑与点击终端收起，离开时取消聚焦；`MuseModeView` 复用它并保留顶部返回 Poki 按钮。
- `PokimuseTabBar` 不再包含沙箱 Tab；选择 Muse 模式后全屏打开 `MuseModeView`（顶部保留返回 Poki 按钮），不会加载 MuseWebView/relay。

## 构建配置（native/ios-app/project-base.yml）

- 资源：`../ish/resources/alpine-rootfs.zip`、`libvdso.so.elf`、`RootfsPatch.bundle`。
- 头路径：`$(SRCROOT)/../ish/include`、`$(SRCROOT)/../ish/include/ish`。
- C 标志：`-DISH_INTERNAL=1 -DGUEST_ARM64=1 -DENGINE_ASBESTOS=1 -DKERNEL_ISH=1`。
- 链接：force_load `libish.a`、`libish_emu.a`、`libfakefs.a`，`-lsqlite3`、`-lresolv`；桥接头 `Poki/Runtime/Poki-Bridging-Header.h` 引入 `ISHKernel.h`、`ISHShellExecutor.h`。

## 已确认证据

- 最终 IPA `PokiMuse-0.2.0-alpha.ipa`（81,411,863 B，2026-12-19 UI 修复重建）内含 `Payload/Poki.app/alpine-rootfs.zip`（3,984,112 B）、`libvdso.so.elf`、`RootfsPatch.bundle/manifest.plist`。
- 应用二进制包含 `ISHKernel`/`[PokiLinux]` 符号与日志字符串，链接成功。
- WSL `xcodebuild` 最终 `BUILD SUCCEEDED`、`LM_SKIP=0`、`IPA_VERIFY_OK`。

## 未在真机验证

- 首次启动 rootfs 解压耗时、iSH JIT/内存、终端交互、`uname/ls/pwd` 等命令的实际真机输出。
- 重置 rootfs 需要重启 App 才能重新 boot 的限制在 UI 中有提示，但未真机走查。
- 当前 Muse agent 工具到 LinuxSandbox 的完整联动（shell 工具走 `/var/poki/...`）沿用了参考实现，本轮只验证编译与打包；真实任务执行需真机复核。
