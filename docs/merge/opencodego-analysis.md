# OpenCode Go 接入规范研究报告（pokimuse / iOS）

- 测试时间：2026-12-18 22:52–22:58 UTC（北京时间 2026-12-19 06:52–06:58）
- 测试环境：Windows 11 / PowerShell + curl.exe 8.x / Node.js v26.13.1；工作目录 `D:\workspaces\deepseekworkspace\_pokimuse-research`
- 测试凭据：个人 API key（`oc_sk_...`，共 51 字符，仅存于测试进程临时文件，已脱敏；**禁止写入仓库/报告/客户端**）
- 结论范围：以下「实测」均来自本机真实 HTTP 请求；官方文档链接为 https://opencode.ai/zh/docs/console/ 下的页面（实际抓取的是对应 `.md` 源文件）。

> 重要：Go 的 `hy4-flash` 等推理模型会**先消耗 reasoning token 再输出 content**。`max_tokens` 过小（如 16/24）时 reasoning 会吃光预算，`finish_reason="length"` 且 `content=""`。客户端必须把 `max_tokens` 设为「预期正文 + 推理预算」，或设置 `reasoning_effort`（有效值见 §6）。

---

## 1. 官方接入方式（已对照文档并实测）

| 项目 | 值 | 来源 |
| --- | --- | --- |
| Go Base URL | `https://opencode.ai/inference/go` | https://opencode.ai/zh/docs/console/harnesses.md（基础 URL） |
| 认证 | `Authorization: Bearer <API_KEY>` | https://opencode.ai/zh/docs/console/api/inference.md（Authentication） |
| 模型列表 | `GET https://opencode.ai/inference/go/v1/models`（key 可选；带 key 只返回本工作区可用模型） | https://opencode.ai/zh/docs/console/api/models.md |
| 用量端点 | `GET https://opencode.ai/inference/go/v1/usage` | https://opencode.ai/zh/docs/console/go.md（Usage） |
| 会话头 | `x-opencode-session: ses_...`，**每个会话稳定不变**；缺失时实测返回 400 `MissingSessionID` | go.md（Where can I use it?） |
| User-Agent | 文档要求客户端以自己的 UA 标识（如 `my-coding-agent/1.0`），不要用通用 SDK/HTTP 库名 | go.md（Where can I use it?） |
| 限流/额度字段 | 响应 `usage.opencode.allowance`（本次请求计入月度额度的美元数）、`usage.cost`（Go 限额内为 0）、`opencode.list_cost`、`opencode.billing_source`（`go`/`go-plus`/`go-teams`/`balance`/`free`） | inference.md（Cost）、go.md（Usage limits） |
| 额度计量 | rolling（5 小时，月度额度 20%）；weekly（周一 00:00 UTC 重置，50%）；monthly（账单周期重置） | go.md（Usage limits） |

### 可用 API 家族

Base URL 后追加对应协议路径（https://opencode.ai/zh/docs/console/harnesses.md）：

| API 家族 | 路径 | 实测 |
| --- | --- | --- |
| OpenAI Chat Completions | `/openai/v1/chat/completions` | ✅ 200（流式/非流式，见 §3） |
| OpenAI Responses | `/openai/v1/responses` | ✅ 200（`gpt-6-luna`） |
| OpenAI Responses WebSocket | `wss://opencode.ai/inference/go/openai/v1/responses` | 文档列出，未实测 |
| Anthropic Messages | `/anthropic/v1/messages` | ✅ 200（`claude-haiku-5-5`，`max_tokens` 必填） |
| Gemini | `/google/v1beta/models/<model>:generateContent` | ✅ 200（`gemini-4-argon`） |
| OpenAI Embeddings | `/openai/v1/embeddings` | 文档列出（3 个 embedding 模型），未实测 |
| System One（decision） | `/systemone/v1/systemone` | 文档列出（5 个 decision 模型），未实测 |
| OpenAI Decisions | `/openai/v1/decisions` | 文档列出，未实测 |
| 嵌入/决策之外的音频、图像、视频 | 按 provider 原生 API | Go 文档未列入本次范围 |

文档明确：**每个文本模型都可通过任意一种文本 API 家族访问**（非原生家族由网关转换）。实测证据：原生 `responses` 的 `gpt-6-luna` 走 Chat Completions 返回 200；原生 `messages` 的 `claude-haiku-5-5` 走 Anthropic Messages 200；原生 `generate-content` 的 `gemini-4-argon` 走 Gemini 200。

### 最小请求（已脱敏）

```bash
export OPENCODE_API_KEY='oc_sk_***REDACTED***'
export OPENCODE_SESSION="ses_pokimuse_$(uuidgen | tr -d '-' | cut -c1-16)"

curl -sS -D - -X POST 'https://opencode.ai/inference/go/openai/v1/chat/completions' \
  -H "Authorization: Bearer $OPENCODE_API_KEY" \
  -H 'Content-Type: application/json' \
  -H 'User-Agent: pokimuse/1.0' \
  -H "x-opencode-session: $OPENCODE_SESSION" \
  -d '{"model":"hy4-flash","messages":[{"role":"user","content":"Say hi in one short sentence."}],"max_tokens":200,"stream":false}'
```

