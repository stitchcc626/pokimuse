import SwiftUI

/// A status word and the colour of its dot.
struct Health {
    var word: String
    var color: Color
    static let off = Color.white.opacity(0.48)

    @MainActor static func runner(_ model: AppModel) -> Health {
        guard model.sessionOn else { return Health(word: AppLocalization.text(LocalizedStringResource("Off")), color: off) }
        let runner = model.runner
        let word = AppLocalization.bundle.localizedString(forKey: runner.title, value: runner.title, table: nil)
        if runner.isRunning { return Health(word: word, color: Site.ok) }
        if runner.state == "failed" { return Health(word: word, color: Site.bad) }
        return Health(word: word, color: model.runnerPaused ? off : .white)
    }

    @MainActor static func loopback(_ model: AppModel) -> Health {
        let monitor = model.loopback
        if !monitor.isWorking && model.hasOpenInProcessSession {
            return Health(word: AppLocalization.text(LocalizedStringResource("Local automation ready")), color: off)
        }
        switch monitor.state {
        case .working: return Health(word: AppLocalization.text(LocalizedStringResource("On")), color: Site.ok)
        case .checking: return Health(word: AppLocalization.text(LocalizedStringResource("Checking…")), color: .white)
        case .noAnswer: return Health(word: AppLocalization.text(LocalizedStringResource("No Answer")), color: Site.bad)
        case .off: return Health(word: AppLocalization.text(LocalizedStringResource("Off")), color: Site.bad)
        }
    }
}

/// Something that keeps agents from using the phone, with the one thing the person has to do.
struct Issue: Identifiable {
    enum Fix { case setup, settings, retry, none }
    var id: String
    var title: String
    var text: String
    var fix: Fix

    var button: LocalizedStringKey? {
        switch fix {
        case .setup: "Open Setup"
        case .settings: "Open Settings"
        case .retry: "Try Again"
        case .none: nil
        }
    }

    @MainActor func act(_ model: AppModel, openSetup: () -> Void) {
        switch fix {
        case .setup: openSetup()
        case .settings: if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
        case .retry: model.runnerPaused ? model.wakeRunner() : model.restartRunner()
        case .none: break
        }
    }

    static func localizedPairingReason(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if AppLocalization.language != "en", trimmed.unicodeScalars.contains(where: { $0.value >= 0x4E00 && $0.value <= 0x9FFF }) {
            return trimmed
        }
        let lower = trimmed.lowercased()
        if lower == "the phone refused the pairing." || lower == "the phone refused the pairing" || lower == "refused" {
            return ""
        }
        if lower.contains("computer") || lower.contains("lockdown") || lower.contains("device socket io failed") {
            return AppLocalization.text(LocalizedStringResource("the pairing file from a computer does not work on this iOS version"))
        }
        if lower.contains("cert") || lower.contains("tls") || lower.contains("ssl") || lower.contains("handshake") || lower.contains("trust") {
            return AppLocalization.text(LocalizedStringResource("pairing certificate is no longer trusted"))
        }
        if lower.contains("hostid") || lower.contains("host_id") || lower.contains("pair record") || lower.contains("not paired")
            || lower.contains("unpaired") || lower.contains("missing") || lower.contains("cannot read") || lower.contains("neither a remote pairing") {
            return AppLocalization.text(LocalizedStringResource("pairing record is missing or invalid"))
        }
        if lower.contains("expired") || lower.contains("revoked") || lower.contains("reset") {
            return AppLocalization.text(LocalizedStringResource("pairing has expired or been reset"))
        }
        if lower.contains("password") || lower.contains("passcode") || lower.contains("locked") {
            return AppLocalization.text(LocalizedStringResource("unlock this iPhone and trust the pairing"))
        }
        return ""
    }

    /// Text from PokiCore and the launcher stays as it came; Poki's own sentences are localized.
    static func localizedProblem(_ text: String) -> String {
        let refusedPrefix = "The phone refused the pairing ("
        let refusedSuffix = "). Pair again in Setup."
        if text.hasPrefix(refusedPrefix), text.hasSuffix(refusedSuffix) {
            let start = text.index(text.startIndex, offsetBy: refusedPrefix.count)
            let end = text.index(text.endIndex, offsetBy: -refusedSuffix.count)
            let inner = String(text[start..<end])
            let reason = localizedPairingReason(inner)
            if reason.isEmpty {
                return AppLocalization.text(LocalizedStringResource("The phone refused the pairing. Pair again in Setup."))
            }
            let format = AppLocalization.bundle.localizedString(
                forKey: "The phone refused the pairing (%@). Pair again in Setup.",
                value: "The phone refused the pairing (%@). Pair again in Setup.",
                table: nil
            )
            return String(format: format, locale: AppLocalization.locale, reason)
        }
        return AppLocalization.bundle.localizedString(forKey: text, value: text, table: nil)
    }

    private static func local(_ text: String) -> String { localizedProblem(text) }

