import Foundation
import PiSwiftAI
import PiSwiftAgent

/// Converts between the app's PiSwift transcript and the provider-neutral context core, and turns
/// provider responses into usage reports. Kept in one place so PiLoop/ChatModel changes stay small.
enum ContextBridge {
    static func contextMessages(from messages: [AgentMessage]) -> [ContextMessage] {
        messages.map { message in
            switch message {
            case .system(let system):
                return ContextMessage(role: .system, text: systemText(system), timestamp: system.timestamp)
            case .user(let user):
                return ContextMessage(role: .user, text: userText(user), timestamp: user.timestamp)
            case .assistant(let assistant):
                return ContextMessage(role: .assistant, text: assistantText(assistant), timestamp: assistant.timestamp)
            case .toolResult(let result):
                return ContextMessage(role: .tool, text: contentText(result.content), toolName: result.toolName, isError: result.isError, timestamp: result.timestamp)
            case .custom(let custom):
                let payload = custom.payload.map { jsonText($0) } ?? ""
                return ContextMessage(role: .user, text: "[\(custom.role)] \(payload)", timestamp: custom.timestamp)
            }
        }
    }

    static func estimatedContextTokens(messages: [AgentMessage]) -> Int {
        TokenEstimator.contextTokens(messages: contextMessages(from: messages))
    }

    /// Converts a PiSwift AssistantMessage's usage into our ledger record. Falls back to a clearly
    /// marked estimate when the provider reported no usage at all.
    static func usageReport(reply: AssistantMessage, transcript: [AgentMessage], modelID: String, provider: String, contextWindow: Int?) -> ModelUsageReport {
        let raw = reply.usage
        let providerUsage = TokenUsage(input: raw.input, output: raw.output, reasoning: raw.reasoning ?? 0, cacheRead: raw.cacheRead, cacheWrite: raw.cacheWrite)
        if providerUsage.totalTokens > 0 || providerUsage.reasoning > 0 {
            let context = max(raw.totalTokens, providerUsage.totalTokens)
            return ModelUsageReport(usage: providerUsage, source: .provider, contextTokens: context > 0 ? context : providerUsage.promptTokens + providerUsage.output,
                                    model: modelID, provider: provider, contextWindow: contextWindow)
        }
        let outputText = assistantText(reply)
        let reasoningText = reply.content.compactMap { block -> String? in
            if case .thinking(let thinking) = block { return thinking.thinking }
            return nil
        }.joined(separator: "\n")
        let outputTokens = TokenEstimator.tokens(in: outputText)
        let reasoningTokens = min(outputTokens, TokenEstimator.tokens(in: reasoningText))
        var history = contextMessages(from: transcript)
        if let last = history.last, last.role == .assistant, last.text == outputText {
            history.removeLast()
        }
        let inputTokens = TokenEstimator.contextTokens(messages: history)
        let estimate = TokenUsage(input: inputTokens, output: outputTokens, reasoning: reasoningTokens, cacheRead: 0, cacheWrite: 0)
        return ModelUsageReport(usage: estimate, source: .estimated, contextTokens: inputTokens + outputTokens,
                                model: modelID, provider: provider, contextWindow: contextWindow)
    }

    /// Seed messages for a new PiLoop after compaction: kept system prompts, the summary, then the
    /// kept recent messages in their original order. System messages stay first because pi's `use`
    /// rewrites the leading system message with the next task's instructions.
    static func compactedSeed(from compacted: CompactedContext, originals: [AgentMessage]) -> [AgentMessage] {
        var seed: [AgentMessage] = []
        var insertedSummary = false
        for index in compacted.plan.keptIndices where originals.indices.contains(index) {
            let message = originals[index]
            if !insertedSummary {
                if case .system = message {
                    seed.append(message)
                    continue
                }
                seed.append(.user(UserMessage(content: .text(compacted.summary))))
                insertedSummary = true
            }
            seed.append(message)
        }
        if !insertedSummary {
            seed.append(.user(UserMessage(content: .text(compacted.summary))))
        }
        return seed
    }

    /// Rebuilds a runnable PiLoop seed from a private archive, preserving message order and text.
    /// Tool results become plain user-visible context notes because their tool-call pairs are gone.
    static func restoredSeed(from archive: ContextArchive, model: Model) -> [AgentMessage] {
        var seed: [AgentMessage] = []
        for archived in archive.messages {
            let timestamp = archived.timestamp ?? Int64(Date().timeIntervalSince1970 * 1000)
            switch archived.role {
            case .system:
                seed.append(.system(SystemMessage(content: .text(archived.text), timestamp: timestamp)))
            case .user:
                seed.append(.user(UserMessage(content: .text(archived.text), timestamp: timestamp)))
            case .assistant:
                let message = AssistantMessage(content: [.text(TextContent(text: archived.text))],
                                               api: model.api, provider: model.provider, model: model.id,
                                               usage: Usage(input: 0, output: 0, cacheRead: 0, cacheWrite: 0, totalTokens: 0),
                                               stopReason: .stop, timestamp: timestamp)
                seed.append(.assistant(message))
            case .tool:
                let name = archived.toolName.map { " \($0)" } ?? ""
                let prefix = archived.isError == true ? "[Tool result\(name) failed]" : "[Tool result\(name)]"
                seed.append(.user(UserMessage(content: .text("\(prefix)\n\(archived.text)"), timestamp: timestamp)))
            }
        }
        return seed
    }

    // MARK: Text rendering

    private static func systemText(_ system: SystemMessage) -> String {
        switch system.content {
        case .text(let text): return text
        case .blocks(let blocks): return blocks.map(\.text).joined(separator: "\n")
        }
    }

    private static func userText(_ user: UserMessage) -> String {
        switch user.content {
        case .text(let text): return text
        case .blocks(let blocks): return contentText(blocks)
        }
    }

    private static func assistantText(_ assistant: AssistantMessage) -> String {
        contentText(assistant.content)
    }

    private static func contentText(_ blocks: [ContentBlock]) -> String {
        var parts: [String] = []
        for block in blocks {
            switch block {
            case .text(let text):
                if !text.text.isEmpty { parts.append(text.text) }
            case .thinking(let thinking):
                if !thinking.thinking.isEmpty { parts.append(thinking.thinking) }
            case .image:
                parts.append("[image]")
            case .toolCall(let call):
                parts.append("[tool call \(call.name) \(jsonText(call.arguments))]")
            }
        }
        return parts.joined(separator: "\n")
    }

    private static func jsonText<T: Encodable>(_ value: T) -> String {
        guard let data = try? JSONEncoder().encode(value) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
}
