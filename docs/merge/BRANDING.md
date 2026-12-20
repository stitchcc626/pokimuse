# 品牌与来源说明

- **名称**：PokiMuse（独立开源实验项目，非 Poki 官方发行版）。
- **标识**：Bundle ID `io.github.stitchcc626.pokimuse`，App Group `group.io.github.stitchcc626.pokimuse`，展示名 `PokiMuse`。
- **图标与启动图**：应用图标使用应用所有者提供的源图 `tools/pokimuse-build/pokimuse-icon-1024.png`（白底、蓝色渐变圆角菱形、浅蓝圆角外框），由 `make-assets-linux.py` 裁剪缩放生成 App/Widget 图标与 PokiIcon；不再由脚本绘制旧 PM 字母标。不复用 Poki 的熊角色、插画、App 图标或宣传图；这些上游品牌素材仍受 `BRAND.md` 单独约束。
- **上游归属**：Poki 代码按 AGPL-3.0-only 使用并保留来源；nanoMuse 完整快照位于 `third_party/nanoMuse/`，保留 GPL-3.0-or-later 许可证与 NOTICE。
- **独立性**：与 Apple、Joseph Zhou、nanoMuse 维护者及 OpenCode 均无隶属、赞助或背书关系。
- **说明**：0.0.1-beta 的 Muse Goals 为独立实现的 Swift 功能，仅借鉴 nanoMuse 的目标/记忆产品理念；nanoMuse 的 Python 运行时未链接进 IPA。
