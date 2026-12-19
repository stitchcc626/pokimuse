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
    var inputModalities: [String]?
    var outputModalities: [String]?

    init(id: String, name: String, type: String, recommendedAPI: String?,
         apiBaseURLs: [String: String], supportsImage: Bool, reasoning: Bool,
         efforts: [String], contextWindow: Int?, maxTokens: Int?,
         inputModalities: [String]? = nil, outputModalities: [String]? = nil) {
        self.id = id
        self.name = name
        self.type = type
        self.recommendedAPI = recommendedAPI
        self.apiBaseURLs = apiBaseURLs
        self.supportsImage = supportsImage
        self.reasoning = reasoning
        self.efforts = efforts
        self.contextWindow = contextWindow
        self.maxTokens = maxTokens
        self.inputModalities = inputModalities
        self.outputModalities = outputModalities
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, type, recommendedAPI, apiBaseURLs, supportsImage, reasoning, efforts
        case contextWindow, maxTokens, inputModalities, outputModalities
    }

    /// Tolerant decoding: a cache written by an older build may lack newer fields, and a missing
    /// optional field must not discard the whole cached list.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys, _ type: T.Type, _ fallback: T) -> T {
            (try? container.decodeIfPresent(type, forKey: key)) ?? fallback
        }
        func optional<T: Decodable>(_ key: CodingKeys, _ type: T.Type) -> T? {
            try? container.decodeIfPresent(type, forKey: key)
        }
        func optionalInt(_ key: CodingKeys) -> Int? {
            if let int = try? container.decodeIfPresent(Int.self, forKey: key) { return int }
            if let double = try? container.decodeIfPresent(Double.self, forKey: key) { return Int(double) }
            if let string = try? container.decodeIfPresent(String.self, forKey: key) { return Int(string) }
            return nil
        }
        let decodedID = try container.decode(String.self, forKey: .id)
        id = decodedID
        let decodedName = value(.name, String.self, decodedID)
        name = decodedName.isEmpty ? decodedID : decodedName
        type = value(.type, String.self, "chat").lowercased()
        recommendedAPI = optional(.recommendedAPI, String.self)
        apiBaseURLs = value(.apiBaseURLs, [String: String].self, [:])
        supportsImage = value(.supportsImage, Bool.self, false)
        reasoning = value(.reasoning, Bool.self, false)
        efforts = value(.efforts, [String].self, [])
        contextWindow = optionalInt(.contextWindow)
        maxTokens = optionalInt(.maxTokens)
        inputModalities = optional(.inputModalities, [String].self)
        outputModalities = optional(.outputModalities, [String].self)
    }
}

/// The Go model list: read from the gateway, kept in the app's settings for a day, and backed by a
/// bundled copy of all 38 models (30 chat, 5 decision, 3 embedding) so routing and info work before
/// the first read and offline. The list is metadata only; no key is stored here.
enum OpenCodeGoModels {
    private static let storePrefix = "opencodeGo.models."
    private static let fetchedPrefix = "opencodeGo.modelsAt."
    static let lifetime: TimeInterval = 24 * 60 * 60