---

## 2. 模型清单（实测 `GET /inference/go/v1/models`，2026-12-18 22:52 UTC）

- HTTP 200，`Content-Length: 52645`，`Content-Type: application/json`，`Cache-Control: no-store`
- 顶层：`{"object":"list","data":[...]}`；**共 38 个**：`chat` 30 个（文本对话）、`decision` 5 个、`embedding` 3 个；`owned_by` 全部为 `opencode`
- 每个模型字段：`id, object, created, owned_by, name, canonical_id, type, description, family, open_weights, knowledge, release_date, last_updated, modalities, capabilities, limit, cost, api, recommended_api, go`
- `go` 对象：`monthly_usage {go, go-plus, go-teams}`、`training`、`zdr`、`limited_regions`、`featured`
- 响应头：`x-opencode-log-id`、`Cf-Placement`、`Access-Control-Allow-Origin: *`  等

### 2.1 文本模型（chat，30 个）

价格单位：USD / 1M tokens；月额度为 `go.monthly_usage.go`（美元，$10 Go 套餐）。完整逐字段 JSON 可按 §1 端点随时重取。

| 模型 ID | 名称 | 原生 API | 输入$ | 输出$ | 上下文/输出 | Go 月额度$ | 能力 | ZDR | featured |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hy4-flash ⭐ | Hy4 flash | chat-completions | 0.07 | 0.281 | 1,048,576 / 65,536 | 100 | tools, reasoning, struct, temp | ✅ | ✅ |
| deepseek-v4.1-flash | DeepSeek V4.1 Flash 1214 | chat-completions | 0.15 | 0.6 | 1,000,000 / 384,000 | 100 | tools, reasoning, struct, temp | ✅ | ✅ |
| deepseek-v4.1-flash-fast | DeepSeek V4.1 Flash 1214 Fast | chat-completions | 0.3 | 1.2 | 1,000,000 / 384,000 | 20 | tools, reasoning, struct, temp | ✅ | ❌ |
| deepseek-v4-pro | DeepSeek V4 Pro | chat-completions | 0.66 | 1.98 | 1,000,000 / 384,000 | 15 | tools, reasoning, struct, temp | ✅ | ❌ |
| glm-5.3 | GLM-5.3 | chat-completions | 1.4 | 4.4 | 1,000,000 / 131,072 | 200 | tools(auto), reasoning, struct, temp | ✅ | ✅ |
| glm-5.3-flash | GLM-5.3-Flash | chat-completions | 0.15 | 0.5 | 1,000,000 / 131,072 | 60 | tools(auto), reasoning, struct, temp | ✅ | ❌ |
| glm-5.4 | GLM-5.4 | chat-completions | 1.4 | 4.4 | 1,000,000 / 131,072 | 15 | tools(auto), reasoning, struct, temp | ✅ | ❌ |
| grok-4.7 | Grok 4.7 | responses | 2 | 6 | 500,000 / 500,000 | 15 | tools, reasoning, struct, temp | ❌ | ❌ |
| gpt-5.6-luna | GPT-5.6 Luna | responses | 0.2 | 1.2 | 1,050,000 / 128,000 | 15 | tools, reasoning, struct, temp | ❌ | ❌ |
| gpt-6-luna | GPT-6 Luna | responses | 0.1 | 0.5 | 1,050,000 / 128,000 | 15 | tools, reasoning, struct, temp | ❌ | ✅ |
| claude-haiku-5-5 | Claude Haiku 5.5 | messages | 0.1 | 0.5 | 1,000,000 / 128,000 | 15 | tools, reasoning, struct | ❌ | ✅ |
| kimi-k3 | Kimi K3 | chat-completions | 3 | 15 | 1,048,576 / 1,048,576 | 15 | tools, reasoning, struct | ✅ | ❌ |
| kimi-k3.1-pro | Kimi K3.1 Pro | chat-completions | 2 | 10 | 1,048,576 / 1,048,576 | 60 | tools, reasoning, struct | ✅ | ✅ |
| mimo-v2.6-flash | MiMo-V2.6-Flash | chat-completions | 0.14 | 0.28 | 1,048,576 / 131,072 | 60 | tools(auto), reasoning, temp | ✅ | ❌ |
| mimo-v2.6-pro | MiMo-V2.6-Pro | chat-completions | 0.435 | 0.87 | 1,048,576 / 131,072 | 15 | tools(auto), reasoning, temp | ✅ | ❌ |
| minimax-m3 | MiniMax-M3 | messages | 0.3 | 1.2 | 1,000,000 / 131,072 | 60 | tools(auto), reasoning, temp | ❌ | ❌ |
| minimax-m3.1-flash | MiniMax M3.1 Flash | chat-completions | 0.15 | 0.6 | 1,000,000 / 524,288 | 20 | tools(auto), reasoning, temp | ❌ | ❌ |
| minimax-m4 | MiniMax M4 | chat-completions+messages | 0.8 | 3.1 | 1,000,000 / 262,144 | 15 | tools(auto), reasoning | ❌ | ❌ |
| qwen3.8-max | Qwen3.8 Max | messages | 2 | 6 | 1,000,000 / 131,072 | 15 | tools, reasoning, struct, temp | ✅ | ❌ |
| qwen3.8-flash | Qwen3.8 Flash | messages | 0.15 | 0.47 | 1,000,000 / 131,072 | 30 | tools, reasoning, struct, temp | ✅ | ❌ |
| qwen3.7-plus | Qwen3.7 Plus | messages | 0.4 | 1.6 | 1,000,000 / 65,536 | 60 | tools, reasoning, temp | ✅ | ❌ |
| qwen4-max | Qwen4 Max | messages | 1.5 | 4.5 | 1,000,000 / 262,144 | 15 | tools, reasoning, struct, temp | ✅ | ❌ |
| gemini-4-argon | Gemini 4 Argon | generate-content+interactions | 4 | 20 | 1,048,576 / 65,536 | 15 | tools, reasoning, struct | ❌ | ❌ |
| hy4 | Hy4 | chat-completions | 0.834 | 2.501 | 1,048,576 / 65,536 | 60 | tools, reasoning, temp | ✅ | ❌ |
| longcat-2.5 | LongCat-2.5 | chat-completions | 0.3 | 1.2 | 1,000,000 / 262,144 | 60 | tools, reasoning | ✅ | ❌ |
| step-5 | Step 5 | chat-completions | 1 | 2.7 | 1,000,000 / 65,536 | 60 | tools, reasoning, struct, temp | ✅ | ✅ |
| muse-ember-1.1 | Muse Ember 1.1 | responses | 0.07 | 0.35 | 1,048,576 / 270,000 | 60 | tools, reasoning, struct, temp | ❌ | ❌ |
| iceman-contributor-free | Iceman Contributor Free | chat-completions | 0 | 0 | 1,048,576 / 131,072 | null（免费，training=true） | tools, reasoning | ❌ | ❌ |
| beam-contributor | Beam Contributor | chat-completions | 0 | 0 | 1,048,576 / 131,072 | null（免费，training=true，limited_regions） | tools, reasoning, struct, temp | ❌ | ❌ |
| subq-savant-1.4-free | SubQ Savant 1.4 Free | responses | 0 | 0 | 4,194,304 / 4,194,304 | null（免费，limited_regions） | tools, reasoning, struct | ❌ | ✅ |

