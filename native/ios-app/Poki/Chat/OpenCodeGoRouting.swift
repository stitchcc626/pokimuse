import Foundation
import PiSwiftAI

/// Sends each OpenCode Go model to the API and address it speaks.
///
/// The Go list names each model's native API and base URL under https://opencode.ai/inference/go:
/// - chat-completions -> the OpenAI Chat Completions API at .../go/openai/v1
/// - responses        -> the OpenAI Responses API at .../go/openai/v1
/// - messages         -> the Anthropic Messages API at .../go/anthropic (PiSwift appends /v1/messages)
/// - interactions / generate-content (Gemini) -> the Chat Completions API at .../go/openai/v1.
///   PiSwift's Google adapter sends the key as a ?key= query, which the Go gateway refuses (HTTP 401);
///   Go translates every text model on Chat Completions (verified with gemini-4-argon), so Gemini
///   models run there. Decision and embedding models use other APIs and are not chat models.
///
/// The returned Model keeps the custom provider's pi provider id (poki-custom:<uuid>), so the existing
/// custom-provider credential lookup sends the Go provider's own key. PiSwift adds x-opencode-session
/// because the base URL is opencode.ai.
enum OpenCodeGoRouting {
    /// The API and trusted base URL for one Go model, or nil for a model that is not a chat model.
    static func route(for info: OpenCodeGoModelInfo) -> (api: Api, baseURL: String)? {
        guard info.type.lowercased() == "chat" else { return nil }
        let recommended = (info.recommendedAPI ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var apis: [String: String] = [:]
        for (name, url) in info.apiBaseURLs { apis[name.lowercased()] = url }
        func base(_ name: String) -> String? { apis[name].flatMap { OpenCodeGo.trustedBase($0) } }
        switch recommended {
        case "chat-completions":
            if let url = base("chat-completions") { return (.openAICompletions, url) }
        case "responses":
            if let url = base("responses") { return (.openAIResponses, url) }
        case "messages":
            if let url = base("messages") { return (.anthropicMessages, OpenCodeGo.anthropicBase(url)) }
        case "interactions", "gemini", "generate-content":
            // Gemini: Go translates on Chat Completions; see the type comment.
            if let url = base("chat-completions") { return (.openAICompletions, url) }
            return (.openAICompletions, OpenCodeGo.baseURL)
        default:
            break
        }
        // The recommended API's address is missing or untrusted: take another listed, trusted API.
        if let url = base("chat-completions") { return (.openAICompletions, url) }
        if let url = base("responses") { return (.openAIResponses, url) }
        if let url = base("messages") { return (.anthropicMessages, OpenCodeGo.anthropicBase(url)) }
        if apis["interactions"] != nil || apis["generate-content"] != nil { return (.openAICompletions, OpenCodeGo.baseURL) }
        // A chat model with no usable api entry at all (an older cache or an unusual list shape)
        // falls back to the preset's own OpenAI-compatible route. A model that names only
        // untrusted addresses stays unroutable.
        if apis.isEmpty { return (.openAICompletions, OpenCodeGo.baseURL) }
        return nil
    }

    /// A short name for the API a Go model runs on, for the provider page and logs.
    static func apiLabel(_ api: Api) -> String {
        switch api {
        case .openAICompletions: "Chat Completions"
        case .openAIResponses: "Responses"
        case .anthropicMessages: "Messages"
        default: api.rawValue
        }
    }

    /// The route for a model id of a Go custom provider: the gateway's list, else the bundled table.
    static func route(modelID: String, providerID: UUID, storage: PokiStorage = .live) -> (api: Api, baseURL: String)? {
        guard let info = OpenCodeGoModels.info(modelID, providerID: providerID, storage: storage) else {
            // A model id neither list knows: the preset's default OpenAI-compatible route.
            return (.openAICompletions, OpenCodeGo.baseURL)
        }
        return route(for: info)
    }

    /// The pi model for one Go custom provider's model id. Used by ModelKeys.piModel's custom branch:
    ///
    ///     if let go = OpenCodeGoRouting.piModel(forChoice: id, storage: resolvedStorage) { return go }
    ///
    /// The choice `id` is the chat's custom choice (`custom:<provider uuid>:<model id>`).
    static func piModel(forChoice choice: String, storage: PokiStorage = .live) -> Model? {
        guard let parsed = CustomProviders.parse(choice),
              let provider = CustomProviders.provider(parsed.provider, storage: storage),
              OpenCodeGo.isGo(provider) else { return nil }
        return piModel(modelID: parsed.model, provider: provider, storage: storage)
    }

    /// The pi model for a Go provider's model id, with its own API, address, inputs, reasoning levels,
    /// prices and window. PiSwift's bundled opencode-go entry supplies what the gateway's list does not
    /// (compat flags and a vetted thinking-level map); the gateway's list wins for API, address,
    /// image input, reasoning effort list and limits.
    static func piModel(modelID: String, provider: CustomProvider, storage: PokiStorage = .live) -> Model? {
        guard OpenCodeGo.isGo(provider), !modelID.isEmpty else { return nil }
        // A model neither the gateway's list nor the bundled table knows (a model the owner typed in
        // before the list was read) goes to the preset's OpenAI-compatible address; the gateway
        // answers with a clear error if it does not serve it.
        let info = OpenCodeGoModels.info(modelID, providerID: provider.id, storage: storage)
            ?? OpenCodeGoModelInfo(id: modelID, name: modelID, type: "chat", recommendedAPI: "chat-completions",
                                   apiBaseURLs: ["chat-completions": OpenCodeGo.baseURL], supportsImage: false,
                                   reasoning: false, efforts: [], contextWindow: nil, maxTokens: nil)
        guard let route = route(for: info) else { return nil }
        let known = getModel(provider: "opencode-go", modelId: modelID)
        let inputs: [ModelInput] = info.supportsImage ? [.text, .image] : [.text]
        let reasoning = info.reasoning || (known?.reasoning ?? false)
        var levels: ThinkingLevelMap? = known?.thinkingLevelMap
        if levels == nil || levels?.isEmpty == true, reasoning { levels = thinkingLevels(info.efforts) }
        if !reasoning { levels = nil }
        let cost = known?.cost ?? ModelCost(input: 0, output: 0, cacheRead: 0, cacheWrite: 0)
        // OpenAI-compatible surfaces that pi's catalog does not describe as such get Go's known-safe
        // compat: no `store`, `max_tokens` (not `max_completion_tokens`), strict tool schemas.
        let chatCompat = OpenAICompat(supportsStore: false, maxTokensField: .maxTokens, supportsStrictMode: true)
        let compat: OpenAICompat? = route.api == .openAICompletions && known?.api != .openAICompletions
            ? chatCompat : (known?.compat ?? (route.api == .openAICompletions ? chatCompat : nil))
        // The gateway's limit.context / limit.output win; an empty or zero limit falls back to pi's
        // bundled opencode-go entry, then to a conservative window.
        let listedContext = info.contextWindow.flatMap { $0 > 0 ? $0 : nil }
        let listedMaxTokens = info.maxTokens.flatMap { $0 > 0 ? $0 : nil }
        return Model(
            id: modelID,
            name: info.name.isEmpty ? modelID : info.name,
            api: route.api,
            provider: provider.piProvider,
            baseUrl: route.baseURL,
            reasoning: reasoning,
            input: inputs,
            cost: cost,
            contextWindow: listedContext ?? known?.contextWindow ?? 128_000,
            maxTokens: listedMaxTokens ?? known?.maxTokens ?? 32_768,
            compat: compat,
            thinkingLevelMap: levels)
    }

    /// A model built by `piModel` above, for a Go custom provider.
    static func isGoModel(_ model: Model, storage: PokiStorage = .live) -> Bool {
        // The address is the authority: a connection test builds the model with the bare
        // "poki-custom" provider id, and it must still get the redirect-refusing client.
        guard OpenCodeGo.isTrustedAddress(model.baseUrl) else { return false }
        if let provider = CustomProviders.provider(piProvider: model.provider, storage: storage) { return OpenCodeGo.isGo(provider) }
        return true
    }

    /// The HTTP client the chat should use for a Go model: the custom client without following
    /// redirects, so a Bearer header never leaves opencode.ai. PI LOOP INTEGRATION POINT:
    ///
    ///     let endpoint = provider == .custom
    ///         ? (OpenCodeGoRouting.endpointClient(for: model, sessionID: sessionID) ?? CustomEndpointClient(for: model, sessionID: sessionID))
    ///         : nil
    ///
    /// The same client can be used by ConnectionCheck for a Go custom provider.
    static func endpointClient(for model: Model, sessionID: String) -> CustomEndpointClient? {
        guard isGoModel(model) else { return nil }
        return CustomEndpointClient(inner: DefaultProviderHTTPClient(followRedirects: false),
                                    primary: model.baseUrl, backups: [], conversationSessionID: sessionID)
    }

    /// The thinking-level map for a model the bundled catalog does not list: each effort the gateway
    /// names maps to itself; off is not offered (nil).
    static func thinkingLevels(_ efforts: [String]) -> ThinkingLevelMap {
        var map: ThinkingLevelMap = [.off: nil]
        for effort in efforts {
            switch effort.lowercased() {
            case "minimal": map[.minimal] = "minimal"
            case "low": map[.low] = "low"
            case "medium": map[.medium] = "medium"
            case "high": map[.high] = "high"
            case "xhigh": map[.xhigh] = "xhigh"
            case "max": map[.max] = "max"
            default: break
            }
        }
        return map
    }
}