    /// All models known when this build was made (the Go list's 38 entries, December 2026).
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
        // Decision models (System One).
        OpenCodeGoModelInfo(id: "jev-1.14", name: "Jev 1.14", type: "decision", recommendedAPI: "systemone", apiBaseURLs: ["systemone": "https://opencode.ai/inference/go/systemone/v1"], supportsImage: true, reasoning: false, efforts: [], contextWindow: 64000, maxTokens: nil),
        OpenCodeGoModelInfo(id: "jev-1.16", name: "Jev 1.16", type: "decision", recommendedAPI: "systemone", apiBaseURLs: ["systemone": "https://opencode.ai/inference/go/systemone/v1"], supportsImage: true, reasoning: false, efforts: [], contextWindow: 64000, maxTokens: nil),
        OpenCodeGoModelInfo(id: "gemini-decision-1", name: "Gemini Decision 1", type: "decision", recommendedAPI: "systemone", apiBaseURLs: ["systemone": "https://opencode.ai/inference/go/systemone/v1"], supportsImage: true, reasoning: false, efforts: [], contextWindow: 262144, maxTokens: nil),
        OpenCodeGoModelInfo(id: "gemini-decision-2", name: "Gemini Decision 2", type: "decision", recommendedAPI: "systemone", apiBaseURLs: ["systemone": "https://opencode.ai/inference/go/systemone/v1"], supportsImage: true, reasoning: false, efforts: [], contextWindow: 262144, maxTokens: nil),
        OpenCodeGoModelInfo(id: "gpt-6-luna-decision", name: "GPT-6 Luna Decision", type: "decision", recommendedAPI: "systemone", apiBaseURLs: ["systemone": "https://opencode.ai/inference/go/systemone/v1"], supportsImage: true, reasoning: false, efforts: [], contextWindow: 1050000, maxTokens: 128000),
        // Embedding models.
        OpenCodeGoModelInfo(id: "text-embedding-3-small", name: "text-embedding-3-small", type: "embedding", recommendedAPI: "embeddings", apiBaseURLs: ["embeddings": "https://opencode.ai/inference/go/openai/v1"], supportsImage: false, reasoning: false, efforts: [], contextWindow: 8192, maxTokens: 0),
        OpenCodeGoModelInfo(id: "qwen3-embedding-8b", name: "Qwen3 Embedding 8B", type: "embedding", recommendedAPI: "embeddings", apiBaseURLs: ["embeddings": "https://opencode.ai/inference/go/openai/v1"], supportsImage: false, reasoning: false, efforts: [], contextWindow: 32768, maxTokens: 0),
        OpenCodeGoModelInfo(id: "gemini-embedding-2", name: "Gemini Embedding 2", type: "embedding", recommendedAPI: "embeddings", apiBaseURLs: ["embeddings": "https://opencode.ai/inference/go/openai/v1"], supportsImage: false, reasoning: false, efforts: [], contextWindow: 8192, maxTokens: 3072),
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

    /// The provider's models: the gateway's list when it has been read, else the bundled 38 models.
    static func models(providerID: UUID, storage: PokiStorage = .live) -> [OpenCodeGoModelInfo] {
        let saved = cached(providerID, storage: storage)
        return saved.isEmpty ? bundled : saved
    }

    /// Every model of the provider (chat, decision and embedding).
    static func allModels(providerID: UUID, storage: PokiStorage = .live) -> [OpenCodeGoModelInfo] {
        models(providerID: providerID, storage: storage)
    }

    /// The chat models (type == chat). All of them are returned; being ticked is decided by the pickers.
    static func chatModels(providerID: UUID, storage: PokiStorage = .live) -> [OpenCodeGoModelInfo] {
        models(providerID: providerID, storage: storage).filter { $0.type.lowercased() == "chat" }
    }

    /// The decision models (System One; type == decision).
    static func decisionModels(providerID: UUID, storage: PokiStorage = .live) -> [OpenCodeGoModelInfo] {
        models(providerID: providerID, storage: storage).filter { $0.type.lowercased() == "decision" }
    }

    /// The embedding models (type == embedding).
    static func embeddingModels(providerID: UUID, storage: PokiStorage = .live) -> [OpenCodeGoModelInfo] {
        models(providerID: providerID, storage: storage).filter { $0.type.lowercased() == "embedding" }
    }

    /// One model's entry of any type: the gateway's list first, then the bundled copy.
    static func info(_ id: String, providerID: UUID, storage: PokiStorage = .live) -> OpenCodeGoModelInfo? {
        cached(providerID, storage: storage).first { $0.id == id } ?? bundledByID[id]
    }