`gemini-4-argon` 在 `api` 中同时列出 `generate-content` 与 `interactions`，`recommended_api` 为 `interactions`；iOS 走 Chat Completions 时由网关转换。

### 2.2 非文本模型

- decision（5，System One）：`jev-1.14`、`jev-1.16`、`gemini-decision-1`、`gemini-decision-2`、`gpt-6-luna-decision`；均 $0 输出、输入 $0.021–$0.10/1M，Go 月额度 $10
- embedding（3）：`text-embedding-3-small`（$0.02，8K）、`qwen3-embedding-8b`（$0.01，32K）、`gemini-embedding-2`（$0.20，8K）；Go 月额度均 $10

### 2.3 区域与隐私注意

- 文档（go.md）：默认只允许 Europe & United States 区域；`DeepSeek V4.1 Flash 1214`、`V4 Pro`、`LongCat 2.5` 需要在 Settings › Privacy 选 **Global**；`Beam Contributor` 需允许「训练用端点」。`limited_regions=true`：`beam-contributor`、`subq-savant-1.4-free`、`muse-ember-1.1`（以及部分 decision/embedding 模型）
- `iceman-contributor-free`、`beam-contributor` 的 `go.training=true`（免费换训练数据）；`hy4-flash` 为 `zdr=true, training=false`
- 选型时注意：`muse-ember-1.1` 有 Meta 地域政策限制；`grok-4.7` 非 ZDR

---

## 3. Chat Completions 实测（模型 `hy4-flash`）

公共请求头：`Authorization: Bearer $OPENCODE_API_KEY`、`Content-Type: application/json`、`User-Agent: pokimuse-research/1.0`、`x-opencode-session: ses_pokimuse_research_...`（以下响应体为实测原文节选）。

### 3.1 非流式

请求体：`{"model":"hy4-flash","messages":[{"role":"user","content":"Reply with exactly the single word: pong"}],"max_tokens":32,"stream":false}`

