#if canImport(FoundationModels)
import FoundationModels
#endif
import PokiCore
import SwiftUI

/// The decision model: a small, fast model which a skill or a path asks how to go on where it would
/// otherwise stop (a prompt in the way, a button renamed or moved). It is a model on this iPhone
/// (Apple Intelligence or a downloaded model, under Settings › Models › Local) or a model of one of the
/// owner's model accounts (under the account, Decisions). There is no other switch: it is in use
/// from the moment it is picked, and only one is in use at a time. An account's call goes from this
/// iPhone straight to its provider, never through Poki's relay, and holds the task's goal and the
/// screen's elements as text: no screenshot, and nothing a password field holds.
enum QuickFixes {
    /// Which model decides.
    enum Choice: Hashable {
        case none
        /// Apple's own model, where Apple Intelligence is on the iPhone.
        case apple
        /// The model downloaded to this iPhone (BacktapeModel).
        case downloaded
        /// A model of one of the owner's model accounts (`accountPick`).
        case account

        var raw: String {
            switch self {
            case .none: "none"
            case .apple: "apple"
            case .downloaded: "downloaded"
            case .account: "account"
            }
        }

        init?(raw: String) {
            switch raw {
            case "none": self = .none
            case "apple": self = .apple
            case "downloaded": self = .downloaded
            case "account": self = .account
            default: return nil
            }
        }
    }

    private static let choiceKey = "quickFixes.choice"

    /// The pick; Off until one is made. A pick from the separate providers' page of an earlier build
    /// (Cloudflare, TypeSafe, a custom address) reads as Off: that page is gone, and its token goes
    /// from the keychain with it.
    static var choice: Choice {
        get { choice(in: .live) }
        set { setChoice(newValue, in: .live) }
    }

    /// The decision pick in `storage`'s defaults: its own keys, apart from Chat and every other use.
    static func choice(in storage: PokiStorage) -> Choice {
        let defaults = storage.defaults
        guard let raw = defaults.string(forKey: choiceKey) else { return .none }
        if let kept = Choice(raw: raw) { return kept }
        defaults.set(Choice.none.raw, forKey: choiceKey)
        defaults.removeObject(forKey: "quickFixes.settings")
        if defaults === UserDefaults.standard { Keychain.delete("quick-fixes.token") }
        return .none
    }

    static func setChoice(_ value: Choice, in storage: PokiStorage) {
        storage.defaults.set(value.raw, forKey: choiceKey)
        // The Models page and the pages under it show the pick: they redraw on this.
        ModelKeys.saved += 1
    }

    private static let accountProviderKey = "quickFixes.account.provider"
    private static let accountModelKey = "quickFixes.account.model"

    /// The account and its model that decide while the pick is an account's (set on the account's
    /// own page, Settings › Models › the account › Decisions).
    static var accountPick: (provider: ModelProvider, model: String)? { accountPick(in: .live) }

    static func accountPick(in storage: PokiStorage) -> (provider: ModelProvider, model: String)? {
        let defaults = storage.defaults
        guard let raw = defaults.string(forKey: accountProviderKey), let provider = ModelProvider(rawValue: raw),
              let model = defaults.string(forKey: accountModelKey), !model.isEmpty else { return nil }
        return (provider, model)
    }

    /// The model of `provider` that is the decision model now, if one of its models is.
    static func accountModel(_ provider: ModelProvider, in storage: PokiStorage = .live) -> String? {
        guard choice(in: storage) == .account, let pick = accountPick(in: storage), pick.provider == provider else { return nil }
        return pick.model
    }

    /// Picks an account's model as the decision model; nil turns it off when this account's was.
    static func pickAccount(_ provider: ModelProvider, model: String?, in storage: PokiStorage = .live) {
        if let model {
            storage.defaults.set(provider.rawValue, forKey: accountProviderKey)
            storage.defaults.set(model, forKey: accountModelKey)
            setChoice(.account, in: storage)
        } else if accountModel(provider, in: storage) != nil {
            setChoice(.none, in: storage)
        }
    }