    /// Whether OpenCode Go serves the model as a chat model (not a decision or embedding model).
    /// A model id the list and the bundled table do not know is assumed to be a chat model, so a
    /// model the owner typed in still reaches the gateway instead of disappearing from the pickers.
    static func isChatModel(_ id: String, providerID: UUID, storage: PokiStorage = .live) -> Bool {
        guard let entry = info(id, providerID: providerID, storage: storage) else { return true }
        return entry.type.lowercased() == "chat"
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

    // MARK: Parsing

    /// A JSON number or numeric string as an Int. JSONSerialization hands numbers out as NSNumber,
    /// while an in-memory fixture may hold an Int or a Double; all are accepted.
    static func intValue(_ value: Any?) -> Int? {
        guard let value else { return nil }
        if let number = value as? NSNumber { return number.intValue }
        if let int = value as? Int { return int }
        if let double = value as? Double { return Int(double) }
        if let string = value as? String { return Int(string.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    private static func boolValue(_ value: Any?) -> Bool? {
        guard let value else { return nil }
        if let number = value as? NSNumber { return number.boolValue }
        if let bool = value as? Bool { return bool }
        if let string = value as? String {
            switch string.lowercased() {
            case "true", "1", "yes": return true
            case "false", "0", "no": return false
            default: return nil
            }
        }
        return nil
    }

    private static func stringValue(_ value: Any?) -> String? {
        guard let string = value as? String else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func stringList(_ value: Any?) -> [String] {
        if let strings = value as? [String] { return strings }
        if let items = value as? [Any] { return items.compactMap { $0 as? String } }
        if let single = value as? String { return [single] }
        return []
    }

    /// Parses the gateway's model list (all 38 entries: chat, decision and embedding). An empty or
    /// malformed body is rejected so the last list stays. Empty limits and unusual api entries are
    /// tolerated: the missing field stays nil and the model keeps its other metadata.
    static func parse(_ data: Data) -> [OpenCodeGoModelInfo]? {
        guard let object = try? JSONSerialization.jsonObject(with: data) else { return nil }
        let items: [[String: Any]]
        if let json = object as? [String: Any], let list = json["data"] as? [[String: Any]] {
            items = list
        } else if let list = object as? [[String: Any]] {
            items = list
        } else {
            return nil
        }
        var out: [OpenCodeGoModelInfo] = []
        var seen = Set<String>()
        for item in items {
            guard let id = stringValue(item["id"]), seen.insert(id).inserted else { continue }
            let name = stringValue(item["name"]) ?? id
            let type = (stringValue(item["type"]) ?? "chat").lowercased()
            let recommended = stringValue(item["recommended_api"])?.lowercased()
            var bases: [String: String] = [:]
            if let apis = item["api"] as? [String: Any] {
                for (key, value) in apis {
                    let apiName = key.lowercased()
                    if let entry = value as? [String: Any] {
                        if let url = stringValue(entry["base_url"]) {
                            bases[apiName] = url
                        } else if let urls = entry["base_urls"] as? [String], let first = urls.first(where: { !$0.isEmpty }) {
                            bases[apiName] = first
                        }
                    } else if let url = stringValue(value) {
                        bases[apiName] = url
                    }
                }
            }
            let modalities = item["modalities"] as? [String: Any]
            let rawInputs = stringList(modalities?["input"])
            let rawOutputs = stringList(modalities?["output"])
            let inputs = rawInputs.isEmpty ? ["text"] : rawInputs
            let outputs = rawOutputs.isEmpty ? ["text"] : rawOutputs
            let supportsImage = inputs.contains { $0.lowercased().hasPrefix("image/") }
            var reasoning = false
            var efforts: [String] = []
            let capabilities = item["capabilities"] as? [String: Any]
            if let reasoningEntry = capabilities?["reasoning"] as? [String: Any] {
                reasoning = boolValue(reasoningEntry["supported"]) ?? false
                efforts = stringList(reasoningEntry["effort"])
                if efforts.isEmpty { efforts = stringList(reasoningEntry["efforts"]) }
            } else if let flag = boolValue(capabilities?["reasoning"]) {
                reasoning = flag
            } else if let flag = boolValue(item["reasoning"]) {
                reasoning = flag
            }
            let limit = item["limit"] as? [String: Any]
            out.append(OpenCodeGoModelInfo(
                id: id, name: name, type: type, recommendedAPI: recommended, apiBaseURLs: bases,
                supportsImage: supportsImage, reasoning: reasoning, efforts: efforts,
                contextWindow: intValue(limit?["context"]), maxTokens: intValue(limit?["output"]),
                inputModalities: inputs, outputModalities: outputs))
        }
        return out.isEmpty ? nil : out
    }

    // MARK: Reading the list

    /// Reads https://opencode.ai/inference/go/v1/models. The endpoint answers without a key, so a
    /// key is sent only when one is saved; the request stays pinned to opencode.ai and refuses
    /// redirects (OpenCodeGo.request/send); errors carry no key. On success the full list (all 38
    /// models) is cached and the chat models are listed and ticked for the chat/voice/senses pickers.
    @MainActor
    @discardableResult
    static func refresh(providerID: UUID, storage: PokiStorage = .live, session: URLSession = .shared) async throws -> Int {
        guard let provider = CustomProviders.provider(providerID, storage: storage), OpenCodeGo.isGo(provider) else {
            throw OpenCodeGo.Failure.untrustedAddress
        }
        let key = CustomProviders.key(providerID, storage: storage)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let requestKey: String? = key.isEmpty ? nil : key
        guard let request = OpenCodeGo.request(OpenCodeGo.modelsURL, key: requestKey) else { throw OpenCodeGo.Failure.untrustedAddress }
        let data: Data
        let http: HTTPURLResponse
        do { (data, http) = try await OpenCodeGo.send(request, session: session) }
        catch let failure as OpenCodeGo.Failure { throw failure }
        catch { throw OpenCodeGo.Failure.network }
        if http.statusCode == 401 || http.statusCode == 403 { throw OpenCodeGo.Failure.unauthorized }
        if http.statusCode == 404 { throw OpenCodeGo.Failure.notFound }
        guard (200..<300).contains(http.statusCode) else { throw OpenCodeGo.Failure.server(http.statusCode) }
        guard let list = parse(data) else { throw OpenCodeGo.Failure.badPayload }
        // The key or provider may have changed while the list was in flight: do not store a stale list.
        try Task.checkCancellation()
        guard let current = CustomProviders.provider(providerID, storage: storage), OpenCodeGo.isGo(current),
              (CustomProviders.key(providerID, storage: storage)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") == key else {
            throw CancellationError()
        }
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
        // Everything the gateway lists as chat is ticked, merged with the owner's existing ticks, so
        // all 30 chat models reach the Chat, Voice, Decisions and Senses pickers.
        mergeEnabled(chatIDs: chatIDs, providerID: providerID, storage: storage)
        ModelKeys.saved += 1
        return chatIDs.count
    }

    /// Adds every fetched chat model's choice id to models.enabled.custom, keeping every existing tick.
    private static func mergeEnabled(chatIDs: [String], providerID: UUID, storage: PokiStorage) {
        var enabled: [String]
        if let saved = storage.defaults.stringArray(forKey: "models.enabled.custom") {
            enabled = saved
        } else {
            enabled = Array(ModelCatalog.enabled(.custom, storage: storage))
        }
        var seen = Set(enabled)
        for id in chatIDs {
            let choice = CustomProviders.choiceID(providerID, id)
            if seen.insert(choice).inserted { enabled.append(choice) }
        }
        storage.defaults.set(enabled, forKey: "models.enabled.custom")
    }

    /// Reads the list when it is missing or a day old; a failure keeps the last list and the bundled one.
    static func refreshIfNeeded(providerID: UUID, storage: PokiStorage = .live, session: URLSession = .shared) async {
        guard isStale(providerID: providerID, storage: storage) else { return }
        _ = try? await refresh(providerID: providerID, storage: storage, session: session)
    }

    /// The model ids OpenCode Go's own gateway lists as chat models, for a provider whose list was read.
    static func chatIDs(providerID: UUID, storage: PokiStorage = .live) -> [String] {
        chatModels(providerID: providerID, storage: storage).map(\.id)
    }
}
