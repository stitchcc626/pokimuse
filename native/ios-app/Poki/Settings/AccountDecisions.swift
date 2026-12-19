import Foundation
import PiSwiftAI
import PokiCore
import SwiftUI

/// A model account as the decision model. Any account the chat can run on can decide: its model is
/// asked in one prompt and its JSON answer is read strictly (PokiCore's `PromptDecider`). An OpenAI
/// API key also offers Luna on OpenAI's Decisions API, which is made for this. The request goes from
/// the iPhone straight to the account's provider, as text only.
enum AccountDecisions {
    /// OpenAI's decision model, on its Decisions API.
    static let luna = "gpt-6-luna"

    /// OpenCode Go providers decide like any other account: the prompt goes as text through the same
    /// per-model routing the chat uses. Other custom providers are not offered here yet.
    static func canDecide(_ provider: ModelProvider) -> Bool {
        if provider == .custom { return goProviders().isEmpty == false }
        return ModelAccounts.canChat(provider)
    }

    /// The authenticated OpenCode Go providers on this iPhone.
    private static func goProviders() -> [CustomProvider] {
        CustomProviders.all.filter { OpenCodeGo.isGo($0) && $0.primary != nil && CustomProviders.key($0.id) != nil }
    }

    /// The account's models that can decide: Luna first for an OpenAI API key, then its chat models,
    /// the fast ones first.
    static func models(_ provider: ModelProvider) -> [ChatModelChoice] {
        if provider == .custom {
            // One entry per Go chat model, named by the chat's custom choice id so a pick survives.
            var seen = Set<String>()
            var out: [ChatModelChoice] = []
            for custom in goProviders() where OpenCodeGo.isGo(custom) {
                for model in OpenCodeGoModels.chatModels(providerID: custom.id) {
                    let id = CustomProviders.choiceID(custom.id, model.id)
                    guard seen.insert(id).inserted else { continue }
                    out.append(ChatModelChoice(id: id, name: model.name.isEmpty ? model.id : model.name))
                }
            }
            return out
        }
        let own = provider == .openai ? [ChatModelChoice(id: luna, name: "GPT-6 Luna")] : []
        return own + ModelCatalog.all(provider).filter { $0.id != luna }
    }

    static func name(_ provider: ModelProvider, _ model: String) -> String {
        if let known = models(provider).first(where: { $0.id == model })?.name { return known }
        if let parsed = CustomProviders.parse(model) {
            return OpenCodeGoModels.displayName(parsed.model, providerID: parsed.provider)
        }
        return model
    }

    /// The decider for an account's model. An account that is gone gives no answer when asked, which
    /// is an error for the run and never a guess.
    static func decider(_ provider: ModelProvider, model: String) -> Decider? {
        guard canDecide(provider), !model.isEmpty else { return nil }
        if provider == .openai, model == luna {
            return DeciderSettings(provider: .openai, model: luna).decider(token: ModelKeys.key(.openai) ?? "")
        }
        return PromptDecider(name: model, maxState: 6000, patience: 8) { prompt, instructions in
            await ask(provider, model: model, prompt: prompt, instructions: instructions)
        }
    }

    /// One prompt to the account's model through pi, the code the chat runs on. nil when there is no
    /// answer, which is an error for the decider and never a guess. The key is never logged.
    @MainActor
    static func ask(_ provider: ModelProvider, model id: String, prompt: String, instructions: String) async -> String? {
        guard let model = provider.piModel(id), let key = await ModelCredential.apiKey(for: provider, piProvider: model.provider) else { return nil }
        var options = SimpleStreamOptions()
        options.apiKey = key
        options.headers = openCodeSessionHeaders(model: model, sessionId: UUID().uuidString, headers: options.headers)
        // Go models can spend part of the budget thinking before the one-line decision: leave room.
        options.maxTokens = provider == .custom ? 1_200 : 400
        options.maxRetries = 0
        options.timeoutMs = 10_000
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
