# Muse 与主 App 的连接约定（0.1.0-alpha）

本文件定义 pokimuse 主 App（iOS WebView / Modes 等）与仓库内 Muse 组件之间的连接契约。
Muse 组件直接使用 `third_party/nanoMuse` 上游实现，不复制、不改写；本仓库只新增
`muse/` 包装脚本、配置示例、探针与离线测试。入口与用法总览见 [`muse/README.md`](../../muse/README.md)。

## 1. 拓扑与职责

```
主 App / Muse WebView ──HTTP+WS──► Python agent（nanomuse serve）──┐
                                      │  同源托管 Web UI (static/)   │ 账户 key / hub 客户端
                                      ▼                              ▼
                               设备 hub 客户端 ──WS /v1/hub──► Cloud relay（nanomuse_cloud）
                                      │  SQLite: cloud.db、会话同步、/app 控制台
                                      └─ 可选：模型转发（需上游 provider key，本迭代不需要）
```

| 组件 | 上游入口 | 本仓库入口 | 默认监听 |
| --- | --- | --- | --- |
| Python agent + Web UI | `nanomuse serve` | `muse/bin/muse-agent.sh serve` / `muse-web.sh` | `127.0.0.1:8788` |
| Cloud relay + hub 服务端 + 控制台 | `python -m nanomuse_cloud serve` | `muse/bin/muse-relay.sh serve` | `127.0.0.1:8787` |
| Hub 运行时客户端 | `nanomuse/hub/service.py`（内嵌 agent） | `muse/bin/muse-hub.sh client` | 出站 WS |
| Electron/DSH 桌面壳 | `harness/desktop` + `harness/dsh-nanomuse` | `muse/bin/muse-desktop.sh` / `.ps1` | 由 DSH Host 决定 |
| 聊天渠道 | `nanomuse channels ...` | `muse/bin/muse-channels.sh` | 出站长连接 |

> 端口冲突说明：上游 relay 与 `nanomuse serve` 的默认端口都是 `8787`。本集成约定
> **relay 占 8787，agent/Web UI 占 8788**；入口脚本显式给 agent 传 `--host 127.0.0.1 --port 8788`，
> 并设置 `NANOMUSE_CLOUD_BASE_URL=http://127.0.0.1:8787`。

## 2. 默认 URL 与端口

| 用途 | URL / 端点 | 鉴权 |
| --- | --- | --- |
| Relay 基础 URL | `http://127.0.0.1:8787` | — |
| Relay 健康检查 | `GET http://127.0.0.1:8787/healthz` | 无（返回 `{ok, version, ...}`） |
| Relay 用户控制台 | `http://127.0.0.1:8787/app/` | 应用内账号登录 |
| Relay 运营后台 | `http://127.0.0.1:8787/app/admin/`（及 `/v1/admin/*`） | `CLOUD_ADMIN_TOKEN` |
| 设备 Hub WebSocket | `ws://127.0.0.1:8787/v1/hub` | 首帧 `hello.key`（账号 key）或 `Authorization: Bearer` |
| 设备列表 REST | `GET http://127.0.0.1:8787/v1/devices` | Bearer 账号 key |
| Agent + Web UI 基础 URL | `http://127.0.0.1:8788/` | 页面加载后读取 URL fragment `#token=` |
| Agent 健康检查 | `GET http://127.0.0.1:8788/api/health` | 无（返回 `{ok, version, auth}`） |
| Agent REST API | `http://127.0.0.1:8788/api/*` | `Authorization: Bearer <server_token>`（`server.auth=true`） |
| Agent 事件 WebSocket | `ws://127.0.0.1:8788/ws` | 首帧 JSON `{"kind":"auth","token":"…"}` |
| Web UI 静态资源 | `/assets/index-*.js`、`/assets/index-*.css`、`/manifest.webmanifest` 等 | 同源公开静态文件 |
| Agent 数据目录 / token | `muse/.runtime/agent-data/`，token 文件 `server_token`（0600） | 仅本机用户可读 |
| Relay 数据库 | `muse/.runtime/relay-data/cloud.db` | 仅本机用户可读 |

