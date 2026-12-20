// ModeController.swift — pokimuse
// Owns the persisted home-mode preference and the one-shot auto-mode decision. All
// user-facing mutations happen on the main actor; the controller never stores or logs API
// keys, prompt text, or raw model replies.
import Foundation
import Observation
import SwiftUI

typealias ModeModelAsk = (String) async -> String?

@Observable
final class ModeController {
    static let shared = ModeController()

    enum Keys {
        static let preference = "pokimuse.mode.preference"
        static let decision = "pokimuse.mode.decision"
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let modelAsk: ModeModelAsk
    @ObservationIgnored private var started = false
    @ObservationIgnored private var autoTask: Task<Void, Never>?
    @ObservationIgnored private var autoGeneration = UUID()

    /// The person's saved choice on the home page: Poki automation, Muse sandbox, or Auto.
    private(set) var preference: PokiMode
    /// The concrete mode in effect for this launch: `.poki` or `.muse`. Auto resolves to the
    /// model's choice (or the saved decision until the new one arrives).
    private(set) var active: PokiMode
    /// The most recent auto-mode decision, persisted so the next launch starts in it at once.
    private(set) var decision: ModeDecision?
    /// An auto-mode model decision is in flight.
    private(set) var isDeciding = false

    init(defaults: UserDefaults = .standard,
         modelAsk: @escaping ModeModelAsk = ModeController.liveModelAsk) {
        self.defaults = defaults
        self.modelAsk = modelAsk
        let savedPreference = defaults.string(forKey: Keys.preference).flatMap(PokiMode.init(rawValue:)) ?? .poki
        self.preference = savedPreference
        let storedDecision: ModeDecision? = {
            guard let data = defaults.data(forKey: Keys.decision) else { return nil }
            return try? JSONDecoder().decode(ModeDecision.self, from: data)
        }()
        self.decision = storedDecision
        switch savedPreference {
        case .poki: self.active = .poki
        case .muse: self.active = .muse
        case .auto: self.active = storedDecision?.mode ?? .poki
        }
    }

    deinit { autoTask?.cancel() }

    // MARK: Derived state

    /// What the Auto line under the picker says: in-flight, settled with reason, or waiting.
    var autoStatusText: String {
        guard preference == .auto else { return "" }
        if isDeciding {
            return ModeCopy.text(
                en: "Auto: asking the configured model…",
                zhHans: "自动模式：正在请求模型决策…",
                zhHant: "自動模式：正在請求模型決策…")
        }
        guard let decision else {
            return ModeCopy.text(
                en: "Auto: waiting for the starting decision; Poki Automation is used for now.",
                zhHans: "自动模式：等待初始决策，暂以 Poki 自动化进入。",
                zhHant: "自動模式：等待初始決策，暫以 Poki 自動化進入。")
        }
        let reason = decision.reason.isEmpty
            ? ModeCopy.text(en: "no reason given", zhHans: "未给出理由", zhHant: "未給出理由")
            : decision.reason
        return ModeCopy.text(
            en: "Auto start → \(decision.mode.title) (\(decision.sourceLabel)): \(reason)",
            zhHans: "自动初始 → \(decision.mode.title)（\(decision.sourceLabel)）：\(reason)",
            zhHant: "自動初始 → \(decision.mode.title)（\(decision.sourceLabel)）：\(reason)")
    }

