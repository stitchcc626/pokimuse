import Foundation
import PiSwiftAI
import PokiCore
import SwiftUI

/// A model account as the decision model. Any account the chat can run on can decide: its model is
/// asked in one prompt and its JSON answer is read strictly (PokiCore's `PromptDecider`). An OpenAI
/// API key also offers Luna on OpenAI's Decisions API, which is made for this. OpenCode Go adds its
/// decision models on the gateway's System One endpoint and its chat models as prompt deciders. The
/// request goes from the iPhone straight to the account's provider, as text only.
enum AccountDecisions {
    /// OpenAI's decision model, on its Decisions API.
    static let luna = "gpt-6-luna"

    /// OpenCode Go's decision endpoint (PokiCore's System One request and answer format).
    static let openCodeGoDecisionURL = URL(string: "https://opencode.ai/inference/go/systemone/v1/systemone")!

    /// Sends a Go decision request only to opencode.ai and refuses redirects, so the Bearer key never
    /// follows a 3xx to another host.
    static let openCodeGoDecisionSend: SystemOneDecider.Send = { request in
        guard let url = request.url, OpenCodeGo.isTrusted(url) else {
            throw DeciderError("the decision address is not OpenCode Go")
        }
        do {
            let (data, http) = try await OpenCodeGo.send(request)
            return (http.statusCode, data)
        } catch let failure as OpenCodeGo.Failure {
            throw DeciderError(failure.errorDescription ?? "the request did not go through")
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw DeciderError("the request did not go through", detail: error.localizedDescription)
        }
    }

    /// OpenCode Go providers decide through their own gateway; other custom providers are not offered.
    static func canDecide(_ provider: ModelProvider, storage: PokiStorage = .live) -> Bool {
        if provider == .custom { return goProviders(in: storage).isEmpty == false }
        return ModelAccounts.canChat(provider)
    }

    /// The OpenCode Go providers with a key on this iPhone.
    private static func goProviders(in storage: PokiStorage = .live) -> [CustomProvider] {
        CustomProviders.all(in: storage).filter { OpenCodeGo.isGo($0) && $0.primary != nil && CustomProviders.key($0.id, storage: storage) != nil }
    }

    /// The account's models that can decide: Luna first for an OpenAI API key, then its chat models,
    /// the fast ones first. OpenCode Go offers its decision models and its chat models.
    static func models(_ provider: ModelProvider, storage: PokiStorage = .live) -> [ChatModelChoice] {
        if provider == .custom {
            // One entry per Go model, named by the chat's custom choice id so a pick survives.
            var seen = Set<String>()
            var out: [ChatModelChoice] = []
            for custom in goProviders(in: storage) where OpenCodeGo.isGo(custom) {
                let listed = OpenCodeGoModels.decisionModels(providerID: custom.id, storage: storage)
                    + OpenCodeGoModels.chatModels(providerID: custom.id, storage: storage)
                for model in listed {
                    let id = CustomProviders.choiceID(custom.id, model.id)
                    guard seen.insert(id).inserted else { continue }
                    out.append(ChatModelChoice(id: id, name: model.name.isEmpty ? model.id : model.name))
                }
            }
            return out
        }
        let own = provider == .openai ? [ChatModelChoice(id: luna, name: "GPT-6 Luna")] : []
        return own + ModelCatalog.all(provider, storage: storage).filter { $0.id != luna }
    }

    static func name(_ provider: ModelProvider, _ model: String) -> String {
        if let known = models(provider).first(where: { $0.id == model })?.name { return known }
        if let parsed = CustomProviders.parse(model) {
            return OpenCodeGoModels.displayName(parsed.model, providerID: parsed.provider)
        }
        return model
    }

    /// The model's context window in tokens, when known.
    static func contextWindow(_ provider: ModelProvider, model: String, storage: PokiStorage = .live) -> Int? {
        if provider == .custom {
            guard let parsed = CustomProviders.parse(model) else { return nil }
            return OpenCodeGoModels.info(parsed.model, providerID: parsed.provider, storage: storage)?.contextWindow
        }
        return provider.piModel(model, storage: storage)?.contextWindow
    }

    /// How a picked decision model is identified, so the chat assistant sits out a same-model pick.
    static func identity(_ provider: ModelProvider, _ model: String) -> String { "\(provider.rawValue)|\(model)" }

