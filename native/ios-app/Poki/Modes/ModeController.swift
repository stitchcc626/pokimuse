// ModeController.swift — pokimuse
// Owns the persisted home-mode preference, the one-shot auto-mode decision, and the Muse relay
// address plus its connection status. All user-facing mutations happen on the main actor; the
// controller never stores or logs API keys, prompt text, or raw model replies.
import Foundation
import Observation
import SwiftUI

typealias ModeModelAsk = (String) async -> String?
typealias ModeRelayProbe = (URL) async -> RelayProbeOutcome

@Observable
final class ModeController {
    static let shared = ModeController()

    enum Keys {
        static let preference = "pokimuse.mode.preference"
        static let decision = "pokimuse.mode.decision"
        static let relayURL = "pokimuse.muse.relayURL"
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let modelAsk: ModeModelAsk
    @ObservationIgnored private let relayProbe: ModeRelayProbe
    @ObservationIgnored private var started = false
    @ObservationIgnored private var autoTask: Task<Void, Never>?
    @ObservationIgnored private var autoGeneration = UUID()
    @ObservationIgnored private var probeGeneration = UUID()

    /// The person's saved choice on the home page: Poki automation, Muse sandbox, or Auto.
    private(set) var preference: PokiMode
    /// The concrete mode in effect for this launch: `.poki` or `.muse`. Auto resolves to the
    /// model's choice (or the saved decision until the new one arrives).
    private(set) var active: PokiMode
    /// The most recent auto-mode decision, persisted so the next launch starts in it at once.
    private(set) var decision: ModeDecision?
    /// The saved, normalized relay/hub address (empty when unset).
    private(set) var relayURL: String
    /// Connection state of the saved relay address.
    private(set) var relayStatus: RelayConnection
    /// Why the last edited relay address was rejected. Never overwrites `relayStatus`.
    private(set) var relayInputProblem: RelayAddressError?
    /// An auto-mode model decision is in flight.
    private(set) var isDeciding = false
    /// The person chose to leave the Muse screen for this session to reach Poki automation;
    /// the saved preference is unchanged and the next launch (or tapping Muse again) shows it.
    private(set) var museHiddenByUser = false