- 状态：`200 OK`，耗时约 2.35 s
- 响应头（关键）：`Content-Type: application/json`、`Content-Length: 1065`、`x-opencode-log-id: 01a28b5b-...`、`x-zen-model: hy4-flash`、`Cf-Placement: remote-IAD`、`server-timing: gateway;dur=10, upstream;dur=1456, total;dur=1471`、`Server: cloudflare`、`Cache-Control: no-store`（models/usage 端点）
- 响应体（节选）：

```json
{
  "id": "gen-1797634376-wMKAbq7v3P1DxZ62Ha7J",
  "object": "chat.completion",
  "created": 1797634376,
  "model": "hy4-flash",
  "choices": [{
    "index": 0,
    "finish_reason": "stop",
    "logprobs": null,
    "message": {
      "role": "assistant",
      "content": "pong",
      "refusal": null,
      "reasoning": "The user requested a specific response format...",
      "reasoning_details": [{ "type": "reasoning.text", "text": "...", "format": "unknown", "index": 0 }]
    }
  }],
  "usage": {
    "prompt_tokens": 30,
    "completion_tokens": 31,
    "total_tokens": 61,
    "prompt_tokens_details": { "audio_tokens": 0, "cached_tokens": 0, "cache_write_tokens": 0 },
    "completion_tokens_details": { "audio_tokens": 0, "reasoning_tokens": 27 },
    "cost": 0,
    "opencode": {
      "billing_source": "go",
      "list_cost": 0.00001081,
      "allowance": 0.00000649,
      "tokens": { "input": 30, "output": 31, "reasoning": 27, "cache_read": 0, "cache_write_5m": 0, "cache_write_1h": 0 }
    }
  }
}
```

要点：
- `usage.cost` 为 `0`（Go 限额内不扣余额）；`opencode.billing_source="go"`；`opencode.list_cost` 为挂牌价（$0.00001081）；`opencode.allowance` 为本次占用的月度额度（$0.00000649）
- `completion_tokens` 包含 `reasoning_tokens`；`opencode.tokens.output` 也包含 reasoning
- `message` 中有私有字段 `reasoning` 与 `reasoning_details`（且部分请求/模型返回 `reasoning_content`，见 §6.3）

### 3.2 流式（SSE）

请求体：`{"model":"hy4-flash","messages":[{"role":"user","content":"Reply with exactly: pong"}],"max_tokens":24,"stream":true}`（未带 `stream_options`）

- 状态：`200 OK`，`Content-Type: text/event-stream`，`Transfer-Encoding: chunked`，`Cache-Control: no-cache`，耗时约 3.2 s
- 事件序列（`data: <json>` 行，空行分隔，结尾 `data: [DONE]`）：

```text
data: {"id":"gen-...","object":"chat.completion.chunk","choices":[{"index":0,"finish_reason":null,"delta":{"role":"assistant","content":"","reasoning":"The","reasoning_details":[{"type":"reasoning.text","text":"The",...}]}}]}
data: {...同样结构，delta.reasoning 逐片增长...}
data: {"id":"gen-...","object":"chat.completion.chunk","choices":[{"index":0,"finish_reason":"length","delta":{"role":"assistant","content":"","reasoning":null}}]}
data: {"id":"gen-...","object":"chat.completion.chunk","choices":[{"index":0,"finish_reason":"length","delta":{"role":"assistant","content":""}}],"usage":{"prompt_tokens":27,"completion_tokens":24,"total_tokens":51,"completion_tokens_details":{"reasoning_tokens":24},"cost":0,"opencode":{"billing_source":"go","list_cost":0.00000863,"allowance":0.00000518,"tokens":{...}}}}
data: [DONE]
```

要点：
- **未传 `stream_options.include_usage` 时，最终 chunk 仍携带 `usage`**（OpenCode 默认行为，与 OpenAI 官方默认不同）。该最终 chunk 同时带 `choices[0].finish_reason` 与 `usage`，且 `choices` 长度仍为 1（不是 OpenAI 的 `choices: []` 独立 usage chunk）
- 推理内容通过 `delta.reasoning`（及 `delta.reasoning_details`）逐片下发；正文通过 `delta.content`
- 流式下 `finish_reason` 可能因 `max_tokens` 截断为 `length` 且正文为空（推理吃掉预算）
- 响应头同样包含 `x-opencode-log-id`、`x-zen-model: hy4-flash`

### 3.3 跨协议最小实测（各 1 次，均 200）

