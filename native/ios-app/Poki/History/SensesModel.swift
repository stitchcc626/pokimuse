import Foundation
import PiSwiftAI
import PokiCore

/// Which model writes Senses insights: interests from the summaries, the pills' actions, and answers
/// to the owner's own questions in the Memory and Senses panels (the owner, 2026-11-20: "the memory
/// creation/senses insight agent can be chosen by the user to be either their first choice online
/// model or local model").
///
/// On This iPhone is Apple's on-device model, and the default. Online insights use the OpenCode Go
/// model the owner picks for Senses, stored under Senses' own keys with that provider's key: what it
/// reads (summaries, screen titles) then goes to that provider. It never follows the Chat model:
/// with no Go pick of its own, Senses uses the model on this iPhone. Counting habits needs no model
/// at all, and the check before anything goes to Poki's chat (SensesContext) always runs on this
/// iPhone, whichever is chosen.
enum SensesInsightModel: String, CaseIterable, Identifiable {
    case onDevice, chat
    var id: String { rawValue }
}

@MainActor
enum SensesModel {
    static var choice: SensesInsightModel { SensesUse.shared.insightModel }

    /// The insight path saved for `storage`: online (Senses' own Go model) or the local model.
    static func choice(in storage: PokiStorage) -> SensesInsightModel {
        storage.defaults.string(forKey: "senses.insightModel").flatMap(SensesInsightModel.init(rawValue:)) ?? .onDevice
    }

    /// The OpenCode Go model picked for Senses on its own, apart from the Chat model.
    static func goPick(in storage: PokiStorage = .live) -> (provider: UUID, model: String)? {
        ModelUseGoStore.pick(.senses, in: storage)
    }

    /// Whether Senses' online insights run on their own Go pick.
    static func isUsingGoModel(in storage: PokiStorage = .live) -> Bool {
        choice(in: storage) == .chat && goPick(in: storage) != nil
    }

    static var available: Bool { available(in: .live) }

    /// Whether the chosen model can answer now. With no Go pick of its own, Senses stays on the
    /// local model and never follows the Chat model.
    static func available(in storage: PokiStorage = .live) -> Bool {
        if choice(in: storage) == .chat, let go = goPick(in: storage) {
            return goModel(go, in: storage) != nil
        }
        return BacktapeWriter.available
    }

    /// Picks an OpenCode Go model for Senses alone; Chat keeps its model. Returns false when the
    /// provider or model is not an OpenCode Go chat model.
    @discardableResult
    static func useGoModel(providerID: UUID, model: String, in storage: PokiStorage = .live) -> Bool {
        guard let custom = CustomProviders.provider(providerID, storage: storage), OpenCodeGo.isGo(custom),
              OpenCodeGoModels.isChatModel(model, providerID: providerID, storage: storage) else { return false }
        ModelUseGoStore.set(.senses, provider: providerID, model: model, in: storage)
        storage.defaults.set(SensesInsightModel.chat.rawValue, forKey: "senses.insightModel")
        if storage.defaults === UserDefaults.standard { SensesUse.shared.insightModel = .chat }
        ModelKeys.saved += 1
        return true
    }

    /// The pi model of Senses' own Go pick, with the Go provider's key in the keychain.
    private static func goModel(_ go: (provider: UUID, model: String), in storage: PokiStorage) -> Model? {
        guard let custom = CustomProviders.provider(go.provider, storage: storage), OpenCodeGo.isGo(custom),
              let key = CustomProviders.key(go.provider, storage: storage), !key.isEmpty else { return nil }
        return OpenCodeGoRouting.piModel(modelID: go.model, provider: custom, storage: storage)
    }

    /// One answer from the chosen model, or nil. A Go model picked for Senses answers through the
    /// chat pipeline; with no pick of its own (or the local model chosen) the model on this iPhone
    /// answers, never the Chat model.
    static func ask(_ text: String, instructions: String, using insightModel: SensesInsightModel? = nil, in storage: PokiStorage = .live) async -> String? {
        let mode = insightModel ?? choice(in: storage)
        if mode == .chat, let go = goPick(in: storage) {
            guard let model = goModel(go, in: storage) else {
                AppLog.shared.add("history", "senses insight: the Senses Go model is not usable")
                return nil
            }
            let loop = PiLoop(provider: .custom, model: model, tools: []) { _ in .init(text: "No tools.", jpeg: nil, isError: true) }
            let reply = Reply()
            let outcome = await loop.run(text, instructions: instructions, maxTurns: 1) { said in
                if reply.text == nil { reply.text = said }
            }
            guard outcome == .done, let said = reply.text else {
                AppLog.shared.add("history", "senses insight: the Senses Go model did not answer")
                return nil
            }
            return said
        }
        return await BacktapeWriter.ask(text, instructions: instructions)
    }

    @MainActor private final class Reply { var text: String? }
}

/// The owner's own question from the Memory or Senses panel's ask bar, answered from the provisional
/// memories, the saved notes and the Senses summaries by the chosen insight model. The answer is shown
/// to the owner only, in the panel, so no check runs before it is shown.
@MainActor
enum SensesAsk {
    enum Scope { case memory, senses }

    static func answer(_ question: String, scope: Scope) async -> String? {
        let question = String(question.trimmingCharacters(in: .whitespacesAndNewlines).prefix(400))
        guard question.count >= 2, SensesModel.available else { return nil }
        let memories = SensesMemories.shared
        await memories.refresh()
        var text = ""
        let notes = RoutineStore.shared.notes.map(\.text)
        if !notes.isEmpty { text += "The person's own notes:\n" + notes.prefix(40).map { "- \($0)" }.joined(separator: "\n") + "\n\n" }
        let lines = memories.contextLines
        if !lines.isEmpty { text += "Habits and interests inferred from their iPhone use (not their words):\n" + lines.map { "- \($0)" }.joined(separator: "\n") + "\n\n" }
        if scope == .senses, HistoryCapture.shared.enabled {
            let rows = await HistoryStore.shared.notes(from: Date().addingTimeInterval(-7 * 86_400), to: Date())
            let listed = rows.suffix(40)
            if !listed.isEmpty {
                let room = max(60, 2400 / listed.count - 30)
                text += "Summaries of what they did on the iPhone:\n"
                for row in listed {
                    let time = Date(timeIntervalSince1970: row.start.rounded(.down)).formatted(date: .abbreviated, time: .shortened)
                    text += "[\(time)] \(row.note.title). \(row.note.body.prefix(room))\n"
                }
            }
        }
        guard !text.isEmpty else { return nil }
        let instructions = """
        You answer a person's own question about what their assistant Poki knows about them, from \
        their notes, the habits Poki inferred, and summaries of their iPhone use. Answer in the \
        language of the question, in at most 5 plain sentences, addressing them as "you". Say when \
        something is inferred rather than something they said. If nothing below answers it, say so \
        in one sentence.
        """
        return await SensesModel.ask("Question: \(question)\n\n\(text)", instructions: instructions)
    }
}
