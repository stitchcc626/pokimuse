# muse/ — pokimuse 对 nanoMuse 的一等组件接入层

本目录把仓库内 vendored 的 `third_party/nanoMuse` 组件（Python agent、Cloud relay/hub、
Web UI、Electron/DSH 桌面壳、聊天渠道）包装成可直接启动、可离线验证的入口。
**上游代码保持原样，不在 `third_party/nanoMuse` 内改文件**；所有脚本、配置示例与测试都在
`muse/` 下。

| 组件 | 上游位置 | 本目录入口 |
| --- | --- | --- |
| Python agent + 内置 Web UI | `third_party/nanoMuse/nanomuse`、`web`（构建产物在 `nanomuse/server/static`） | `bin/muse-agent.sh`、`bin/muse-web.sh` |
| Cloud relay + 设备 hub（WS `/v1/hub`）+ 控制台 `/app` | `third_party/nanoMuse/cloud` | `bin/muse-relay.sh`、`bin/muse-hub.sh` |
| Hub 运行时客户端 | `nanomuse/hub`（内嵌于 `nanomuse serve`） | `bin/muse-hub.sh client` |
| Electron/DSH 桌面壳 | `third_party/nanoMuse/harness/desktop`、`harness/dsh-nanomuse` | `bin/muse-desktop.sh`、`bin/muse-desktop.ps1` |
| 聊天渠道（飞书/钉钉/企业微信/Telegram） | `nanomuse/channels/*` | `bin/muse-channels.sh` |
| 一键本地栈 | relay + agent/Web UI | `bin/muse-up.sh` |
| 离线 smoke test | 本目录测试 | `bin/muse-smoke.sh` |

连接约定（默认端口、URL、鉴权、配置优先级、iOS 接入）见
[`docs/merge/MUSE_INTEGRATION.md`](../docs/merge/MUSE_INTEGRATION.md)。

## 快速开始（WSL）

前置：WSL Ubuntu、`/usr/bin/python3`（3.11/3.12，root 所有且非组/全局可写）、`curl`、
`python3-venv`。不需要 Node，不需要真实模型 key、云账号或任何第三方凭据。

```bash
cd /mnt/d/workspaces/deepseekworkspace/pokimuse

# 1) 一键启动：relay 127.0.0.1:8787 + agent/Web UI 127.0.0.1:8788
bash muse/bin/muse-up.sh start
bash muse/bin/muse-up.sh status

# 2) 打开 Web UI：http://127.0.0.1:8788/
#    默认开启 Bearer token 鉴权；token 仅保存在 muse/.runtime/agent-data/server_token（0600），
#    由下面的命令显式读取，不写入任何日志：
bash muse/bin/muse-agent.sh token

# 3) 停止
bash muse/bin/muse-up.sh stop
```

首次运行任一 Python 入口脚本时，会在仓库内创建 `muse/.venv`（来自 root 所有的
`/usr/bin/python3`），并按 `muse/config/requirements.lock.txt` 安装精确锁定的依赖；
之后跳过安装。不会执行用户可写目录里的解释器或脚本，不写 `third_party/` 源码。

### 离线 smoke test

```bash
bash muse/bin/muse-smoke.sh
```

测试在 WSL 运行，使用临时端口与临时数据目录，不访问真实第三方账号或外网：

- 上游全部 Python 源码语法编译（`compile()`，不写 `.pyc`），全部 `muse/bin/*.sh` 通过 `bash -n`；
- 核心模块导入（agent、server API、hub client/service、relay API、四个渠道模块）；
- 配置示例为 loopback、无密钥、CORS 为空；
- 脚本安全闸：非 loopback 默认拒绝、`MUSE_NO_AUTH=1` 仅限 loopback、relay 外绑要求 secret + admin token；
- 启动 relay：`GET /healthz`、`GET /app/`、`WS /v1/hub` 对占位无效 key 返回 error 帧并 4001 关闭；
- 启动 agent：`/api/health`、无 token 访问 `/api/state` 为 401、Bearer token 为 200、`index.html`
  及引用的 `/assets/*` 静态资源 200 且非空、`manifest.webmanifest` 可解析；