| 协议/模型 | 状态 | 关键响应 |
| --- | --- | --- |
| Responses `gpt-6-luna` | 200 | 顶层含 `output`（`output[0].content[0].text="Hi!"`）、`usage.input_tokens=13/output_tokens=6`、`usage.cost=0`、`usage.opencode{billing_source:"go", list_cost:0.0000043, allowance:0.0000172}` |
| Anthropic Messages `claude-haiku-5-5` | 200 | 顶层 `content[0]={type:"text",text:"Hi there!"}`；`usage.input_tokens=19/output_tokens=7/cost=0/opencode{...list_cost:0.0000054,allowance:0.0000216}` |
| Gemini `gemini-4-argon:generateContent` | 200 | `candidates[0].content.parts[0].text=...`；`usageMetadata.promptTokenCount=41/candidatesTokenCount=14/cost=0/opencode{list_cost:0.000444,allowance:0.001776}` |
| Chat Completions 调 `gpt-6-luna`（原生 responses） | 200 | 正常返回 `choices[0].message.content="Hi, nice to meet you!"`，`usage.opencode.allowance=0.0000272` |

注：`gemini-4-argon` 走 Gemini 协议单次 allowance $0.001776 明显高于 `hy4-flash` 的 $0.000003–0.00003 量级；pokimuse 若用 Gemini 需注意单价（$4/$20 per 1M）。

---

## 4. 用量端点实测

`GET https://opencode.ai/inference/go/v1/usage`，头：`Authorization: Bearer $OPENCODE_API_KEY`、`User-Agent: pokimuse-research/1.0`（实测带 `x-opencode-session` 也成功；文档示例未要求）。

- 状态 `200 OK`，`Content-Type: application/json`，`Cache-Control: no-store`；没有 ETag，耗时约 0.6 s
- 响应体（实测原文）：

```json
{
  "usage": {
    "rolling": { "status": "ok", "percent": 3,  "resetsAt": "2026-12-19T00:03:48.000Z" },
    "weekly":  { "status": "ok", "percent": 67, "resetsAt": "2026-12-21T00:00:00.000Z" },
    "monthly": { "status": "ok", "percent": 44, "resetsAt": "2027-01-08T10:06:52.000Z" }
  }
}
```

- 字段：`status`（`ok` 或 `rate-limited`）、`percent`（0–100 整数）、`resetsAt`（ISO 8601 UTC）；三个 meter：`rolling`（5 小时）、`weekly`、`monthly`
- 说明：本次测试前的既有用量为 weekly 67% / monthly 44%（测试本身只占极小额度，rolling 从 3% 起）；`resetsAt` 的 monthly 日期为账单周期对应点，forward 的分钟数属于账户计费周期。

---

## 5. iOS（Swift / URLSession）集成建议

### 5.1 配置与密钥

- Base URL：`https://opencode.ai/inference/go`；端点：`/openai/v1/chat/completions`、`/v1/models`、`/v1/usage`
- **密钥不要硬编码在 App 包或仓库里**：优先由自有后端代理/换取短期凭据；若必须直连，存 Keychain（`kSecClassGenericPassword`，`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`），不要放 UserDefaults/明文 plist/日志
- `URLSessionConfiguration.ephemeral` 或 `.default` 均可；建议设 `timeoutIntervalForRequest = 60`、`timeoutIntervalForResource = 180`（流式长响应）

### 5.2 非流式请求模板

```swift
struct ChatCompletionRequest: Encodable {
    struct Message: Encodable { let role: String; let content: String }
    let model: String
    let messages: [Message]
    let max_tokens: Int
    let stream: Bool
    let temperature: Double?
    let reasoning_effort: String?
}

func sendChat(_ body: ChatCompletionRequest, sessionID: String, apiKey: String) async throws -> Data {
    var req = URLRequest(url: URL(string: "https://opencode.ai/inference/go/openai/v1/chat/completions")!)
    req.httpMethod = "POST"
    req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.setValue("pokimuse/1.0 (iOS)", forHTTPHeaderField: "User-Agent")
    req.setValue(sessionID, forHTTPHeaderField: "x-opencode-session")
    req.httpBody = try JSONEncoder().encode(body)
    let (data, resp) = try await URLSession.shared.data(for: req)
    guard let http = resp as? HTTPURLResponse else { throw URLError(.badServerResponse) }
    guard (200..<300).contains(http.statusCode) else { throw APIError(status: http.statusCode, body: data) }
    return data
}
```

响应解码要点（见 §3.1 实测结构）：
- `choices[0].message.content`：正文（可能为空，需同时检查 `finish_reason`）
- `choices[0].message.reasoning` / `reasoning_content` / `reasoning_details[].text`：推理内容，界面可选折叠展示，**不要把 reasoning 当正文入库**
- `usage.prompt_tokens`、`completion_tokens`、`completion_tokens_details.reasoning_tokens`、`usage.cost`、`usage.opencode.billing_source/list_cost/allowance/tokens`；字段可能缺失（免费模型/其它家族），解码用 optional
- 未知字段一律忽略（实测网关接受未知请求字段并返回 200，客户端也应宽松解码）

### 5.3 流式（SSE）解析要点