上游 `?token=` 查询参数自 0.1.33 起被拒绝（401）；token 只能放在 `Authorization` 头、
WebSocket 首帧，或 Web UI URL 的 `#fragment`（浏览器不会把 fragment 发给服务器）。

## 3. 主 App 如何接入 Muse Web UI（Modes / WebView）

推荐接线（lead / modes 只需要以下约定）：

1. 启动服务：`bash muse/bin/muse-up.sh start`（或分别运行 `muse-relay.sh serve` 与
   `muse-agent.sh serve`）。
2. 读取 Web UI 基础 URL：`http://127.0.0.1:8788/`（`bash muse/bin/muse-web.sh url`）。
3. 读取一次性加载用的访问 token：`bash muse/bin/muse-agent.sh token`。该命令只从
   `muse/.runtime/agent-data/server_token` 读取并输出到调用方 stdout；**不要把它写入 App 日志、
   构建产物、仓库文件、URL 查询串或分析埋点**。
4. 在 WebView 中加载 `http://127.0.0.1:8788/#token=<token>`。Web UI 会保存 token 并调用 Bearer API；
   未带 token 的首次加载会停留在登录/授权界面。
5. 健康探测：`GET /api/health` 应在约 5–10 秒内返回 `{"ok":true,"version":"…","auth":true}`；
   启动较慢时返回 `starting` 字段，继续轮询即可。
6. 本地开发可临时关闭鉴权（**仅限 127.0.0.1**）：`MUSE_NO_AUTH=1 bash muse/bin/muse-agent.sh serve`，
   此时 Web URL 不带 token；入口脚本拒绝 `MUSE_NO_AUTH=1` 与非 loopback 主机组合。

运行位置：

- **模拟器 / 与 agent 同机**：`127.0.0.1:8788` 直接可用。
- **真机 iPhone**：127.0.0.1 指向手机自身，需要让 agent 监听宿主可达地址：
  `MUSE_AGENT_HOST=0.0.0.0 MUSE_ALLOW_NON_LOOPBACK=1 bash muse/bin/muse-agent.sh serve`
  （保持 `server.auth=true`，脚本强制校验），WebView 加载 `http://<宿主 LAN IP>:8788/#token=…`。
  不可信网络应走本机隧道或带 TLS 的反向代理；不要在公网明文暴露 8788。外绑后所有知道 token 的
  客户端都可调用 `/api/*`（含 shell/文件等工具能力），请按需收紧防火墙与审批策略。

### 3.1 iOS 0.1.0-alpha 的 Muse 模式实现（已接线）

- **真实 relay Web UI**：在 App 的 `Muse 沙箱 → Relay 设置` 中填入 agent/Web UI 的基地址（默认 `http://<宿主>:8788/`，本地/局域网明文 http 允许并显示警示），App 先探测 `GET /api/health`；可达后 `MuseWebView` 直接加载该地址的同源 Web UI。导航只允许相同的 scheme + host + port，外链仅由用户点击后交给系统打开；不会把模型 Key、系统提示词注入远程页面。
- **静态回退**：未配置或健康探测不可达时，显示随包的 nanoMuse 同源静态 Web UI（`Poki/Modes/MuseStatic`，46 个上游文件），页面只接收只读的 relay 地址与状态词，`/api/*` 返回 503 JSON；它是预览，不冒充在线后端。
- **登录/Token**：0.1.0-alpha 不在 URL 或 JS 桥中自动注入 agent token；Web UI 按自身登录流程处理授权（可在其中完成）。完整 token 传递、hub 任务全链路与原生 iSH/Python 沙箱留待下一阶段。
- **relay 8787 与 Web 8788**：8787 是 `nanomuse_cloud` relay（`/app` 控制台，由 Web UI/浏览器访问）；Muse 模式的地址栏对应 agent Web UI（8788），它再连接 8787 的 cloud/hub。

## 4. Relay 与 Hub 约定

