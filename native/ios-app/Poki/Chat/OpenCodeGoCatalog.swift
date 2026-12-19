import Foundation

/// One model as OpenCode Go's own list names it (https://opencode.ai/inference/go/v1/models):
/// its type (chat, decision, embedding), the API it recommends, every API's base address under
/// https://opencode.ai/inference/go, its inputs, reasoning efforts and limits. Never a secret.
struct OpenCodeGoModelInfo: Codable, Equatable, Sendable {
    var id: String
    var name: String
    var type: String
    var recommendedAPI: String?
    var apiBaseURLs: [String: String]
    var supportsImage: Bool
    var reasoning: Bool
    var efforts: [String]
    var contextWindow: Int?
    var maxTokens: Int?
}

/// The Go model list: read from the gateway with the provider's key, kept in the app's settings for a
/// day, and backed by a bundled copy of the chat models so routing works before the first read, offline,
/// and for a model added to a bundled shape. The list is metadata only; no key is stored here.
enum OpenCodeGoModels {
    private static let storePrefix = "opencodeGo.models."
    private static let fetchedPrefix = "opencodeGo.modelsAt."
    static let lifetime: TimeInterval = 24 * 60 * 60

    /// Chat models known when this build was made (the Go list's chat entries, December 2026).
    /// Decision and embedding models are deliberately left out: they use other APIs.
    static let bundled: [OpenCodeGoModelInfo] = [
        OpenCodeGoModelInfo(id: "deepseek-v4.1-flash", name: "DeepSeek V4.1 Flash 1214", type: "chat", recommendedAPI: "chat-completions", apiBaseURLs: ["chat-completions": "https://opencode.ai/inference/go/openai/v1"], supportsImage: true, reasoning: true, efforts: ["low", "high", "max"], contextWindow: 1000000, maxTokens: 384000),
        OpenCodeGoModelInfo(id: "deepseek-v4-pro", name: "DeepSeek V4 Pro", type: "chat", recommendedAPI: "chat-completions", apiBaseURLs: ["chat-completions": "https://opencode.ai/inference/go/openai/v1"], supportsImage: false, reasoning: true, efforts: ["high", "max"], contextWindow: 1000000, maxTokens: 384000),
        OpenCodeGoModelInfo(id: "glm-5.3", name: "GLM-5.3", type: "chat", recommendedAPI: "chat-completions", apiBaseURLs: ["chat-completions": "https://opencode.ai/inference/go/openai/v1"], supportsImage: false, reasoning: true, efforts: ["low", "high", "max"], contextWindow: 1000000, maxTokens: 131072),
        OpenCodeGoModelInfo(id: "grok-4.7", name: "Grok 4.7", type: "chat", recommendedAPI: "responses", apiBaseURLs: ["responses": "https://opencode.ai/inference/go/openai/v1"], supportsImage: true, reasoning: true, efforts: ["low", "medium", "high", "xhigh"], contextWindow: 500000, maxTokens: 500000),
        OpenCodeGoModelInfo(id: "glm-5.3-flash", name: "GLM-5.3-Flash", type: "chat", recommendedAPI: "chat-completions", apiBaseURLs: ["chat-completions": "https://opencode.ai/inference/go/openai/v1"], supportsImage: true, reasoning: true, efforts: ["low", "high", "max"], contextWindow: 1000000, maxTokens: 131072),
        OpenCodeGoModelInfo(id: "gpt-5.6-luna", name: "GPT-5.6 Luna", type: "chat", recommendedAPI: "responses", apiBaseURLs: ["responses": "https://opencode.ai/inference/go/openai/v1"], supportsImage: true, reasoning: true, efforts: ["none", "low", "medium", "high", "xhigh", "max"], contextWindow: 1050000, maxTokens: 128000),
        OpenCodeGoModelInfo(id: "gpt-6-luna", name: "GPT-6 Luna", type: "chat", recommendedAPI: "responses", apiBaseURLs: ["responses": "https://opencode.ai/inference/go/openai/v1"], supportsImage: true, reasoning: true, efforts: ["none", "low", "medium", "high", "xhigh", "max"], contextWindow: 1050000, maxTokens: 128000),
        OpenCodeGoModelInfo(id: "claude-haiku-5-5", name: "Claude Haiku 5.5", type: "chat", recommendedAPI: "messages", apiBaseURLs: ["messages": "https://opencode.ai/inference/go/anthropic/v1"], supportsImage: true, reasoning: true, efforts: ["low", "medium", "high", "xhigh", "max"], contextWindow: 1000000, maxTokens: 128000),
        OpenCodeGoModelInfo(id: "kimi-k3", name: "Kimi K3", type: "chat", recommendedAPI: "chat-completions", apiBaseURLs: ["chat-completions": "https://opencode.ai/inference/go/openai/v1"], supportsImage: true, reasoning: true, efforts: ["max"], contextWindow: 1048576, maxTokens: 1048576),
        OpenCodeGoModelInfo(id: "mimo-v2.6-flash", name: "MiMo-V2.6-Flash", type: "chat", recommendedAPI: "chat-completions", apiBaseURLs: ["chat-completions": "https://opencode.ai/inference/go/openai/v1"], supportsImage: true, reasoning: true, efforts: [], contextWindow: 1048576, maxTokens: 131072),
        OpenCodeGoModelInfo(id: "mimo-v2.6-pro", name: "MiMo-V2.6-Pro", type: "chat", recommendedAPI: "chat-completions", apiBaseURLs: ["chat-completions": "https://opencode.ai/inference/go/openai/v1"], supportsImage: true, reasoning: true, efforts: [], contextWindow: 1048576, maxTokens: 131072),
        OpenCodeGoModelInfo(id: "minimax-m3", name: "MiniMax-M3", type: "chat", recommendedAPI: "messages", apiBaseURLs: ["messages": "https://opencode.ai/inference/go/anthropic/v1"], supportsImage: true, reasoning: true, efforts: [], contextWindow: 1000000, maxTokens: 131072),
        OpenCodeGoModelInfo(id: "minimax-m3.1-flash", name: "MiniMax M3.1 Flash", type: "chat", recommendedAPI: "chat-completions", apiBaseURLs: ["chat-completions": "https://opencode.ai/inference/go/openai/v1"], supportsImage: true, reasoning: true, efforts: ["low", "medium", "high", "xhigh", "max"], contextWindow: 1000000, maxTokens: 524288),
        OpenCodeGoModelInfo(id: "qwen3.8-max", name: "Qwen3.8 Max", type: "chat", recommendedAPI: "messages", apiBaseURLs: ["messages": "https://opencode.ai/inference/go/anthropic/v1"], supportsImage: true, reasoning: true, efforts: ["low", "medium", "xhigh"], contextWindow: 1000000, maxTokens: 131072),
        OpenCodeGoModelInfo(id: "qwen3.8-flash", name: "Qwen3.8 Flash", type: "chat", recommendedAPI: "messages", apiBaseURLs: ["messages": "https://opencode.ai/inference/go/anthropic/v1"], supportsImage: true, reasoning: true, efforts: ["low", "medium", "xhigh"], contextWindow: 1000000, maxTokens: 131072),
        OpenCodeGoModelInfo(id: "qwen3.7-plus", name: "Qwen3.7 Plus", type: "chat", recommendedAPI: "messages", apiBaseURLs: ["messages": "https://opencode.ai/inference/go/anthropic/v1"], supportsImage: true, reasoning: true, efforts: [], contextWindow: 1000000, maxTokens: 65536),
        OpenCodeGoModelInfo(id: "kimi-k3.1-pro", name: "Kimi K3.1 Pro", type: "chat", recommendedAPI: "chat-completions", apiBaseURLs: ["chat-completions": "https://opencode.ai/inference/go/openai/v1"], supportsImage: true, reasoning: true, efforts: ["low", "high", "max"], contextWindow: 1048576, maxTokens: 1048576),
        OpenCodeGoModelInfo(id: "iceman-contributor-free", name: "Iceman Contributor Free", type: "chat", recommendedAPI: "chat-completions", apiBaseURLs: ["chat-completions": "https://opencode.ai/inference/go/openai/v1"], supportsImage: false, reasoning: true, efforts: [], contextWindow: 1048576, maxTokens: 131072),
        OpenCodeGoModelInfo(id: "gemini-4-argon", name: "Gemini 4 Argon", type: "chat", recommendedAPI: "interactions", apiBaseURLs: ["generate-content": "https://opencode.ai/inference/go/google/v1beta", "interactions": "https://opencode.ai/inference/go/google/v1beta"], supportsImage: true, reasoning: true, efforts: ["low", "medium", "high"], contextWindow: 1048576, maxTokens: 65536),
        OpenCodeGoModelInfo(id: "hy4", name: "Hy4", type: "chat", recommendedAPI: "chat-completions", apiBaseURLs: ["chat-completions": "https://opencode.ai/inference/go/openai/v1"], supportsImage: true, reasoning: true, efforts: ["none", "high"], contextWindow: 1048576, maxTokens: 65536),
        OpenCodeGoModelInfo(id: "qwen4-max", name: "Qwen4 Max", type: "chat", recommendedAPI: "messages", apiBaseURLs: ["messages": "https://opencode.ai/inference/go/anthropic/v1"], supportsImage: true, reasoning: true, efforts: ["low", "high", "xhigh"], contextWindow: 1000000, maxTokens: 262144),
        OpenCodeGoModelInfo(id: "longcat-2.5", name: "LongCat-2.5", type: "chat", recommendedAPI: "chat-completions", apiBaseURLs: ["chat-completions": "https://opencode.ai/inference/go/openai/v1"], supportsImage: true, reasoning: true, efforts: [], contextWindow: 1000000, maxTokens: 262144),
        OpenCodeGoModelInfo(id: "step-5", name: "Step 5", type: "chat", recommendedAPI: "chat-completions", apiBaseURLs: ["chat-completions": "https://opencode.ai/inference/go/openai/v1"], supportsImage: true, reasoning: true, efforts: ["low", "medium", "high", "xhigh", "max"], contextWindow: 1000000, maxTokens: 65536),
        OpenCodeGoModelInfo(id: "hy4-flash", name: "Hy4 flash", type: "chat", recommendedAPI: "chat-completions", apiBaseURLs: ["chat-completions": "https://opencode.ai/inference/go/openai/v1"], supportsImage: true, reasoning: true, efforts: ["none", "high"], contextWindow: 1048576, maxTokens: 65536),
        OpenCodeGoModelInfo(id: "beam-contributor", name: "Beam Contributor", type: "chat", recommendedAPI: "chat-completions", apiBaseURLs: ["chat-completions": "https://opencode.ai/inference/go/openai/v1"], supportsImage: false, reasoning: true, efforts: ["low", "medium", "high", "xhigh", "max"], contextWindow: 1048576, maxTokens: 131072),
        OpenCodeGoModelInfo(id: "glm-5.4", name: "GLM-5.4", type: "chat", recommendedAPI: "chat-completions", apiBaseURLs: ["chat-completions": "https://opencode.ai/inference/go/openai/v1"], supportsImage: true, reasoning: true, efforts: ["low", "high", "max"], contextWindow: 1000000, maxTokens: 131072),
        OpenCodeGoModelInfo(id: "minimax-m4", name: "MiniMax M4", type: "chat", recommendedAPI: "chat-completions", apiBaseURLs: ["chat-completions": "https://opencode.ai/inference/go/openai/v1", "messages": "https://opencode.ai/inference/go/anthropic/v1"], supportsImage: true, reasoning: true, efforts: ["low", "medium", "high", "xhigh", "max"], contextWindow: 1000000, maxTokens: 262144),
        OpenCodeGoModelInfo(id: "subq-savant-1.4-free", name: "SubQ Savant 1.4 Free", type: "chat", recommendedAPI: "responses", apiBaseURLs: ["responses": "https://opencode.ai/inference/go/openai/v1"], supportsImage: true, reasoning: true, efforts: ["low", "high", "max"], contextWindow: 4194304, maxTokens: 4194304),
        OpenCodeGoModelInfo(id: "muse-ember-1.1", name: "Muse Ember 1.1", type: "chat", recommendedAPI: "responses", apiBaseURLs: ["responses": "https://opencode.ai/inference/go/openai/v1"], supportsImage: true, reasoning: true, efforts: ["minimal", "low", "medium", "high", "xhigh", "max"], contextWindow: 1048576, maxTokens: 270000),
        OpenCodeGoModelInfo(id: "deepseek-v4.1-flash-fast", name: "DeepSeek V4.1 Flash 1214 Fast", type: "chat", recommendedAPI: "chat-completions", apiBaseURLs: ["chat-completions": "https://opencode.ai/inference/go/openai/v1"], supportsImage: true, reasoning: true, efforts: ["low", "high", "max"], contextWindow: 1000000, maxTokens: 384000),
    ]

