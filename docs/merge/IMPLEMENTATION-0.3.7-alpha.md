# pokimuse 0.3.7-alpha 实现与验证记录

- 基线：0.3.6-alpha（分支 pokimuse；HEAD 509d841，标签 `v0.3.6-alpha` → 17bcb92）；版本 0.3.7-alpha（build 13）。
- 构建：WSL Ubuntu-22.04（simbox/x86sim），`POKIMUSE_VERSION=0.3.7-alpha POKIMUSE_CHANNEL=alpha POKIMUSE_BUILD_NUMBER=13 bash tools/pokimuse-build/build-ipa.sh`；BUILD_EXIT=0，launcher=real，codex_voice=fallback。
- 交付：dist/PokiMuse-0.3.7-alpha.ipa（81877775 B，SHA-256 0e28882e04a494a028199c69adca4a1e0b3d8475910e4939f8e4062a91d08d6b）；dist/BUILD-INFO-0.3.7-alpha.json。

## 一、任务

用户要求“atomgit 位主更新源”（AtomGit 为主更新源）：应用更新链路优先读取 AtomGit Releases（匿名），Gitee/GitHub 保留回退；在 AtomGit 发布带 IPA 与 BUILD-INFO 的 Release，确保 App 能发现、下载并校验更新；按既定流程升版 0.3.7-alpha（build 13）、构建校验、推送 GitHub 与发布。

## 二、AtomGit 更新源接入

- `PokimuseReleaseSource` 新增 `atomgit`（显示名 AtomGit）；`PokimuseReleaseFetchDefaults` 新增 `atomgitReleasesURL = https://api.atomgit.com/api/v5/repos/stitchxin/pokimuse/releases?per_page=100`，feed 顺序改为 **AtomGit → Gitee → GitHub**。
- 解析：AtomGit Release 列表为匿名可读数组；字段 `tag_name/name/body/prerelease/created_at/assets[].browser_download_url`（附件为 `type=attach`，含 `size` 与 `sha256:` digest；自动 source 归档为 `type=source`，因后缀非 `.ipa`/`build-info` 自动忽略）。`resolvedURL` 对 AtomGit 相对路径使用 `https://api.atomgit.com` 基址。
- 白名单：`PokimuseURLPolicy` trustedHosts/trustedBaseDomains 增加 `atomgit.com`（覆盖 atomgit.com、api.atomgit.com、raw.atomgit.com 子域）；继续仅 https、拒绝内嵌凭据。
- 文案/显示：来源标签（AtomGit（主源）/ Gitee/GitHub（备用源））、回退提示（逐个列出失败源并提示已切换到哪个备用源）、错误消息与更新中心说明/空态/策略footer 更新为三源表述；`PokimuseUpdateLibrary` 来源名映射加入 AtomGit。
- README 更新中心条目改为“AtomGit 为主、Gitee 与 GitHub 回退”；`config/release-source.json`（网站目录配置）未改。

## 三、AtomGit Releases 发布

- API（官方文档 atomgit-api-doc）：`GET /api/v5/repos/{owner}/{repo}/releases?per_page=100` 允许匿名；`POST /releases?access_token=` 创建（body：tag_name/name/body/target_commitish/release_status=pre）；`GET /releases/{tag}/upload_url?access_token=&file_name=` 取 OBS 上传地址后 `PUT` 上传附件。
- v0.3.6-alpha（回填）：创建 Release（tag v0.3.6-alpha，target_commitish bf956ea…）并上传 `PokiMuse-0.3.6-alpha.ipa`（81879044 B，digest sha256:59a51fcd…9c38）与 `BUILD-INFO-0.3.6-alpha.json`（529 B）；匿名下载均 200 且 SHA-256 匹配；附件浏览器地址 `https://atomgit.com/stitchxin/pokimuse/releases/download/v0.3.6-alpha/…`。
- 凭据：AtomGit 账号 stitchxin 密码登录（隔离 Edge），创建经典 PAT `pokimuse-update-feed-20261221` 仅临时文件使用；不落盘仓库/文档，完成后清理。
- v0.3.7-alpha：- v0.3.7-alpha：AtomGit Release 已创建（tag `v0.3.7-alpha`）并上传 `PokiMuse-0.3.7-alpha.ipa`（81877775 B，digest `sha256:0e28882e04a494a028199c69adca4a1e0b3d8475910e4939f8e4062a91d08d6b`）与 `BUILD-INFO-0.3.7-alpha.json`（529 B，digest `sha256:497f0dd5…844f`）；匿名下载均 200 且 SHA-256 匹配。
- AtomGit 干净历史镜像：由主仓 `e1d05c09…` 经 filter-repo 重写为 `88d67dd6ca60cf581216fd333262c3c45c698104`，已强推 `main`、`pokimuse` 与标签（`v0.3.7-alpha` 指向该干净提交；`v0.3.6-alpha` 保持 `bf956ea6…`）。

## 四、验证