    init(defaults: UserDefaults = .standard,
         modelAsk: @escaping ModeModelAsk = ModeController.liveModelAsk,
         relayProbe: @escaping ModeRelayProbe = ModeController.liveRelayProbe) {
        self.defaults = defaults
        self.modelAsk = modelAsk
        self.relayProbe = relayProbe
        let savedPreference = defaults.string(forKey: Keys.preference).flatMap(PokiMode.init(rawValue:)) ?? .poki
        self.preference = savedPreference
        let storedDecision: ModeDecision? = {
            guard let data = defaults.data(forKey: Keys.decision) else { return nil }
            return try? JSONDecoder().decode(ModeDecision.self, from: data)
        }()
        self.decision = storedDecision
        let storedRelay = (defaults.string(forKey: Keys.relayURL) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        self.relayURL = storedRelay
        switch savedPreference {
        case .poki: self.active = .poki
        case .muse: self.active = .muse
        case .auto: self.active = storedDecision?.mode ?? .poki
        }
        self.relayStatus = storedRelay.isEmpty ? .notConfigured : .unknown
    }

    deinit { autoTask?.cancel() }

    // MARK: Derived state

    /// Whether the Muse screen covers the app right now.
    var showsMuse: Bool { active == .muse && !museHiddenByUser }

    /// True when the saved relay uses plaintext http on a local/loopback address.
    var relayUsesPlaintextHTTP: Bool { RelayAddressRules.isPlaintextLocalHTTP(relayURL) }

    /// The relay's own Web UI when it is configured, reachable, and an http(s) URL. `MuseWebView`
    /// loads this same-origin page instead of the bundled preview; when nil it shows the bundled
    /// nanoMuse UI and the relay stays a health-checked setting only.
    var remoteWebURL: URL? {
        guard case .reachable = relayStatus,
              let url = URL(string: relayURL),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              url.host?.isEmpty == false else { return nil }
        return url
    }

    /// A one-line caption under the home picker; empty where the Muse overlay covers it.
    var homeCaption: String {
        switch preference {
        case .poki:
            return preference.detail
        case .muse:
            guard !showsMuse else { return "" }
            return ModeCopy.text(
                en: "Muse Sandbox is hidden for now. Tap Muse Sandbox to open it again. Relay: \(relayStatus.shortLabel).",
                zhHans: "Muse 沙箱已收起，点「Muse 沙箱」可重新进入。Relay：\(relayStatus.shortLabel)。",
                zhHant: "Muse 沙箱已收起，點「Muse 沙箱」可重新進入。Relay：\(relayStatus.shortLabel)。")
        case .auto:
            return autoStatusText
        }
    }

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
                en: "Auto: waiting for a decision; Poki Automation is shown for now.",
                zhHans: "自动模式：等待决策，暂以 Poki 自动化进入。",
                zhHant: "自動模式：等待決策，暫以 Poki 自動化進入。")
        }
        let reason = decision.reason.isEmpty
            ? ModeCopy.text(en: "no reason given", zhHans: "未给出理由", zhHant: "未給出理由")
            : decision.reason
        return ModeCopy.text(
            en: "Auto → \(decision.mode.title) (\(decision.sourceLabel)): \(reason)",
            zhHans: "自动 → \(decision.mode.title)（\(decision.sourceLabel)）：\(reason)",
            zhHant: "自動 → \(decision.mode.title)（\(decision.sourceLabel)）：\(reason)")
    }

    /// The minimal read-only object injected into the bundled Muse page as `window.__POKIMUSE__`.
    /// It carries only public configuration: no API key, no token, no model prompt.
    var bridgeConfigJSON: String {
        let payload: [String: Any] = [
            "app": "pokimuse",
            "mode": "muse",
            "sandbox": "static-preview",
            "relayURL": relayURL,
            "relayStatus": relayStatus.bridgeWord,
            "relayPlaintextLocal": relayUsesPlaintextHTTP,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
    }

    // MARK: Lifecycle and selection

    /// Called once by the root view when the app's UI appears: probes a saved relay and runs
    /// the auto decision once per launch.
    @MainActor
    func start() {
        guard !started else { return }
        started = true
        if !relayURL.isEmpty { probeRelay() }
        if preference == .auto { runAutoDecision() }
        appendLog("modes started preference=\(preference.rawValue) active=\(active.rawValue) relay=\(relayURL.isEmpty ? "not set" : RelayAddressRules.displayLabel(relayURL))")
    }

    /// The person tapped one of the three modes on the home page.
    @MainActor
    func select(_ mode: PokiMode) {
        invalidateAuto()
        preference = mode
        defaults.set(mode.rawValue, forKey: Keys.preference)
        museHiddenByUser = false
        relayInputProblem = nil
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

    /// Leaves the Muse screen for this session so the existing Poki automation entry stays
    /// reachable. The saved preference is untouched; tapping Muse again reopens it.
    @MainActor
    func hideMuseForNow() {
        guard showsMuse else { return }
        museHiddenByUser = true
        appendLog("muse hidden for this session; poki automation reachable")
    }

    /// Ask the model again for an Auto decision (the home page's small retry control). The
    /// person asked for a fresh choice, so a Muse outcome may show the Muse screen again.
    @MainActor
    func rerunAutoDecision() {
        guard preference == .auto else { return }
        museHiddenByUser = false
        runAutoDecision()
    }

    // MARK: Relay configuration

    /// Validates and saves a relay address, then probes `/api/health`. Returns false and sets
    /// `relayInputProblem` when the address is rejected; the previously saved address stays.
    @discardableResult
    @MainActor
    func setRelayURL(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        relayInputProblem = nil
        if trimmed.isEmpty {
            relayURL = ""
            defaults.removeObject(forKey: Keys.relayURL)
            probeGeneration = UUID()
            relayStatus = .notConfigured
            appendLog("relay address cleared")
            return true
        }
        switch RelayAddressRules.check(trimmed) {
        case .invalid(let error):
            relayInputProblem = error
            appendLog("relay address rejected: \(error.rawValue)")
            return false
        case .valid(let normalized, let plaintextLocal):
            relayURL = normalized
            defaults.set(normalized, forKey: Keys.relayURL)
            appendLog("relay address saved: \(RelayAddressRules.displayLabel(normalized))\(plaintextLocal ? " (plaintext http, local only)" : "")")
            probeRelay()
            return true
        }
    }

    /// Checks the saved relay's `/api/health`. No other relay endpoint is contacted.
    @MainActor
    func probeRelay() {
        guard !relayURL.isEmpty else {
            relayStatus = .notConfigured
            return
        }
        guard let health = Self.healthURL(for: relayURL) else {
            relayStatus = .unreachable(detail: RelayAddressError.malformed.message)
            return
        }
        let generation = UUID()
        probeGeneration = generation
        relayStatus = .checking
        let probe = relayProbe
        let label = RelayAddressRules.displayLabel(relayURL)
        Task { @MainActor [weak self] in
            let outcome = await probe(health)
            guard let self, self.probeGeneration == generation else { return }
            if outcome.reachable {
                self.relayStatus = .reachable(version: outcome.version ?? "")
            } else {
                self.relayStatus = .unreachable(detail: outcome.detail)
            }
            self.appendLog("relay probe host=\(label): \(outcome.reachable ? "reachable" : "unreachable")")
        }
    }

    nonisolated static func healthURL(for relay: String) -> URL? {
        guard let base = URL(string: relay), base.scheme != nil, base.host != nil else { return nil }
        return base.appendingPathComponent("api").appendingPathComponent("health")
    }

    // MARK: Auto decision

    @MainActor
    private func invalidateAuto() {
        autoTask?.cancel()
        autoTask = nil
        autoGeneration = UUID()
        isDeciding = false
    }

    /// One lightweight model call per launch/selection. The prompt carries only whether a
    /// relay is configured. On any failure (no model, timeout, unparseable reply) the choice
    /// falls back to a deterministic heuristic after checking relay reachability.
    @MainActor
    private func runAutoDecision() {
        autoTask?.cancel()
        let generation = UUID()
        autoGeneration = generation
        isDeciding = true
        let ask = modelAsk
        let prompt = ModeDecision.prompt(relayConfigured: !relayURL.isEmpty)
        autoTask = Task { @MainActor [weak self] in
            let reply = await ask(prompt)
            guard let self, self.autoGeneration == generation, self.preference == .auto else { return }
            if let reply, let parsed = ModeDecision.parse(reply) {
                let decision = ModeDecision(mode: parsed.mode, reason: parsed.reason, source: .model, decidedAt: .now)
                self.finishAutoDecision(decision, note: "model")
                return
            }
            let note = reply == nil ? "model unavailable" : "reply unparseable"
            var reachable = false
            if !self.relayURL.isEmpty, let health = Self.healthURL(for: self.relayURL) {
                let outcome = await self.relayProbe(health)
                reachable = outcome.reachable
            }
            guard self.autoGeneration == generation, self.preference == .auto else { return }
            let fallback = ModeDecision.heuristic(relayConfigured: !self.relayURL.isEmpty, relayReachable: reachable)
            self.finishAutoDecision(fallback, note: note)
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
    /// name, a sanitized reason, or a relay label without credentials/query.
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

    /// GET the relay's `/api/health` with a short timeout. Only used when the user configured
    /// a relay address (explicitly or via Auto fallback).
    nonisolated static func liveRelayProbe(_ url: URL) async -> RelayProbeOutcome {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 5
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 8
        config.waitsForConnectivity = false
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            return RelayHealth.interpret(status: status, data: data)
        } catch {
            return RelayProbeOutcome(
                reachable: false, version: nil,
                detail: ModeCopy.text(
                    en: "Could not reach the relay: \(error.localizedDescription)",
                    zhHans: "无法连接 Relay：\(error.localizedDescription)",
                    zhHant: "無法連線 Relay：\(error.localizedDescription)"))
        }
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