    /// The minimal read-only object injected into the bundled Muse page as `window.__POKIMUSE__`.
    /// It carries only public configuration: no API key, no token, no model prompt.
    var bridgeConfigJSON: String {
        let payload: [String: Any] = [
            "app": "pokimuse",
            "mode": "muse",
            "sandbox": "static-preview",
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
    }

    // MARK: Lifecycle and selection

    /// Called once by the root view when the app's UI appears: runs the auto decision once per launch.
    @MainActor
    func start() {
        guard !started else { return }
        started = true
        if preference == .auto { runAutoDecision() }
        appendLog("modes started preference=\(preference.rawValue) active=\(active.rawValue)")
    }

    /// The person tapped one of the three modes on the home page.
    @MainActor
    func select(_ mode: PokiMode) {
        invalidateAuto()
        preference = mode
        defaults.set(mode.rawValue, forKey: Keys.preference)
        switch mode {
        case .poki:
            active = .poki
            appendLog("mode selected: poki")
        case .muse:
            active = .muse
            appendLog("mode selected: muse")
        case .auto:
            active = decision?.mode ?? .poki
            appendLog("mode selected: auto (previous decision: \(decision?.mode.rawValue ?? "none"))")
            runAutoDecision()
        }
    }

    /// Ask the model again for an Auto decision (the home page's small retry control).
    @MainActor
    func rerunAutoDecision() {
        guard preference == .auto else { return }
        runAutoDecision()
    }

    /// Applies the concrete mode routed for this turn. Only Auto uses this: fixed preferences
    /// keep their mode, and the saved preference decides nothing here. Does not persist the
    /// preference; the next Auto routing decision starts from the new `active` value.
    @MainActor
    func applyActive(_ mode: PokiMode) {
        guard preference == .auto, mode != .auto else { return }
        let changed = active != mode
        if changed { active = mode }
        appendLog("auto routed: active=\(mode.rawValue)\(changed ? " (changed)" : "")")
    }

    // MARK: Auto decision

    @MainActor
    private func invalidateAuto() {
        autoTask?.cancel()
        autoTask = nil
        autoGeneration = UUID()
        isDeciding = false
    }

    /// One lightweight model call per launch/selection. The prompt carries only the two mode
    /// descriptions. On any failure (no model, timeout, unparseable reply) the choice falls back
    /// to a deterministic heuristic.
    @MainActor
    private func runAutoDecision() {
        autoTask?.cancel()
        let generation = UUID()
        autoGeneration = generation
        isDeciding = true
        let ask = modelAsk
        let prompt = ModeDecision.prompt()
        autoTask = Task { @MainActor [weak self] in
            let reply = await ask(prompt)
            guard let self, self.autoGeneration == generation, self.preference == .auto else { return }
            if let reply, let parsed = ModeDecision.parse(reply) {
                let decision = ModeDecision(mode: parsed.mode, reason: parsed.reason, source: .model, decidedAt: .now)
                self.finishAutoDecision(decision, note: "model")
                return
            }
            let note = reply == nil ? "model unavailable" : "reply unparseable"
            self.finishAutoDecision(ModeDecision.heuristic(), note: note)
        }
    }

    @MainActor
    private func finishAutoDecision(_ decision: ModeDecision, note: String) {
        isDeciding = false
        autoTask = nil
        self.decision = decision
        if let data = try? JSONEncoder().encode(decision) {
            defaults.set(data, forKey: Keys.decision)
        }
        if preference == .auto { active = decision.mode }
        appendLog("auto decision: mode=\(decision.mode.rawValue) source=\(decision.source.rawValue) note=\(note) reason=\(decision.reason)")
    }

    // MARK: Logging

    /// The only place this feature writes to the app log. Callers pass fixed wording, a mode
    /// name, or a sanitized reason.
    @MainActor
    private func appendLog(_ message: String) {
        AppLog.shared.add("modes", message)
    }

    // MARK: Live dependencies

    nonisolated static func liveModelAsk(_ prompt: String) async -> String? {
        await askConfiguredModel(prompt)
    }

    /// Reuses the app's existing model configuration and pi transport via `AccountDecisions.ask`
    /// (ModelKeys for the selected provider/model, CustomProviders / OpenCode Go for custom
    /// endpoints, the user's key from the Keychain). Nothing is logged but a fixed decision line.
    @MainActor
    private static func askConfiguredModel(_ prompt: String) async -> String? {
        guard ModelKeys.hasUsableKey else { return nil }
        let provider = ModelKeys.selectedProvider
        let model = ModelKeys.selectedModel
        guard !model.isEmpty else { return nil }
        return await AccountDecisions.ask(provider, model: model, prompt: prompt, instructions: ModeDecision.instructions)
    }
}

/// The ModeController the app's view tree uses. RootView injects `AppModel.modes`; previews and
/// isolated tests that render the home page without the app model get the shared instance.
private struct ModeControllerKey: EnvironmentKey {
    static let defaultValue: ModeController = .shared
}

extension EnvironmentValues {
    var modeController: ModeController {
        get { self[ModeControllerKey.self] }
        set { self[ModeControllerKey.self] = newValue }
    }
}