    static let bundledByID: [String: OpenCodeGoModelInfo] = Dictionary(uniqueKeysWithValues: bundled.map { ($0.id, $0) })

    private static func storeKey(_ providerID: UUID) -> String { storePrefix + providerID.uuidString }
    private static func fetchedKey(_ providerID: UUID) -> String { fetchedPrefix + providerID.uuidString }

    /// The list read from the gateway for this provider, else none.
    static func cached(_ providerID: UUID, storage: PokiStorage = .live) -> [OpenCodeGoModelInfo] {
        guard let data = storage.defaults.data(forKey: storeKey(providerID)),
              let list = try? JSONDecoder().decode([OpenCodeGoModelInfo].self, from: data) else { return [] }
        return list
    }

    /// The provider's models: the gateway's list when it has been read, else the bundled chat models.
    static func models(providerID: UUID, storage: PokiStorage = .live) -> [OpenCodeGoModelInfo] {
        let saved = cached(providerID, storage: storage)
        return saved.isEmpty ? bundled : saved
    }

    /// The chat models a model-use picker offers for this provider.
    static func chatModels(providerID: UUID, storage: PokiStorage = .live) -> [OpenCodeGoModelInfo] {
        models(providerID: providerID, storage: storage).filter { $0.type == "chat" }
    }