- **Relay**：`nanomuse_cloud` 单进程 FastAPI + SQLite，提供账号登录（`CODE_SENDER=log` 时验证码
  只写入 relay 日志，适合本地/家庭自托管）、OpenAI 兼容模型转发、会话同步、Hub 与 `/app` 控制台。
  默认 `PUBLIC_BASE=http://127.0.0.1:8787`、`CLOUD_DB=muse/.runtime/relay-data/cloud.db`。
- **Hub 服务端**：relay 的 `WS /v1/hub`，每设备一条出站长连接，按账号路由 `call/result/event/task/stop/approve`
  等 JSON 文本帧；鉴权用账号 key（header 或 `hello.key`）。无有效 key 时服务端回 `error` 帧并以
  `4001` 关闭连接（smoke test 用占位 key 验证此路径，不需要真实账号）。
- **Hub 客户端（运行时）**：没有独立上游守护进程；`nanomuse serve` 启动时创建 `HubService`，
  `[hub] enabled=true` 时在账号已登录后连接 `NANOMUSE_CLOUD_BASE_URL` 的 `/v1/hub`。
  `[hub] remote_control=true` 允许其他设备经 hub 下发任务/操作；设为 `false` 时设备仍在线可见但拒绝远程执行。
  远端控制默认随上游开启，若只需本地 Web UI 请在自定义配置里设为 `false`。
- **本地登录流程（无第三方账号）**：启动 relay 与 agent → 打开 Web UI → 在账号/设置中输入本地
  relay 地址（默认已是 `http://127.0.0.1:8787`）→ 用任意本地标识（如 `dev@example.invalid`）请求验证码 →
  从 `muse/.runtime/logs/relay.log` 读取验证码（`CODE_SENDER=log`）→ 登录后 hub 自动连接。
  该流程会在本地 SQLite 建账号，**不依赖外部服务**，也未纳入离线 smoke test。
- **Hub 模块检查**：`bash muse/bin/muse-hub.sh check` 验证 `nanomuse.hub.client`、`nanomuse.hub.service`、
  `nanomuse_cloud.hub` 路径与 `websockets` 客户端。`bash muse/bin/muse-hub.sh probe` 对运行中的 relay
  执行 `/healthz`、`/app/` 与 `/v1/hub` 占位 key 拒绝检查。

## 5. 配置方式与优先级

| 配置项 | 默认值 | 说明 |
| --- | --- | --- |
| `MUSE_CONFIG` / `NANOMUSE_CONFIG` | `muse/config/muse.example.toml` | agent 的 TOML 配置；脚本导出为 `NANOMUSE_CONFIG` |
| `MUSE_RELAY_HOST` / `MUSE_RELAY_PORT` | `127.0.0.1` / `8787` | relay 绑定地址与端口 |
| `MUSE_AGENT_HOST` / `MUSE_AGENT_PORT` | `127.0.0.1` / `8788` | agent/Web UI 绑定地址与端口 |
| `MUSE_RELAY_URL` | `http://127.0.0.1:8787` | 脚本写入 `NANOMUSE_CLOUD_BASE_URL`，并作为桌面壳 `NANOMUSE_CLOUD_URL` 默认值 |
| `MUSE_RUNTIME_DIR` | `muse/.runtime` | 日志、pid、agent 数据、relay 数据库 |
| `MUSE_AGENT_DATA_DIR` | `$MUSE_RUNTIME/agent-data` | `NANOMUSE_DATA_DIR`；`server_token` 所在目录 |
| `MUSE_AGENT_WORKSPACE` | `$MUSE_RUNTIME/workspace` | `NANOMUSE_WORKSPACE` |
| `MUSE_NO_AUTH` | `0` | 仅 loopback 可设为 `1` 关闭 Bearer 鉴权 |
| `MUSE_ALLOW_NON_LOOPBACK` | `0` | 设为 `1` 才允许绑定非 loopback 地址 |
| `MUSE_VENV_DIR` | `muse/.venv` | 仓库内 Python venv；默认由 root 所有的 `/usr/bin/python3` 创建 |
| `CLOUD_DB` | `$MUSE_RUNTIME/relay-data/cloud.db` | relay SQLite 路径 |
| `PUBLIC_BASE` | `http://127.0.0.1:8787` | relay 对外基础 URL（邀请链接、控制台回调） |
| `CODE_SENDER` | `log` | 本地默认验证码只写 relay 日志；真实 SMTP/SMS 需另行配置，本迭代不涉及 |
| `HUB_ENABLED` | `1` | relay 是否启用 `/v1/hub` |
| `GITHUB_COLLECT` / `RECORD_TURNS` | `0` / `0` | 脚本默认关闭外网统计轮询与对话原文记录 |
| `NANOMUSE_CLOUD_URL` | 跟随 `MUSE_RELAY_URL` | 桌面壳（DSH 插件）中继地址 |
| `NANOMUSE_DESKTOP_HOME` | 上游默认（`~/.nanomuse/desktop`） | 桌面壳 dsh home，建议自托管时单独指定 |