```swift
struct StreamChunk: Decodable {
    struct Choice: Decodable {
        struct Delta: Decodable { let role: String?; let content: String?; let reasoning: String?; let reasoning_content: String? }
        let index: Int?; let delta: Delta?; let finish_reason: String?
    }
    struct Usage: Decodable { let prompt_tokens: Int?; let completion_tokens: Int?; let cost: Double?; let opencode: OpenCodeUsage? }
    let id: String?; let choices: [Choice]?; let usage: Usage?
}

func streamChat(_ body: ChatCompletionRequest, sessionID: String, apiKey: String) async throws {
    var req = URLRequest(url: URL(string: "https://opencode.ai/inference/go/openai/v1/chat/completions")!)
    req.httpMethod = "POST"
    req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
    req.setValue("pokimuse/1.0 (iOS)", forHTTPHeaderField: "User-Agent")
    req.setValue(sessionID, forHTTPHeaderField: "x-opencode-session")
    req.httpBody = try JSONEncoder().encode(body)
    let (bytes, resp) = try await URLSession.shared.bytes(for: req)
    guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { throw APIError.from(resp) }
    var assembled = ""; var finalUsage: Usage?; var finishReason: String?
    for try await line in bytes.lines {
        // 只需处理 data: 行；忽略空行、注释(:)与 event:/id: 行
        guard line.hasPrefix("data:") else { continue }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" { break }
        guard let data = payload.data(using: .utf8) else { continue }
        // 单个事件可能跨多行；网关实测每行一个完整 JSON，容错可累积到空行再解析
        guard let chunk = try? JSONDecoder().decode(StreamChunk.self, from: data) else { continue }
        if let usage = chunk.usage { finalUsage = usage }   // 最终 chunk 或 finish chunk 上
        for c in chunk.choices ?? [] {
            if let r = c.delta?.reasoning ?? c.delta?.reasoning_content { /* 推理增量 */ }
            if let t = c.delta?.content { assembled += t }
            if let f = c.finish_reason { finishReason = f }
        }
    }
    // assembled 为完整正文；finalUsage 用来显示本次 allowance / token；
    // finishReason == "length" 且 assembled 为空 => 推理耗尽 max_tokens，应提示或重试
}
```

解析规范要点：
1. `Content-Type: text/event-stream`；按行读取（`URLSession.AsyncBytes.lines`），事件以空行结束，`data:` 后可跟 1 行 JSON；`[DONE]` 终止。
2. **不要依赖 `stream_options.include_usage`**：实测无论传 `true`/`false`/不传，最终都会带 `usage`；且 usage chunk 的 `choices` 非空。解析时应在每个 chunk 上同时检查 `choices[0].finish_reason` 与 `usage`，把「finish_reason 出现」与「usage 出现」分别处理，不要按「最后一个 chunk 必为纯 usage」写死。
3. 兼容 `reasoning`、`reasoning_content`、`reasoning_details[].text` 三种推理字段名（实测不同请求下 `hy4-flash` 返回过 `reasoning`+`reasoning_details`，带 tools/developer role 时返回 `reasoning_content`）。
4. `delta.content` 可能是 `""`（推理阶段），正文增量才是用户可见内容；`delta` 可能只含 `role`。
5. 超时/断流：把 `bytes.lines` 循环包在 `do/catch`，`URLSession` 的 `URLError.timedOut` 可按「未完成」处理；已生成内容可先展示，重试时复用同一 `x-opencode-session` 或新建。
6. `finish_reason`：`stop`（正常）、`length`（被 `max_tokens` 截断，含推理耗尽）、`tool_calls`（有工具调用）。

### 5.4 错误处理

| 状态 | 实测/文档响应体 | 客户端处理 |
| --- | --- | --- |
| 401 | `{"error":{"type":"authentication_error","message":"Invalid credential"}}`（坏 key 实测）；无认证：`{"error":{"type":"authentication_error","message":"OpenCode Go requires an API key"}}` | 清除/刷新密钥，提示重新登录 |
| 400（缺 session） | `{"type":"error","error":{"type":"MissingSessionID","message":"Request is missing x-opencode-session and cannot be routed efficiently..."}}`（实测，缺失该头即 400，与 UA 无关） | 客户端生成并持久化 `ses_` 会话 ID，每个对话固定发送 |
| 400（参数错误） | 例：`{"error":{"type":"server_error","message":"Upstream request failed: [400] reasoning_effort: Invalid option: expected one of \"max\"|\"xhigh\"|\"high\"|\"medium\"|\"low\"|\"minimal\"|\"none\""}}` | 修正参数；校验枚举值 |
| 403 | 文档：无 Go 订阅或密钥不被 Go 覆盖，`{"type":"error","error":{"type":"EntitlementError","message":"... subscription required."}}`；免费层级模型在 OpenCode 外调用为 403 | 提示订阅状态；引导购买/切换 key |
| 429 | 文档：达到限额；用量端点 `status=rate-limited`、`percent=100`；可能带 `Retry-After` | 读 `Retry-After`，展示 `resetsAt` 等待时间；不自动高频重试 |
| 5xx（502/503/504） | 文档：上游失败/超时 | 指数退避重试（最多 2–3 次），保留 `x-opencode-log-id` 供排查 |