- 本地化：`python tools/l10n/check_zh.py` → 8 catalogs / 3459 keys / 0 gap；Swift source 23690 literals / 2114 call sites / 0 unresolved。
- Swift 语法：改动/新增 Swift 文件 `swiftc -parse` → `PARSE_RC=0`。
- AtomGit 主源实时验证（在构建前对 v0.3.6-alpha 回填 Release 实测）：`SOURCE=atomgit COUNT=1`，最新 v0.3.6-alpha build 12，IPA/BUILD-INFO URL 允许且哈希一致；0.3.5(11)→updateAvailable，0.3.6(12)→upToDate，两例 `UPDATE_LIVE_OK`。
- WSL xcodebuild：BUILD SUCCEEDED；launcher=real；App Intents 12 actions / 2 Shortcuts；Widget 9 actions；MARKETING_VERSION=0.3.7-alpha、CURRENT_PROJECT_VERSION=13。。
- IPA 解包校验：467 条目；`io.github.stitchcc626.pokimuse`；0.3.7-alpha；CFBundleVersion 13；PokiMuse；MinimumOSVersion 18.0；Mach-O arm64；无 `_CodeSignature`；含 `PokiWidgets.appex`、`Metadata.appintents/extract.actionsdata`、`alpine-rootfs.zip`、`libvdso.so.elf`；二进制含 `PokiMuse-Updates/0.3.7-alpha`、`AtomGit`、AtomGit API URL 与 Gitee 回退 URL，不含 0.3.6-alpha UA。
- 最终更新实测（默认 feeds，AtomGit 主源）：- 实测 1（15:28，AtomGit 回填 v0.3.6 后，默认 feeds）：`SOURCE=atomgit COUNT=1`，最新 v0.3.6-alpha build 12；0.3.5(11)→updateAvailable、0.3.6(12)→upToDate，`UPDATE_LIVE_OK`。
- 实测 2（15:45，v0.3.7 发布后，默认 feeds）：AtomGit 全部匿名 API 端点返回 HTTP 429（`429 The number of times the user invokes this API is too large. Threshold: 10W times per user per hour. Limited account:p_repoRobot`，共享匿名机器人配额耗尽）、Gitee 返回 403；服务按设计回退到 GitHub 并成功：`SOURCE=github COUNT=12 LATEST_TAG=v0.3.7-alpha BUILD=13`；0.3.6(12)→updateAvailable、0.3.7(13)→upToDate，`UPDATE_LIVE_OK`。
- 同一时刻带用户访问令牌的 AtomGit API 返回 200、2 个 Release（v0.3.6-alpha、v0.3.7-alpha），确认限流仅来自共享匿名机器人账号。
- 实测 3（16:22，匿名限流于 16:06:19 恢复后，默认 feeds 复测）：`SOURCE=atomgit COUNT=2`，最新 `v0.3.7-alpha` build 13；IPA 81877775 B、BUILD-INFO SHA-256 `0e28882e04a494a028199c69adca4a1e0b3d8475910e4939f8e4062a91d08d6b`，附件 URL `https://atomgit.com/stitchxin/pokimuse/releases/download/v0.3.7-alpha/…` 在白名单内；0.3.6(12)→updateAvailable、0.3.7(13)→upToDate，两例 `UPDATE_LIVE_OK`。
- 外部限流备注：AtomGit v5 匿名 API 走共享 `p_repoRobot` 配额（10 万次/小时），本日 15:45–16:06 全站 429（带用户令牌与 16:06 后均 200）；回退链 Gitee（当时 403）→ GitHub 成功。官网匿名 Releases 页实际使用 `https://web-api.atomgit.com/api/v2/projects/stitchxin%2Fpokimuse/releases`（当时 200，资产链接在 gitcode.com），可作为后续版本加固项，不在 0.3.7-alpha 内。

## 五、发布

- 发布提交：`e1d05c0983c997c428f7da1b3f08f48417a2b018`（分支 `pokimuse`；标签 `v0.3.7-alpha` 指向该提交）。
- GitHub：分支与标签已推送；Release https://github.com/stitchcc626/pokimuse/releases/tag/v0.3.7-alpha （id 490855689）；资产 `PokiMuse-0.3.7-alpha.ipa`（id 914633697，81877775 B）与 `BUILD-INFO-0.3.7-alpha.json`（id 914635589，529 B）。
- Gitee：git 仓库仍超配额（分支 f793231，未推送）；Release https://gitee.com/stitchxin/pokimuse/releases/tag/v0.3.7-alpha （id 1488715）；附件 IPA id 4266286（81877775 B）、BUILD-INFO id 4266290（529 B）。
- AtomGit：镜像 `main`/`pokimuse` = `88d67dd6ca60cf581216fd333262c3c45c698104`（干净历史）；Release https://atomgit.com/stitchxin/pokimuse/releases/tag/v0.3.7-alpha 含 IPA 与 BUILD-INFO；另有回填 `v0.3.6-alpha` Release。

未验证 / 限制（如实记录）：
- 未运行 XCTest（含更新源测试 PokimuseUpdatesTests 的新断言）与模拟器/真机 UI 走查；回退路径逻辑保留并经源码核对。
- Gitee git 仓库仍超配额（分支 f793231），仅 Release 通道；AtomGit 镜像为干净历史（不含历史 dist/*.ipa）。

## 六、文档索引

- 发布说明：docs/releases/0.3.7-alpha.md；构建信息：dist/BUILD-INFO-0.3.7-alpha.json