- 日志脱敏：启动日志中出现 `#token=[redacted]`，真实 token 不出现在日志里。

## 各入口脚本

所有脚本默认只绑定 `127.0.0.1`。外网绑定必须显式设置 `MUSE_ALLOW_NON_LOOPBACK=1`，且：

- agent 保持鉴权开启（脚本拒绝 `--no-auth`/外绑组合）；
- relay 必须提供 `CLOUD_SECRET` 与 `CLOUD_ADMIN_TOKEN`；
- 详见 `docs/merge/MUSE_INTEGRATION.md` 的安全章节。

| 脚本 | 作用 | 常用命令 |
| --- | --- | --- |
| `muse-agent.sh` | 启动 Python agent + 同源 Web UI | `serve`（默认）、`web`、`url`、`token`、`chat`、`run`、`doctor`、`channels` |
| `muse-relay.sh` | 启动 Cloud relay（含 hub WS 与 `/app` 控制台） | `serve`（默认）、`url` |
| `muse-hub.sh` | Hub 入口：服务端 relay / 运行时 client / 模块检查 / 活体 probe | `check`（默认）、`relay`、`client`、`probe`、`url` |
| `muse-web.sh` | Web UI 入口（由 agent 同源提供 static SPA） | `serve`（默认）、`url`、`probe` |
| `muse-channels.sh` | 聊天渠道入口 | `check`（默认）、`status`、`pending`、`approve`、`deny`、`test`、`login` |
| `muse-desktop.sh` / `.ps1` | Electron/DSH 桌面壳入口 | `check`（默认）、`install-deps`、`build-dsh`、`prepare`、`start` |
| `muse-up.sh` | 一键启动/停止/查看 relay + agent | `start`、`stop`、`restart`、`status`、`logs` |
| `muse-smoke.sh` | 运行 `muse/tests` 离线 smoke test | 无参数 |

示例：

```bash
# 分开启动（两个终端），适合调试
bash muse/bin/muse-relay.sh serve
bash muse/bin/muse-agent.sh serve

# Hub 模块路径检查（无需服务运行）
bash muse/bin/muse-hub.sh check

# 对运行中的 relay 做只读 hub 鉴权探测
bash muse/bin/muse-hub.sh probe

# 聊天渠道模块检查（不需要 SDK/真实机器人账号）
bash muse/bin/muse-channels.sh check
```

## 配置（不写密钥）

- `muse/config/muse.example.toml`：默认本地配置（`127.0.0.1:8788`、`auth=true`、
  `cors_origins=[]`、`cloud.base_url=http://127.0.0.1:8787`、`cloud.required=false`、
  `update_check=false`、`hub.enabled=true`）。没有 API key；需要模型时通过 Web UI 写入 vault，
  或由环境变量（`DEEPSEEK_API_KEY`/`OPENAI_API_KEY` 等）提供，或用 `${ENV_VAR}` 引用。
- `muse/config/channels.example.toml`：飞书/钉钉/企业微信/Telegram 的 `[channels.<name>]` 示例，
  全部 `enabled = false`，凭据只写 `${ENV_VAR}` 占位符。
- 用自己的配置：`export MUSE_CONFIG=/absolute/path/config.toml`（仓库外、权限收紧；不要提交）。
- `muse/config/requirements.lock.txt`：Python 3.12 精确版本锁（runtime + relay + pytest 依赖），
  由 `muse-smoke.sh` / 入口脚本自动安装到 `muse/.venv`。

## 聊天渠道