优先级：进程环境变量（脚本设置）> `MUSE_CONFIG` 的 TOML > 上游默认值；上游 App 保存的设置
（`<data_dir>/app-settings.json`）会再叠加模型/连接器/MCP 覆盖。脚本在调用上游前统一导出：
`PYTHONPATH=<third_party/nanoMuse>:<third_party/nanoMuse/cloud>`（不安装上游包到系统）、
`PYTHONDONTWRITEBYTECODE=1`、`NANOMUSE_NO_UPDATE_CHECK=1`。默认配置无任何密钥：
模型 key 由 Web UI 写入 vault 或由环境变量提供；渠道凭据只使用 `${ENV_VAR}` 占位符
（见 `muse/config/channels.example.toml`）。

## 6. 安全约定（审计要求）

- **仅回环默认**：agent、relay、桌面壳中继地址默认全部是 `127.0.0.1`。外绑必须显式
  `MUSE_ALLOW_NON_LOOPBACK=1`；agent 外绑同时强制鉴权开启（`MUSE_NO_AUTH=1` 组合被脚本拒绝）；
  relay 外绑同时要求 `CLOUD_SECRET`（标识符/验证码加密与哈希密钥）与 `CLOUD_ADMIN_TOKEN`
  （管理接口 token）。
- **Token 鉴权**：agent 默认 `server.auth=true`，token 首次启动随机生成并保存到
  `$MUSE_AGENT_DATA_DIR/server_token`（`umask 077`，0600）；HTTP 用 `Authorization: Bearer`，
  WebSocket `/ws` 首帧鉴权；`?token=` 被上游拒绝。
- **CORS / 来源**：`server.cors_origins=[]` 时不挂 CORS 中间件，API 不向跨源网页开放读取；
  Web UI 与 API 同源（8788）。不要设置为 `["*"]`；确需跨源时显式列出来源。API 不使用 cookie，
  鉴权依赖 Bearer 头，降低 CSRF 面；不要在反向代理层移除 `Authorization` 或缓存 `/api/*`。
- **日志不打印 token**：入口脚本用 `sed` 流式脱敏 `#token=…` 与 `Authorization: Bearer …`；
  后台日志 `muse/.runtime/logs/*.log` 仅出现 `#token=[redacted]`。smoke test 断言真实 token
  不出现在 agent 日志中。读取 token 仅通过 `muse-agent.sh token` 显式输出，不落盘到仓库。
  relay 本地模式日志会包含验证码（`CODE_SENDER=log`），请保持日志目录权限并勿提交。
- **依赖与解释器**：脚本只使用仓库内 `muse/.venv`；venv 由 root 所有且非组/全局可写的
  `/usr/bin/python3`（3.11/3.12）创建；依赖版本由 `muse/config/requirements.lock.txt` 精确锁定，
  不执行 `third_party/` 下或用户可写目录中的任意解释器/脚本；不向 `third_party/nanoMuse` 写文件
  （`PYTHONDONTWRITEBYTECODE=1` 避免 `.pyc`）。