统一错误信封不唯一：部分错误是 `{"error":{"type","message"}}`（401/上游 400），Go 网关自己的错误是 `{"type":"error","error":{"type","message"}}`（MissingSessionID/EntitlementError）。解码时两种都要兼容。每个响应都带 `x-opencode-log-id`，排障时记录该值。

### 5.5 会话 ID 持久化

- 格式：文档示例 `x-opencode-session: ses_...`；本次实测使用 `ses_pokimuse_research_<16 hex>` 全部正常。建议 `ses_` + UUID 去连字符（`ses_` + 32 hex）。
- **每个会话（一次完整对话线程）一个稳定 ID**，跨多轮请求保持不变，以复用路由与 prompt cache；新建对话时生成新 ID。
- 存储：`UserDefaults` 足够（非敏感）；若每个会话一个 ID，可随会话元数据一起落库；App 重启后继续同一对话需重新读取同一 ID。
- 请求路由/缓存优化依赖该头；缺失直接 400，必须发送。

### 5.6 模型选择与限额显示建议

- **默认模型推荐：`hy4-flash`**——Go 月额度 $100（与 deepseek-v4.1-flash 并列最高）、输入 $0.07/1M 全场最低（与 muse-ember 并列，但后者原生 responses 且单价输出更高）、输出 $0.281/1M、chat-completions 原生、tools/reasoning/structured_output/temperature 均支持、`zdr=true/training=false`、实测非流式与流式均 200。
- 备选：`deepseek-v4.1-flash`（$0.15/$0.6，月额度 $100，质量更高；文档要求工作区隐私设 Global 才可用，需先确认账户设置）；`glm-5.3-flash`（$0.15/$0.5，月额度 $60，chat-completions）；`gpt-6-luna`（$0.1/$0.5，月额度 $15，原生 responses，Chat Completions 亦可）。
- 选型时用 `/v1/models` 动态过滤：`type == "chat"`，`capabilities.tools.supported == true`（如需工具），并避开 `go.training == true` 的免费贡献模型（除非用户明确同意）；`go.monthly_usage.go` 可用于展示「该模型每月可用额度」。
- 限额 UI：调 `/v1/usage` 展示三条进度（`rolling`/`weekly`/`monthly`），用 `percent` 画进度条；`status == "rate-limited"` 时禁用发送并显示 `resetsAt` 本地时间。每次聊天响应后可用 `usage.opencode.allowance` 累加「本次请求折算额度消费」，但**不要**用 `usage.cost`（Go 内恒为 0）判断消费；真实剩余以 `/v1/usage` 为准。
- 推理模型前端的显示：`completion_tokens` 含 reasoning；若显示「生成速度」应把 `reasoning_tokens` 单列；`max_tokens` 建议至少 256–512，或显式传 `reasoning_effort: "low"`（有效枚举见 §6）。

---

## 6. OpenAI 兼容字段支持情况（仅基于实测）

测试模型 `hy4-flash`，默认 `max_tokens=200`（保证 reasoning 之外有正文）。判定标准：**200 仅代表网关接受**；「生效」需要响应结构/内容佐证。

### 6.1 已验证生效

| 字段 | 实测证据 | 结论 |
| --- | --- | --- |
| `tools`（function calling） | 200，`finish_reason="tool_calls"`，`tool_calls=[{id:"chatcmpl-tool-...",type:"function",function:{name:"get_weather",arguments:"{\"city\": \"Paris\"}"}}]`，`message.content=""` | ✅ 支持 |
| `tool_choice: "auto"` / `"required"` / `{type:"function",function:{name}}` | 均 200 且返回对应 `tool_calls` | ✅ 支持（`hy4-flash` 元数据中 `choice` 列表虽为空，实测 4 种取值都可用） |
| `tool_choice: "none"` | 200，无 `tool_calls`，模型以纯文本/推理作答 | ✅ 生效 |
| `response_format: {type:"json_object"}` | 200，`content="{\"ok\":true}"` 可解析 | ✅ 生效 |
| `response_format: {type:"json_schema", ...}` | 200，`content="{\"ok\":true}"` 符合 `{ok:boolean}`，`additionalProperties:false` | ✅ 生效（单次样本；元数据中 `hy4-flash` 未标 `structured_output`，仍建议用 `glm-5.3-flash`/`deepseek-v4.1-flash` 等标 `structured_output:true` 的模型做严格结构化输出） |
| `stop: ["pong"]` | 200，`finish_reason="stop"`，`content=""`（命中停止词） | ✅ 生效 |
| `reasoning_effort` | `"low"` → 200；`"bogus"` → 400 `Upstream request failed: [400] reasoning_effort: Invalid option: expected one of "max"|"xhigh"|"high"|"medium"|"low"|"minimal"|"none"` | ✅ 支持（枚举严格校验）；注意元数据里 hy4-flash 的 effort 列表与上游枚举不完全一致 |
| `max_completion_tokens` | 200（作为 `max_tokens` 的别名路径可用；本次未区分截断差异） | ✅ 接受 |
| `temperature`、`top_p`、`presence_penalty`、`frequency_penalty`、`top_k`、`repetition_penalty` | 均 200 正常返回 | ⚠️ 接受，采样效果未做统计验证（网关可能透传或静默忽略） |
| `parallel_tool_calls: true/false` | 200；`true` 时正常单工具调用；`false` 时参数在 48 token 处被截断，未观察到并行调用 | ⚠️ 接受；未见其改变行为的证据 |
| `developer` 角色消息 | 200，正常生成正文（该请求下推理字段以 `reasoning_content` 返回） | ⚠️ 接受并可用（是否映射为 system 无直接证据） |