    /// The decider for an account's model. An account that is gone gives no answer when asked, which
    /// is an error for the run and never a guess. OpenCode Go decision models use the gateway's System
    /// One endpoint; chat models (Go's and any other account's) use a prompt decider whose state
    /// budget follows the model's context window.
    static func decider(_ provider: ModelProvider, model: String, storage: PokiStorage = .live) -> Decider? {
        guard canDecide(provider, storage: storage), !model.isEmpty else { return nil }
        if provider == .openai, model == luna {
            return DeciderSettings(provider: .openai, model: luna).decider(token: ModelKeys.key(.openai, storage: storage) ?? "")
        }
        if provider == .custom {
            guard let parsed = CustomProviders.parse(model),
                  let custom = CustomProviders.provider(parsed.provider, storage: storage), OpenCodeGo.isGo(custom) else { return nil }
            let info = OpenCodeGoModels.info(parsed.model, providerID: parsed.provider, storage: storage)
            if info?.type == "decision" {
                guard let key = CustomProviders.key(parsed.provider, storage: storage), !key.isEmpty else { return nil }
                return SystemOneDecider(url: openCodeGoDecisionURL, model: parsed.model, token: key, format: .systemOne, send: openCodeGoDecisionSend)
            }
            return PromptDecider(name: parsed.model, maxState: DecisionBudget.maxState(contextWindow: info?.contextWindow), patience: 8) { prompt, instructions in
                await ask(provider, model: model, prompt: prompt, instructions: instructions, storage: storage)
            }
        }
        let window = provider.piModel(model, storage: storage)?.contextWindow
        return PromptDecider(name: model, maxState: DecisionBudget.maxState(contextWindow: window), patience: 8) { prompt, instructions in
            await ask(provider, model: model, prompt: prompt, instructions: instructions, storage: storage)
        }
    }

    /// The chat model as the assistant decision model: built from the model Chat uses now, called
    /// through the same `ask` path, with room for thinking and its JSON answer. Nil while Chat has no
    /// usable model.
    struct ChatDecision: Sendable {
        let decider: Decider
        let identity: String
    }

    static func chatDecision(storage: PokiStorage = .live) -> ChatDecision? {
        guard ModelKeys.hasUsableKey(in: storage) else { return nil }
        let provider = ModelKeys.selectedProvider(in: storage)
        let model = ModelKeys.selectedModel(in: storage)
        guard !model.isEmpty, let pi = provider.piModel(model, storage: storage) else { return nil }
        // A custom endpoint's key is optional; an OpenCode Go one is required to reach the gateway.
        if provider == .custom, let parsed = CustomProviders.parse(model),
           let custom = CustomProviders.provider(parsed.provider, storage: storage), OpenCodeGo.isGo(custom),
           (CustomProviders.key(custom.id, storage: storage) ?? "").isEmpty { return nil }
        let decider = PromptDecider(name: "Chat model", maxState: DecisionBudget.maxState(contextWindow: pi.contextWindow), patience: DecisionBudget.chatPatience) { prompt, instructions in
            await ask(provider, model: model, prompt: prompt, instructions: instructions,
                      maxTokens: DecisionBudget.chatMaxTokens, timeoutMs: DecisionBudget.chatTimeoutMs, storage: storage)
        }
        return ChatDecision(decider: decider, identity: identity(provider, model))
    }

    /// One prompt to the account's model through pi, the code the chat runs on. nil when there is no
    /// answer, which is an error for the decider and never a guess. The key is never logged.
    @MainActor
    static func ask(_ provider: ModelProvider, model id: String, prompt: String, instructions: String,
                    maxTokens: Int? = nil, timeoutMs: Int? = nil, storage: PokiStorage = .live) async -> String? {
        guard let model = provider.piModel(id, storage: storage) else { return nil }
        let key: String?
        if provider == .custom {
            // The key belongs to the provider the model names: when it was deleted, the ask fails
            // rather than sending a placeholder key to the address the model still names.
            key = CustomProviders.provider(piProvider: model.provider, storage: storage)
                .map { CustomProviders.key($0.id, storage: storage) ?? "none" }
        } else {
            key = await ModelCredential.apiKey(for: provider, piProvider: model.provider,
                                               codexService: storage.codexService, codexHome: storage.codexHome,
                                               modelKeysService: storage.keychainService)
        }
        guard let key else { return nil }
        var options = SimpleStreamOptions()
        options.apiKey = key
        options.headers = openCodeSessionHeaders(model: model, sessionId: UUID().uuidString, headers: options.headers)
        // Go models can spend part of the budget thinking before the one-line decision: leave room.
        options.maxTokens = maxTokens ?? (provider == .custom ? 1_200 : 400)
        options.maxRetries = 0
        options.timeoutMs = timeoutMs ?? 10_000
        let context = Context(messages: [.user(UserMessage(content: .text(instructions + "\n\n" + prompt)))])
        func failed(_ why: String) {
            AppLog.shared.add("decisions", "\(provider.name) gave no decision: \(why.replacingOccurrences(of: key, with: "…").prefix(160))")
        }
        do {
            let reply = try await completeSimple(model: model, context: context, options: options)
            guard reply.stopReason != .error, reply.stopReason != .aborted else {
                failed(reply.errorMessage ?? "")
                return nil
            }
            let text = reply.content.compactMap { block -> String? in
                guard case .text(let content) = block else { return nil }
                return content.text
            }.joined()
            return text.isEmpty ? nil : text
        } catch {
            failed(error.localizedDescription)
            return nil
        }
    }
}