    /// One model's entry: the gateway's list first, then the bundled copy.
    static func info(_ id: String, providerID: UUID, storage: PokiStorage = .live) -> OpenCodeGoModelInfo? {
        cached(providerID, storage: storage).first { $0.id == id } ?? bundledByID[id]
    }

    /// Whether OpenCode Go serves the model as a chat model (not a decision or embedding model).
    /// A model id the list and the bundled table do not know is assumed to be a chat model, so a
    /// model the owner typed in still reaches the gateway instead of disappearing from the pickers.
    static func isChatModel(_ id: String, providerID: UUID, storage: PokiStorage = .live) -> Bool {
        guard let entry = info(id, providerID: providerID, storage: storage) else { return true }
        return entry.type == "chat"
    }

    /// The name OpenCode gives the model, else its id.
    static func displayName(_ id: String, providerID: UUID, storage: PokiStorage = .live) -> String {
        guard let name = info(id, providerID: providerID, storage: storage)?.name, !name.isEmpty else { return id }
        return name
    }

    /// The list is missing or a day old.
    static func isStale(providerID: UUID, now: Date = Date(), storage: PokiStorage = .live) -> Bool {
        if cached(providerID, storage: storage).isEmpty { return true }
        let at = storage.defaults.double(forKey: fetchedKey(providerID))
        return at == 0 || now.timeIntervalSince1970 - at > lifetime
    }