    @MainActor static func current(_ model: AppModel) -> [Issue] {
        var out: [Issue] = []
        if model.sessionOn {
            let runner = model.runner
            if runner.state == "failed", model.pairingTrouble == nil {
                let fix = runner.fix ?? ""
                let kind: Fix = switch runner.code {
                case "runner", "pairing", "handshake", "unreachable", "ddi_refused": .setup
                case "developer_mode", "no_cryptexd", "ios_too_old", "runner_blocked": .settings
                default: .retry
                }
                out.append(Issue(id: "runner", title: AppLocalization.text(LocalizedStringResource("The runner stopped")),
                                 text: fix.isEmpty ? (runner.detail.map { "\($0.prefix(1).uppercased())\($0.dropFirst())." } ?? AppLocalization.text(LocalizedStringResource("Poki starts it again on the next agent request."))) : local(fix), fix: kind))
            } else if runner.state == "waiting_network", let fix = runner.fix, fix.contains("internet") {
                out.append(Issue(id: "network", title: AppLocalization.text(LocalizedStringResource("Waiting for the internet")), text: local(fix), fix: .none))
            } else if let trouble = model.localSessionTrouble {
                out.append(Issue(id: "local", title: AppLocalization.text(LocalizedStringResource("Automation did not start")), text: trouble.text, fix: trouble.opensSetup ? .setup : .none))
            } else if model.loopback.proxyAnswers, !model.loopback.isWorking, !model.hasOpenInProcessSession, !model.canStartTasks, !model.mountedImageStandsIn {
                // The proxy's setting is the fix, on cellular too: not Wi-Fi and not the generic advice.
                out.append(Issue(id: "proxy", title: LoopbackMonitor.proxyTitle, text: LoopbackMonitor.proxyHint, fix: .setup))
            } else if model.loopback.cellularRefused {
                // On the mounted image a new task starts without the loopback; only the mount needs Wi-Fi.
                if model.cellularNeedsWiFi, !runner.isRunning {
                    out.append(Issue(id: "cellular", title: AppLocalization.text(LocalizedStringResource("Connect to Wi-Fi first")), text: LoopbackMonitor.needsWiFi, fix: .none))
                }
            } else if !model.hasOpenInProcessSession, !model.canStartTasks, !model.mountedImageStandsIn, runner.code != "local_ddi",
                      (runner.state == "waiting_network" && runner.code != "pairing_port" && !model.loopback.isWorking)
                      || (!model.loopback.isWorking && model.loopback.state != .checking) {
                out.append(Issue(id: "loopback", title: AppLocalization.text(LocalizedStringResource("Loopback is off")),
                                 text: AppLocalization.text(LocalizedStringResource("Turn on your proxy app with the Poki module, or connect LocalDevVPN.")), fix: .setup))
            }
            if let trouble = model.pairingTrouble {
                let reason = Self.localizedPairingReason(trouble)
                let text = reason.isEmpty
                    ? AppLocalization.text(LocalizedStringResource("The phone no longer accepts Poki’s pairing. Pair again in Setup; it takes a minute."))
                    : AppLocalization.text(LocalizedStringResource("The phone no longer accepts Poki’s pairing (\(reason)). Pair again in Setup; it takes a minute."))
                out.append(Issue(id: "pairing", title: AppLocalization.text(LocalizedStringResource("Pair this iPhone again")),
                                 text: text, fix: .setup))
            }
            if model.passcodeHint {
                out.append(Issue(id: "passcode", title: AppLocalization.text(LocalizedStringResource("Enter the passcode if the iPhone asks")),
                                 text: model.automationPath == .inProcess
                                    ? AppLocalization.text(LocalizedStringResource("iOS asks for the passcode to allow UI Automation after Poki restarts, or 8 hours after it was last entered. Enter it once and Poki carries on by itself."))
                                    : AppLocalization.text(LocalizedStringResource("iOS asks for the passcode before UI Automation after Poki Runner was force-closed or the iPhone restarted. Enter it once and Poki carries on by itself.")), fix: .none))
            }
            if let text = model.handoffText {
                out.append(Issue(id: "handoff", title: AppLocalization.text(LocalizedStringResource("Your turn")),
                                 text: AppLocalization.text(LocalizedStringResource("\(text). The agent waits and sends nothing until you tap Done on the Live Activity.")), fix: .none))
            }
            if model.background.denied {
                out.append(Issue(id: "location", title: AppLocalization.text(LocalizedStringResource("Poki can’t stay on in the background")),
                                 text: AppLocalization.text(LocalizedStringResource("Allow location access for Poki (Settings › Poki › Location › Always). Poki uses it only to keep running; it never records where you are.")), fix: .settings))
            }
        }
        if !model.sessionOn, model.cellularNeedsWiFi {
            out.append(Issue(id: "cellular", title: AppLocalization.text(LocalizedStringResource("Connect to Wi-Fi first")), text: LoopbackMonitor.needsWiFi, fix: .none))
        }
        if let problem = model.problem, !model.suppressesLoopbackProblem(problem) {
            out.append(Issue(id: "problem", title: AppLocalization.text(LocalizedStringResource("Needs attention")), text: local(problem), fix: problem.contains("Pair") || problem.contains("disk image") || problem.contains("Setup") ? .setup : .none))
        }
        if let problem = model.activityProblem {
            out.append(Issue(id: "activity", title: AppLocalization.text(LocalizedStringResource("Live Activity is off")), text: local(problem), fix: .settings))
        }
        return out
    }
}