    /// The decision model's name, for the In Use card; nil while there is none, or the one picked is
    /// gone (its account deleted, its model removed).
    @MainActor
    static var name: String? {
        switch choice {
        case .none: return nil
        case .apple: return OnDeviceDecisions.appleAvailable ? AppLocalization.text("Apple Intelligence") : nil
        case .downloaded: return OnDeviceDecisions.downloadedName
        case .account:
            guard let pick = accountPick, ModelAccounts.isSetUp(pick.provider), AccountDecisions.canDecide(pick.provider) else { return nil }
            return AccountDecisions.name(pick.provider, pick.model)
        }
    }

    /// The decider PokiCore asks, read at each run: nil while the pick is Off or neither the picked
    /// model nor the Chat model can run. The picked model stays the decision model; a usable Chat
    /// model is wrapped around it as an assistant (AuxiliaryDecider) for oversized states, failures
    /// and unsettled answers, even when both are the same model. When a model was picked but cannot
    /// be built now, the Chat model answers on its own. Nothing here changes which model any use
    /// has picked, and every decision starts with the picked model again.
    static var decider: Decider? {
        makeDecider(in: .live)
    }

    static func makeDecider(in storage: PokiStorage) -> Decider? {
        let pick = choice(in: storage)
        guard pick != .none else { return nil }
        let primary: Decider?
        var window: Int?
        switch pick {
        case .none:
            return nil
        case .apple:
            primary = OnDeviceDecisions.apple
        case .downloaded:
            primary = OnDeviceDecisions.downloaded
        case .account:
            if let chosen = accountPick(in: storage) {
                primary = AccountDecisions.decider(chosen.provider, model: chosen.model, storage: storage)
                window = AccountDecisions.contextWindow(chosen.provider, model: chosen.model, storage: storage)
            } else {
                primary = nil
            }
        }
        return combined(primary: primary, primaryContextWindow: window,
                        chat: AccountDecisions.chatDecision(storage: storage))
    }

    /// The picked model with the Chat model around it as the assistant; the Chat model alone when
    /// the pick could not be built. A same-model pick is wrapped too: the assistant is only asked
    /// when the primary fails, is unsure or is skipped, so the ordinary path stays the picked model.
    static func combined(primary: Decider?, primaryContextWindow: Int? = nil,
                         chat: AccountDecisions.ChatDecision? = nil) -> Decider? {
        if let primary {
            guard let chat else { return primary }
            return AuxiliaryDecider(primary: primary, chat: chat.decider, primaryContextWindow: primaryContextWindow,
                                    primaryMaxState: (primary as? PromptDecider)?.maxState)
        }
        if let chat { return ChatOnlyDecider(chat: chat.decider) }
        return nil
    }
}

/// The models on this iPhone that can decide: nothing of the task or the screen leaves the phone.
enum OnDeviceDecisions {
    /// Apple's own model, where Apple Intelligence is on the iPhone.
    static var appleAvailable: Bool { BacktapeWriter.apple }

    static var apple: PromptDecider? {
        guard appleAvailable else { return nil }
        return PromptDecider(name: "Apple Intelligence", maxState: 5000) { prompt, instructions in await askApple(prompt, instructions: instructions) }
    }

    /// The downloaded model's name once it is on the phone and can run; nil until then.
    @MainActor
    static var downloadedName: String? {
        BacktapeModel.supported && BacktapeModel.shared.ready ? BacktapeModel.shared.choice.name : nil
    }

    /// The downloaded model as the decider. Its files are checked when it is asked: a model removed
    /// since gives no answer, which is an error and never a guess.
    static var downloaded: PromptDecider? {
        guard BacktapeModel.supported else { return nil }
        return PromptDecider(name: "downloaded model", maxState: 5000, patience: 15) { prompt, instructions in
            await BacktapeModel.shared.respond(to: prompt, instructions: instructions, maxTokens: 160, temperature: 0)
        }
    }

    private static func askApple(_ prompt: String, instructions: String) async -> String? {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            do {
                let session = LanguageModelSession(instructions: instructions)
                return try await session.respond(to: prompt).content
            } catch {
                await AppLog.shared.add("decisions", "Apple Intelligence gave no decision: \(error.localizedDescription)")
                return nil
            }
        }
        #endif
        return nil
    }
}
