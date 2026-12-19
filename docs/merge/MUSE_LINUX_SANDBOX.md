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
- `Poki/Modes/MuseLinuxSandboxView.swift`：按需打开的终端（状态条、命令输入、清空、重置 rootfs 提示）；进入不再自动聚焦输入框，状态栏与键盘工具栏提供「完成」收起键盘，支持下滑与点击终端收起，离开时取消聚焦；`MuseModeView` 复用它并保留顶部返回 Poki 按钮。
- `Poki/Modes/MuseSandboxTools.swift`：Muse 模式下聊天代理的沙箱工具（`shell_execute`、`file_read`、`file_write`、`file_edit`），通过 `LinuxSandbox.shared.run` 在 `/var/poki/workspace` 内执行，含参数校验、单引号转义、绝对路径/NUL 检查与超时/输出限制。
- `PokimuseTabBar` 不再包含沙箱 Tab；选择 Muse 模式只切换聊天工具集并保持首页，`MuseModeView` 仅在 `openMuseTerminal` 显式触发时以全屏呈现（顶部返回按钮 `dismiss`），不会加载 MuseWebView/relay。

## 构建配置（native/ios-app/project-base.yml）

- 资源：`../ish/resources/alpine-rootfs.zip`、`libvdso.so.elf`、`RootfsPatch.bundle`。
- 头路径：`$(SRCROOT)/../ish/include`、`$(SRCROOT)/../ish/include/ish`。
- C 标志：`-DISH_INTERNAL=1 -DGUEST_ARM64=1 -DENGINE_ASBESTOS=1 -DKERNEL_ISH=1`。
- 链接：force_load `libish.a`、`libish_emu.a`、`libfakefs.a`，`-lsqlite3`、`-lresolv`；桥接头 `Poki/Runtime/Poki-Bridging-Header.h` 引入 `ISHKernel.h`、`ISHShellExecutor.h`。

## 已确认证据

- 最终 IPA `PokiMuse-0.2.0-alpha.ipa`（81,453,132 B，2026-12-20 修复重建）内含 `Payload/Poki.app/alpine-rootfs.zip`（3,984,112 B）、`libvdso.so.elf`、`RootfsPatch.bundle/manifest.plist`。
- 应用二进制包含 `ISHKernel`/`[PokiLinux]` 符号与日志字符串，链接成功。
- WSL `xcodebuild` 最终 `BUILD SUCCEEDED`、`LM_SKIP=0`、`IPA_VERIFY_OK`。

## 未在真机验证

- 首次启动 rootfs 解压耗时、iSH JIT/内存、终端交互、`uname/ls/pwd` 等命令的实际真机输出。
- 重置 rootfs 需要重启 App 才能重新 boot 的限制在 UI 中有提示，但未真机走查。
- Muse 聊天代理到 LinuxSandbox 的 `shell_execute`/文件工具联动已接入并通过静态/构建验证；真实聊天中的工具调用与文件读写需真机复核。