### 6.2 不接受/不生效（重点）

| 字段 | 实测证据 | 结论 |
| --- | --- | --- |
| `n: 2` | 200，但 `choices.length == 1`（`max_tokens=200`，`finish_reason=stop`，`content="Hi!"`） | ❌ **不生效**（只返回 1 个 choice） |
| `logprobs: true` + `top_logprobs: 2` | 200，但 `choices[0].logprobs == null`（长短两种预算均如此） | ❌ **不返回 logprobs**（字段被忽略） |
| legacy `functions` + `function_call: "auto"` | 200，但模型回答「I don't have a get_weather tool available」，`tool_calls=null`，`finish_reason=stop` | ❌ **不支持旧版 functions API**（需用 `tools`） |
| `stream_options.include_usage: false` | 200，最终 chunk 仍带 `usage` | ⚠️ 字段被忽略（usage 恒定下发） |
| `stream_options.include_usage: true` | 200，usage 附在带 `finish_reason` 且 `choices.length==1` 的最终 chunk 上，**不会**产生 OpenAI 风格的 `choices: []` 纯 usage chunk | ⚠️ 字段被忽略（默认行为已含 usage） |
| `stream_options.continuous_usage_stats: true` | 200，中间事件均无 usage（仅最终 chunk 有） | ⚠️ 被忽略 |
| `stream_options: {bogus_option: true}` | 200，正常流式返回 | ⚠️ 未知子字段被静默忽略 |
| `seed: 42` | 200，两次 `temperature:0, seed:42` 输出均为 `"4"`；响应无 `system_fingerprint`/seed 字段 | ⚠️ 接受；无回显字段，两次一致不足以证明 seed 生效 |
| `logit_bias`、`prediction`、`store`、`metadata`、`service_tier`、`modalities`、`audio` | 均 200 正常返回，无任何额外字段/错误 | ⚠️ 未知是否透传；按「宽松接受、可能静默忽略」处理 |
| 任意未知字段 `foo_bar: 1` | 200，正常返回 | 网关对未知字段宽松，不报错 |

### 6.3 额外兼容性发现

- 响应 `choices[0].message` 的推理字段不固定：基础请求返回 `reasoning` + `reasoning_details[]`；带 `tools` 或 `developer` 角色的请求返回 `reasoning_content`。iOS 解码三个键都要兼容。
- 响应缺少 `system_fingerprint`、`service_tier` 等 OpenAI 固定字段；客户端模型结构体不要把它们设为必填。
- 流式 chunk 的 `delta` 恒含 `role`（每片都有），解析时按增量拼接 `content`/`reasoning`，不要重复覆盖。

---

## 7. 结论速览

- **Base URL**：`https://opencode.ai/inference/go`；Chat Completions：`/openai/v1/chat/completions`；模型：`/v1/models`；用量：`/v1/usage`
- **认证**：`Authorization: Bearer <key>`；**必带** `x-opencode-session`（缺失 400 `MissingSessionID`）；UA 用自定义客户端标识
- **模型**：共 38（30 文本 chat + 5 decision + 3 embedding）；完整元数据以 `GET /v1/models` 为准
- **默认模型**：`hy4-flash`（$0.07/$0.281 每 1M，Go 月额度 $100，chat-completions 原生，tools/reasoning/structured_output 可用，ZDR）
- **计费字段**：`usage.cost`（Go 内为 0）、`usage.opencode.{billing_source,list_cost,allowance,tokens}`；额度进度以 `/v1/usage` 的 `rolling/weekly/monthly percent` 为准
- **兼容性**：`tools`/`tool_choice`/`response_format`/`stop`/`reasoning_effort` 可用；`n>1`、`logprobs`、旧版 `functions` 不生效；`stream_options` 被忽略且 usage 恒随最终 chunk 下发；推理字段兼容 `reasoning`/`reasoning_content`/`reasoning_details`
