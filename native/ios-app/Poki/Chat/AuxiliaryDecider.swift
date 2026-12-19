import Foundation
import PokiCore

/// Token and character budgets for decision prompts. The state budget follows the model's context
/// window instead of a fixed cut, so a long decision prompt can use the room a model really has.
enum DecisionBudget {
    /// The state budget when a model's context window is unknown (the earlier fixed cut).
    static let fallbackStateCharacters = 6000
    /// A conservative window for a model whose window is not reported: the 70% guard then sends
    /// only clearly oversized states to the chat model.
    static let fallbackWindowTokens = 8192
    /// The chat assistant's allowance: a reasoning model may think before its JSON answer.
    static let chatMaxTokens = 4096
    static let chatTimeoutMs = 25_000
    static let chatPatience = 25.0

    /// Conservative characters for `tokens`: a non-ASCII character costs 2/3 token in TokenEstimator,
    /// so 3/2 characters per token never exceeds the token budget for any mix of text.
    static func characters(forTokens tokens: Int) -> Int { max(0, tokens) * 3 / 2 }

    /// The state cut for a model's context window: the state gets 60% of the window, leaving room
    /// for the instructions, the model's thinking and its JSON reply. Unknown windows keep the
    /// fallback.
    static func maxState(contextWindow: Int?, fallback: Int = fallbackStateCharacters) -> Int {
        guard let window = contextWindow, window > 0 else { return fallback }
        return max(512, characters(forTokens: window * 6 / 10))
    }

    /// The window the context guard compares against; an unreported window uses the conservative one.
    static func effectiveWindow(_ contextWindow: Int?) -> Int {
        if let contextWindow, contextWindow > 0 { return contextWindow }
        return fallbackWindowTokens
    }
}

/// Wraps the owner's decision model with the chat model as an assistant. An oversized state, a
/// failed primary, a missing answer or a low-confidence pick sends the questions to the chat model,
/// and the two answers are merged per question. The chat model is never made the decision model:
/// the picker keeps its own selection and only unresolved questions come from the chat model.
struct AuxiliaryDecider: Decider {
    /// A pick below this confidence, or leading by less than this margin, is not settled.
    static let minConfidence = 0.6
    static let minMargin = 0.15

    let primary: Decider
    let chat: Decider
    let primaryContextWindow: Int?
    /// The maximum number of state characters the primary decider keeps, when its prompt is truncated.
    let primaryMaxState: Int?

    var name: String { primary.name }

    /// The chat model gets the longer patience so the caller's timeout leaves it room after the
    /// primary has answered, failed or been skipped.
    var patience: Double? { max(primary.patience ?? 0, chat.patience ?? 0, DecisionBudget.chatPatience) }

    init(primary: Decider, chat: Decider, primaryContextWindow: Int? = nil, primaryMaxState: Int? = nil) {
        self.primary = primary
        self.chat = chat
        self.primaryContextWindow = primaryContextWindow
        self.primaryMaxState = primaryMaxState
    }

    /// Estimated tokens of the state and questions, from the text the deciders are given.
    static func estimatedTokens(state: JSON, questions: [DecisionQuestion]) -> Int {
        var total = 16
        if case .string(let text) = state { total += TokenEstimator.tokens(in: text) }
        else { total += TokenEstimator.tokens(in: state.serialized()) }
        for question in questions {
            total += TokenEstimator.tokens(in: question.id) + TokenEstimator.tokens(in: question.instructions) + 8
            if case .choice(let options) = question.kind {
                for option in options {
                    total += TokenEstimator.tokens(in: option.id) + TokenEstimator.tokens(in: option.means)
                }
            }
        }
        return total
    }

    static func isWeak(_ answer: DecisionAnswer) -> Bool {
        answer.confidence < minConfidence || answer.margin < minMargin
    }

    func decide(state: JSON, questions: [DecisionQuestion], timeout: Double) async throws -> [String: DecisionAnswer] {
        let window = DecisionBudget.effectiveWindow(primaryContextWindow)
        let stateText = { if case .string(let text) = state { return text } else { return state.serialized() } }()
        let overCharacters = primaryMaxState.map { stateText.count > $0 } ?? false
        let overContext = overCharacters || Self.estimatedTokens(state: state, questions: questions) * 10 > window * 7
        let began = DispatchTime.now().uptimeNanoseconds
        var primaryAnswers: [String: DecisionAnswer] = [:]
        var primaryError: Error?
        var primaryRan = false
        if !overContext {
            primaryRan = true
            let primaryTimeout = max(0.3, min(timeout, primary.patience ?? 8))
            do {
                primaryAnswers = try await primary.decide(state: state, questions: questions, timeout: primaryTimeout)
            } catch {
                primaryError = error
            }
        }
        let needsChat: Bool
        var weakQuestions = 0
        if !primaryRan || primaryError != nil {
            needsChat = true
        } else {
            weakQuestions = questions.filter { question in
                guard let answer = primaryAnswers[question.id] else { return true }
                return Self.isWeak(answer)
            }.count
            needsChat = weakQuestions > 0
        }
        guard needsChat else { return primaryAnswers }

        // Diagnostics only: never the state, the prompt or a key.
        if primaryError != nil {
            await AppLog.shared.add("decisions", "decision model \(primary.name) failed; chat model taking over \(questions.count) question(s)")
        } else if !primaryRan {
            await AppLog.shared.add("decisions", "state too large for \(primary.name); chat model taking over \(questions.count) question(s)")
        } else {
            await AppLog.shared.add("decisions", "decision model \(primary.name) unsure on \(weakQuestions) of \(questions.count) question(s); chat model consulted")
        }

        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - began) / 1e9
        let chatTimeout = max(timeout - elapsed, chat.patience ?? 0, DecisionBudget.chatPatience, 20)
        do {
            let chatAnswers = try await chat.decide(state: state, questions: questions, timeout: chatTimeout)
            if !primaryRan || primaryError != nil {
                // No primary answer to keep: every question must come from the chat model.
                for question in questions where chatAnswers[question.id] == nil {
                    throw DeciderError("no answer to \"\(question.id)\"")
                }
                return chatAnswers
            }
            var merged = primaryAnswers
            for question in questions {
                if let current = primaryAnswers[question.id], !Self.isWeak(current) { continue }
                if let replacement = chatAnswers[question.id] { merged[question.id] = replacement }
            }
            return merged
        } catch {
            if let primaryError { throw primaryError }
            if !primaryRan {
                // Skipped for context: with no primary or chat answer there is nothing to keep.
                throw error is DeciderError ? error : DeciderError.safe(error, timeout: chatTimeout)
            }
            // The primary answered: a failed helper leaves its answers as they were.
            return primaryAnswers
        }
    }
}

/// The Chat model answering alone when a decision model was picked but cannot be built now.
struct ChatOnlyDecider: Decider {
    let chat: Decider

    var name: String { chat.name }
    var patience: Double? { chat.patience }

    func decide(state: JSON, questions: [DecisionQuestion], timeout: Double) async throws -> [String: DecisionAnswer] {
        await AppLog.shared.add("decisions", "decision model unavailable; chat model taking over \(questions.count) question(s)")
        return try await chat.decide(state: state, questions: questions, timeout: timeout)
    }
}