模块路径（`nanomuse/channels/`）：`feishu.py`（`lark_oapi`）、`dingtalk.py`（`dingtalk_stream`）、
`wecom.py`（`wecom_aibot_sdk`）、`telegram.py`（无额外 SDK，httpx 长轮询）。
SDK 全部懒加载，未安装 SDK 时 `muse-channels.sh check` 仍通过并报告 `installed=False`。
接入真实机器人时再按上游 `docs/channels.md` 安装可选依赖、配置 `MUSE_CONFIG`，然后通过
Web UI 的 Chat apps 页面或 `muse-channels.sh` 管理配对；本迭代不依赖真实机器人账号。

盲配（pairing）默认拒绝陌生人来消息；不要设置 `allow_from = ["*"]`，除非机器人只有你自己可达。

## 桌面壳（Electron/DSH）

上游为 `harness/dsh-nanomuse`（DeepSeek Harness 插件 bundle，pnpm）与 `harness/desktop`
（Electron 44 外壳，npm）。它们需要 Node.js >= 22 与各自依赖；本目录不自动安装依赖。

WSL（若 WSL 内具备 node/pnpm）：

```bash
bash muse/bin/muse-desktop.sh check
bash muse/bin/muse-desktop.sh install-deps   # 显式联网安装：pnpm install + npm ci
bash muse/bin/muse-desktop.sh build-dsh      # node build.mjs -> harness/dsh-nanomuse/lib
bash muse/bin/muse-desktop.sh prepare        # 组装 harness/desktop/dsh
bash muse/bin/muse-desktop.sh start          # npm start（tsc + electron），NANOMUSE_CLOUD_URL=MUSE_RELAY_URL
```

Windows 原生 PowerShell（本机 Windows 有 node/npm）：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File muse\bin\muse-desktop.ps1 -Command check
```

说明：本机 WSL 未安装 node/pnpm，桌面壳依赖安装、构建与启动未在本轮验证；仅 Windows PowerShell
`check` 对清单与上游 `.mjs` 做了 `node --check` 静态检查。桌面壳的账户/中继地址通过
`NANOMUSE_CLOUD_URL`（默认指向 `http://127.0.0.1:8787`）与 `NANOMUSE_DESKTOP_HOME` 隔离。
桌面壳属于可选外壳；Muse 模式主路径是 Web UI + WebView。

## 安全要点（摘要）

- 默认只绑定 `127.0.0.1`；外网绑定必须 `MUSE_ALLOW_NON_LOOPBACK=1`，agent 强制 token 鉴权，
  relay 额外要求 `CLOUD_SECRET` + `CLOUD_ADMIN_TOKEN`。
- `cors_origins=[]`（不开放跨源 API 读取）；Web UI 与 API 同源；API 使用 `Authorization: Bearer`，
  WebSocket 首帧鉴权；不使用 cookie。
- 启动日志对 `#token=…` 与 `Authorization: Bearer …` 做流式脱敏；token 只存于
  `muse/.runtime/agent-data/server_token`（0600），仅通过 `muse-agent.sh token` 显式读取。
- 依赖只来自仓库内 `muse/.venv` + 精确锁定的 `muse/config/requirements.lock.txt`；
  解释器来自 root 所有的系统 Python；不自动执行用户可写目录中的解释器/脚本。
- 配置示例与测试不含任何真实 key、账号、bot token；smoke test 不访问外网。

完整约定见 [`docs/merge/MUSE_INTEGRATION.md`](../docs/merge/MUSE_INTEGRATION.md)。

## 未验证项 / 风险

- 未运行真实模型对话（无模型 key）；只验证了服务、鉴权、Web 静态资源、relay 健康、hub 鉴权路径。
- 未使用真实飞书/钉钉/企业微信/Telegram 凭据或可选 SDK；只验证模块路径、懒加载和离线状态。
- Electron/DSH 安装、构建、启动未验证（WSL 缺 node/pnpm；完整构建会联网下载 Electron 等大依赖）。
- 未做浏览器内 Web UI 交互测试；本轮验证 HTTP 层面的 index 与静态资源。
- 上游 NanoMuse 的账号登录/设备 hub 全链路需要一次本地 relay 注册与登录（不依赖外部服务，
  但会产生本地账号数据，未纳入离线 smoke test）。