- **密钥零入库**：`muse/config/` 仅含空值/`${ENV}` 占位符与无密钥示例；`muse/.venv`、
  `muse/.runtime` 已被 `muse/.gitignore` 忽略。任何真实账号、API key、bot token 均不写入仓库、
  smoke test 或文档。

## 7. 入口与预期输出

```bash
# 一键本地栈（后台，日志脱敏）
bash muse/bin/muse-up.sh start
bash muse/bin/muse-up.sh status
bash muse/bin/muse-up.sh stop

# 只启动组件
bash muse/bin/muse-relay.sh serve        # http://127.0.0.1:8787
bash muse/bin/muse-agent.sh serve        # http://127.0.0.1:8788
bash muse/bin/muse-hub.sh check          # hub 模块路径
bash muse/bin/muse-channels.sh check     # 四渠道模块路径
bash muse/bin/muse-desktop.ps1 -Command check   # Windows 桌面壳清单/语法检查

# 离线验证（不依赖真实账号与密钥）
bash muse/bin/muse-smoke.sh
"muse/.venv/bin/python" muse/integration/muse_probe.py --help
```

`muse/bin/muse-smoke.sh` 启动临时 relay/agent 后预期全部通过：Python 语法/核心导入、4 个渠道模块、
relay `/healthz` 与 `/app/`、hub 无效 key 返回 error+4001、agent 鉴权 401/200、Web `index.html` +
`/assets/*` 静态资源、token 日志脱敏、外绑安全闸。

### 实际验证记录（2026-12-19，WSL Ubuntu 24.04 / Python 3.12.3）

- `bash muse/bin/muse-smoke.sh`（仓库内 `muse/.venv` + `requirements.lock.txt`）：
  **6 passed**（首次 37.36s；与 xcodebuild 并行时复跑 87.85s）。覆盖上游 Python 语法、核心导入与四渠道模块、配置无密钥/loopback、
  外绑安全闸、relay `/healthz` + `/app/`、hub 占位 key error 帧 + 4001、agent 鉴权 401/200、
  Web `index.html` + `/assets/*`、token 日志脱敏、`muse_probe.py`。
- 上游渠道/CLI 单测（隔离 venv，离线 mock）：`tests/test_cli.py` + `test_channels_{telegram,cli,manager,feishu,dingtalk,wecom}.py`
  **44 passed in 43.15s**。
- `muse/bin/muse-up.sh start/status/stop`（测试端口 18887/18888，WSL 原生 runtime 目录）：
  relay/agent 健康、`muse-web.sh probe`、`muse-hub.sh probe`、`muse-hub.sh check`、
  `muse-channels.sh check`（`channels-ok`）全部通过；日志含 `#token=[redacted]` 且不含真实 token。
- `muse/bin/muse-desktop.ps1 -Command check`（Windows PowerShell，Node v26.13.1）：
  两个 manifest 解析成功，上游 `build.mjs` 与 `harness/desktop/scripts/*.mjs` 通过 `node --check`，
  输出 `desktop-check-ok`。
- 本机 WSL 无 node/pnpm：`muse-desktop.sh` 的依赖安装/构建/启动**未验证**；Windows 侧也未执行
  Electron 启动（仅静态检查）。

## 8. 未验证项与风险

- 真实模型调用、真实云端账号登录/同步/跨设备任务未验证（无模型 key、无外部账号）；
- 真实飞书/钉钉/企业微信/Telegram 频道连接未验证（无凭据、未安装可选 SDK）；只验证模块路径与懒加载；
- Electron/DSH 依赖安装、`build.mjs` 构建与 Electron 启动未验证（WSL 缺 node/pnpm；Windows 侧仅做
  `check` 静态检查）；桌面壳需要 Node >= 22 与联网安装大依赖；
- 未做真机 WebView 视觉/交互回归；Web 静态资源仅做 HTTP 层校验；
- 上游 Linux/Windows 打包与签名不在本轮范围。