    /// Parses the gateway's model list. An empty or malformed body is rejected so the last list stays.
    static func parse(_ data: Data) -> [OpenCodeGoModelInfo]? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = json["data"] as? [[String: Any]] else { return nil }
        var out: [OpenCodeGoModelInfo] = []
        for item in items {
            guard let id = item["id"] as? String, !id.isEmpty else { continue }
            let name = (item["name"] as? String) ?? id
            let type = (item["type"] as? String) ?? "chat"
            let recommended = item["recommended_api"] as? String
            var bases: [String: String] = [:]
            if let apis = item["api"] as? [String: Any] {
                for (key, value) in apis {
                    guard let entry = value as? [String: Any], let url = entry["base_url"] as? String else { continue }
                    bases[key] = url
                }
            }
            let inputs = ((item["modalities"] as? [String: Any])?["input"] as? [String]) ?? ["text"]
            let supportsImage = inputs.contains { $0.hasPrefix("image/") }
            let capabilities = item["capabilities"] as? [String: Any]
            let reasoningEntry = capabilities?["reasoning"] as? [String: Any]
            let reasoning = (reasoningEntry?["supported"] as? Bool) ?? false
            let efforts = (reasoningEntry?["effort"] as? [String]) ?? []
            let limit = item["limit"] as? [String: Any]
            out.append(OpenCodeGoModelInfo(
                id: id, name: name, type: type, recommendedAPI: recommended, apiBaseURLs: bases,
                supportsImage: supportsImage, reasoning: reasoning, efforts: efforts,
                contextWindow: (limit?["context"] as? NSNumber)?.intValue,
                maxTokens: (limit?["output"] as? NSNumber)?.intValue))
        }
        return out.isEmpty ? nil : out
    }

    /// Reads https://opencode.ai/inference/go/v1/models with the provider's key. The request is pinned
    /// to opencode.ai and refuses redirects (OpenCodeGo.request/send); errors carry no key.
    @MainActor
    @discardableResult
    static func refresh(providerID: UUID, storage: PokiStorage = .live) async throws -> Int {
        guard let provider = CustomProviders.provider(providerID, storage: storage), OpenCodeGo.isGo(provider) else {
            throw OpenCodeGo.Failure.untrustedAddress
        }
        guard let key = CustomProviders.key(providerID, storage: storage), !key.isEmpty else { throw OpenCodeGo.Failure.noKey }
        guard let request = OpenCodeGo.request(OpenCodeGo.modelsURL, key: key) else { throw OpenCodeGo.Failure.untrustedAddress }
        let data: Data
        let http: HTTPURLResponse
        do { (data, http) = try await OpenCodeGo.send(request) }
        catch let failure as OpenCodeGo.Failure { throw failure }
        catch { throw OpenCodeGo.Failure.network }
        if http.statusCode == 401 || http.statusCode == 403 { throw OpenCodeGo.Failure.unauthorized }
        if http.statusCode == 404 { throw OpenCodeGo.Failure.notFound }
        guard (200..<300).contains(http.statusCode) else { throw OpenCodeGo.Failure.server(http.statusCode) }
        guard let list = parse(data) else { throw OpenCodeGo.Failure.badPayload }
        // The key or provider may have changed while the list was in flight: do not store a stale list.
        try Task.checkCancellation()
        guard CustomProviders.provider(providerID, storage: storage)?.primary?.normalized != nil,
              CustomProviders.key(providerID, storage: storage) == key else { throw CancellationError() }
        guard let encoded = try? JSONEncoder().encode(list) else { throw OpenCodeGo.Failure.badPayload }
        storage.defaults.set(encoded, forKey: storeKey(providerID))
        storage.defaults.set(Date().timeIntervalSince1970, forKey: fetchedKey(providerID))
        // Chat's model list reads this key (ModelCatalog.listedCustom). Fill it from the same trusted
        // response with chat models only, so decision and embedding models never enter the chat picker
        // and the model list needs no second request.
        let chatIDs = list.filter { $0.type == "chat" }.map(\.id)
        storage.defaults.set(chatIDs, forKey: "models.listed.custom.\(providerID.uuidString)")
        storage.defaults.set(Date().timeIntervalSince1970, forKey: "models.listedAt.custom.\(providerID.uuidString)")
        storage.defaults.removeObject(forKey: "models.failedAt.custom.\(providerID.uuidString)")
        storage.defaults.removeObject(forKey: "models.failures.custom.\(providerID.uuidString)")
        ModelKeys.saved += 1
        return chatIDs.count
    }

    /// Reads the list when it is missing or a day old; a failure keeps the last list and the bundled one.
    static func refreshIfNeeded(providerID: UUID, storage: PokiStorage = .live) async {
        guard isStale(providerID: providerID, storage: storage) else { return }
        _ = try? await refresh(providerID: providerID, storage: storage)
    }

    /// The model ids OpenCode Go's own gateway lists as chat models, for a provider whose list was read.
    static func chatIDs(providerID: UUID, storage: PokiStorage = .live) -> [String] {
        chatModels(providerID: providerID, storage: storage).map(\.id)
    }
}
