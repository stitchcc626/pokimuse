// MuseSandboxRuntime.swift — pokimuse
// Shared, observable state for the Muse sandbox: the currently running tool activity (guarded by a
// UUID token so an old task's return cannot clear a newer task), the live command transcript fed
// by LinuxShellExecutor's onLine callback, the ordered process timeline (thinking cards and
// command cards) shown in the Muse UI, sandbox readiness, and the terminal-open request used by
// both the status bar and the terminal button.
import Foundation
import Observation

enum MuseSandboxReadiness: Equatable, Sendable {
    case notInstalled
    case rootfsInstalled
    case ready
}

struct MuseSandboxActivity: Equatable, Sendable, Identifiable {
    let token: UUID
    let toolName: String
    let title: String
    let startedAt: Date

    var id: UUID { token }
}

/// One live line in the Muse terminal transcript (tool commands, streamed output, status notes).
struct MuseSandboxTerminalLine: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case command
        case output
        case info
        case success
        case error
    }

    let id: UUID
    let token: UUID?
    let kind: Kind
    let text: String
    let at: Date

    init(id: UUID = UUID(), token: UUID? = nil, kind: Kind, text: String, at: Date = Date()) {
        self.id = id
        self.token = token
        self.kind = kind
        self.text = text
        self.at = at
    }
}

/// One card in the Muse process timeline: either a thinking segment (aggregated reasoning deltas)
/// or a sandbox command/tool call with its full command, arguments, streamed output and duration.
/// `turnToken` is the shared token of the model run ("turn") the card belongs to: every thinking
/// and command card of one round carries the same value, so the UI folds them into one
/// execution-chain group while still keeping each card's own `token` for stale-callback isolation.
struct MuseSandboxTimelineItem: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case thinking
        case command
    }

    let id: UUID
    let token: UUID
    let turnToken: UUID
    let kind: Kind
    var title: String
    var toolName: String
    var command: String
    var arguments: String
    var output: String
    var thinkingText: String
    var failed: Bool
    let startedAt: Date
    var endedAt: Date?

    init(id: UUID = UUID(), token: UUID, turnToken: UUID? = nil, kind: Kind, title: String, toolName: String = "",
         command: String = "", arguments: String = "", output: String = "", thinkingText: String = "",
         failed: Bool = false, startedAt: Date = Date(), endedAt: Date? = nil) {
        self.id = id
        self.token = token
        self.turnToken = turnToken ?? token
        self.kind = kind
        self.title = title
        self.toolName = toolName
        self.command = command
        self.arguments = arguments
        self.output = output
        self.thinkingText = thinkingText
        self.failed = failed
        self.startedAt = startedAt
        self.endedAt = endedAt
    }

    /// True until the matching finish/end call stamps `endedAt`.
    var isRunning: Bool { endedAt == nil }

    /// Elapsed seconds; while running this grows with `now`, after finishing it is fixed.
    func duration(now: Date = Date()) -> TimeInterval {
        max(0, (endedAt ?? now).timeIntervalSince(startedAt))
    }

    /// Elapsed seconds as of now (for the live timer).
    var duration: TimeInterval { duration() }

    /// "24s" — the live value while running, the final fixed value after finishing.
    func displayDuration(now: Date = Date()) -> String {
        "\(max(0, Int(duration(now: now).rounded(.down))))s"
    }

    /// Fixed or live duration string with the current clock.
    var displayDuration: String { displayDuration() }

    /// Character count (Swift grapheme count) of the aggregated thinking text.
    var count: Int { thinkingText.count }

    /// Compact thinking count: 0…999 exact, 1000 and above in thousands ("1K").
    var countLabel: String { Self.formatCount(count) }

    static func formatCount(_ count: Int) -> String {
        let clamped = max(0, count)
        return clamped >= 1000 ? "\(clamped / 1000)K" : "\(clamped)"
    }
}

@MainActor
@Observable
final class MuseSandboxRuntime {
    static let shared = MuseSandboxRuntime()
    static let workspacePath = MuseSandboxTools.fileRootGuestPath
    static let workspaceSession = MuseSandboxTools.workspaceSession
    static let maxTerminalLines = 800
    static let maxLineCharacters = 4000
    static let maxTimelineItems = 200
    static let maxThinkingCharacters = 20_000
    static let maxCommandCharacters = 4_000
    static let maxArgumentsCharacters = 8_000
    static let maxOutputCharacters = 20_000
    static let thinkingTitle = "深度思考"

    /// The tool call currently running in Muse mode; nil when idle or stopped.
    private(set) var activity: MuseSandboxActivity?
    /// Live, bounded transcript shared by running tools and the on-demand terminal.
    private(set) var lines: [MuseSandboxTerminalLine] = []
    /// Ordered process timeline (thinking and command cards). Persists across tasks/turns and is
    /// bounded to the newest `maxTimelineItems` entries.
    private(set) var timeline: [MuseSandboxTimelineItem] = []
    /// iSH/Alpine readiness shown in the status bar and terminal header.
    private(set) var readiness: MuseSandboxReadiness
    /// Number of terminal-open requests (status bar or terminal button). Testable side effect.
    private(set) var terminalOpenRequestCount = 0
    private var readinessGeneration = 0
    /// Token of the thinking run allowed to append thinking text; stale runs are ignored.
    private var thinkingRunToken: UUID?
    /// Shared token of the current model run ("turn"). Thinking cards and command cards created
    /// while it is set carry it so one round folds into one execution-chain group; a new
    /// `startThinking` starts a new turn, and stop/clear ends it.
    private(set) var currentTurnToken: UUID?

    init(readiness: MuseSandboxReadiness? = nil) {
        if let readiness {
            self.readiness = readiness
        } else {
            self.readiness = LinuxRootfsManager.shared.isInstalled ? .rootfsInstalled : .notInstalled
        }
    }

    var activityTitle: String? { activity?.title }

    // MARK: - Activity (UUID token guarded)

    /// Starts a new tool activity immediately and returns its token. The previous activity (if any)
    /// is replaced, so a stale finish/clear carrying the old token is ignored by the live state.
    /// Also inserts a running command card into the timeline with the extracted command/arguments.
    @discardableResult
    func startActivity(title: String, toolName: String, command: String = "", arguments: String = "", at: Date = Date()) -> UUID {
        let token = UUID()
        let cleanTitle = Self.cleanTitle(title, fallback: toolName)
        activity = MuseSandboxActivity(token: token, toolName: toolName, title: cleanTitle, startedAt: at)
        append(.info, token: token, text: "● \(cleanTitle) · \(toolName)", at: at)
        let resolvedCommand = command.isEmpty ? toolName : Self.sanitize(command)
        appendTimeline(MuseSandboxTimelineItem(
            token: token,
            turnToken: currentTurnToken ?? token,
            kind: .command,
            title: cleanTitle,
            toolName: toolName,
            command: resolvedCommand,
            arguments: Self.bounded(arguments, limit: Self.maxArgumentsCharacters),
            startedAt: at))
        return token
    }

    /// Marks the matching activity complete, appends its result line, and clears the live state.
    /// A call with an old token never clears or edits a newer activity; only its own card is finalized.
    func finishActivity(token: UUID, failed: Bool = false, at: Date = Date()) {
        finishCommand(token: token, failed: failed, at: at)
        guard let current = activity, current.token == token else { return }
        let elapsed = max(0, at.timeIntervalSince(current.startedAt))
        let mark = failed ? "✗" : "✓"
        append(failed ? .error : .success, token: token,
               text: "\(mark) \(current.title) · \(Self.formatDuration(elapsed))", at: at)
        activity = nil
    }

    /// Finalizes the running command card that owns `token`, stamping the fixed final duration and
    /// failure state. Repeated or stale finishes cannot rewrite an already finished card.
    func finishCommand(token: UUID, failed: Bool = false, at: Date = Date()) {
        guard let index = timeline.lastIndex(where: { $0.kind == .command && $0.token == token }),
              timeline[index].endedAt == nil else { return }
        timeline[index].failed = failed
        timeline[index].endedAt = max(at, timeline[index].startedAt)
    }

    /// Starts a manual terminal command card. The same token is used for appendOutput/finishCommand.
    @discardableResult
    func startManualCommand(command: String, token: UUID = UUID(), at: Date = Date()) -> UUID {
        let clean = Self.sanitize(command)
        let title = Self.cleanTitle(clean, fallback: "手动命令")
        appendTimeline(MuseSandboxTimelineItem(
            token: token,
            kind: .command,
            title: title,
            toolName: "manual",
            command: clean,
            startedAt: at))
        return token
    }

    /// Clears the live activity only when the token still owns it; finalizes its command card.
    func clearActivity(token: UUID) {
        finishCommand(token: token, at: Date())
        guard activity?.token == token else { return }
        activity = nil
    }

    /// ChatModel.stop(): clear the live activity and finalize the still-running cards of this
    /// turn only. A terminal manual command carries its own turn token, so it keeps running and
    /// its own finish still stamps the real duration and state. Timeline history stays readable.
    func resetForStop(at: Date = Date()) {
        activity = nil
        thinkingRunToken = nil
        let turn = currentTurnToken
        currentTurnToken = nil
        guard let turn else { return }
        for index in timeline.indices where timeline[index].endedAt == nil && timeline[index].turnToken == turn {
            timeline[index].endedAt = max(at, timeline[index].startedAt)
        }
    }

    // MARK: - Thinking timeline (token guarded, consecutive deltas merge)

    /// Registers the token allowed to append thinking for the current model run. Returns the token.
    @discardableResult
    func startThinking(token: UUID = UUID(), at: Date = Date()) -> UUID {
        // A new model run closes any thinking card a previous run left running.
        if let last = timeline.indices.last,
           timeline[last].kind == .thinking,
           timeline[last].endedAt == nil {
            timeline[last].endedAt = max(at, timeline[last].startedAt)
        }
        currentTurnToken = UUID()
        thinkingRunToken = token
        return token
    }

    /// Ends the timeline turn started by `startThinking` once its model round is over. The token
    /// is cleared only when it is still the current one, so a late finish from an older round
    /// never clears a newer round's turn (stopped rounds already clear it via `resetForStop`).
    func endTurn(token: UUID) {
        guard currentTurnToken == token else { return }
        currentTurnToken = nil
    }

    /// Appends a non-empty reasoning delta. Consecutive deltas merge into the latest running
    /// thinking card of the same token; after a command card (or an ended segment) a new thinking
    /// card is inserted, preserving the true chronological order. Stale tokens are ignored.
    func appendThinking(token: UUID, delta: String, at: Date = Date()) {
        guard token == thinkingRunToken, !delta.isEmpty else { return }
        if let last = timeline.indices.last,
           timeline[last].kind == .thinking,
           timeline[last].token == token,
           timeline[last].endedAt == nil {
            timeline[last].thinkingText = Self.bounded(timeline[last].thinkingText + delta, limit: Self.maxThinkingCharacters)
            return
        }
        appendTimeline(MuseSandboxTimelineItem(
            token: token,
            turnToken: currentTurnToken ?? token,
            kind: .thinking,
            title: Self.thinkingTitle,
            thinkingText: Self.bounded(delta, limit: Self.maxThinkingCharacters),
            startedAt: at))
    }

    /// Ends the currently open thinking card for `token`. A stale token is ignored.
    func endThinking(token: UUID, at: Date = Date()) {
        guard token == thinkingRunToken else { return }
        guard let last = timeline.indices.last,
              timeline[last].kind == .thinking,
              timeline[last].token == token,
              timeline[last].endedAt == nil else { return }
        timeline[last].endedAt = max(at, timeline[last].startedAt)
    }

    // MARK: - Streaming terminal transcript

    func appendCommand(token: UUID?, command: String, at: Date = Date()) {
        let clean = Self.sanitize(command)
        append(.command, token: token, text: "$ " + clean, at: at)
        guard let token,
              let index = timeline.lastIndex(where: { $0.kind == .command && $0.token == token }),
              timeline[index].endedAt == nil else { return }
        if timeline[index].command.isEmpty || timeline[index].command == timeline[index].toolName {
            timeline[index].command = clean
        }
    }

    func appendOutput(token: UUID?, line: String, at: Date = Date()) {
        let clean = Self.sanitize(line)
        guard !clean.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        append(.output, token: token, text: clean, at: at)
        guard let token,
              let index = timeline.lastIndex(where: { $0.kind == .command && $0.token == token }) else { return }
        let merged = timeline[index].output.isEmpty ? clean : timeline[index].output + "\n" + clean
        timeline[index].output = Self.bounded(merged, limit: Self.maxOutputCharacters)
    }

    func appendInfo(_ text: String, token: UUID? = nil, at: Date = Date()) {
        append(.info, token: token, text: Self.sanitize(text), at: at)
    }

    func appendError(_ text: String, token: UUID? = nil, at: Date = Date()) {
        append(.error, token: token, text: Self.sanitize(text), at: at)
    }

    func appendExit(token: UUID?, exitCode: Int32, timedOut: Bool, duration: TimeInterval, at: Date = Date()) {
        let detail = "\(timedOut ? "timed out" : "exit \(exitCode)") · \(Self.formatDuration(duration))"
        append(exitCode == 0 && !timedOut ? .info : .error, token: token, text: "(\(detail))", at: at)
    }

    /// Clears the terminal transcript. The timeline is kept unless `includingTimeline` is true.
    func clearTerminal(includingTimeline: Bool = false) {
        lines.removeAll(keepingCapacity: true)
        if includingTimeline {
            timeline.removeAll(keepingCapacity: true)
            thinkingRunToken = nil
            currentTurnToken = nil
        }
    }

    // MARK: - Timeline helpers

    private func appendTimeline(_ item: MuseSandboxTimelineItem) {
        timeline.append(item)
        if timeline.count > Self.maxTimelineItems {
            timeline.removeFirst(timeline.count - Self.maxTimelineItems)
        }
    }

    /// Extracts what a command card shows for a tool call: shell_execute uses its command text;
    /// other tools use "toolName key=value …" with compacted values. `argumentsText` is the full
    /// pretty-printed JSON arguments for expansion.
    static func commandCardContent(toolName: String, arguments: [String: Any]) -> (command: String, argumentsText: String) {
        let argumentsText = prettyArguments(arguments)
        if let raw = arguments["command"] as? String,
           !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return (raw, argumentsText)
        }
        let summary = compactArgumentSummary(arguments)
        return (summary.isEmpty ? toolName : "\(toolName) \(summary)", argumentsText)
    }

    static func prettyArguments(_ arguments: [String: Any]) -> String {
        guard !arguments.isEmpty else { return "" }
        if JSONSerialization.isValidJSONObject(arguments),
           let data = try? JSONSerialization.data(withJSONObject: arguments, options: [.prettyPrinted, .sortedKeys]),
           let text = String(data: data, encoding: .utf8) {
            return text
        }
        return arguments.keys.sorted().map { "\($0)=\(compactValue(arguments[$0]))" }.joined(separator: "\n")
    }

    static func compactArgumentSummary(_ arguments: [String: Any]) -> String {
        arguments.keys.sorted().map { key in
            "\(key)=\(compactValue(arguments[key]))"
        }.joined(separator: " ")
    }

    private static func compactValue(_ value: Any?) -> String {
        guard let value else { return "null" }
        let raw: String
        if let string = value as? String {
            raw = string
        } else if let number = value as? NSNumber {
            raw = number.stringValue
        } else if let array = value as? [Any] {
            raw = "[" + array.map { compactValue($0) }.joined(separator: ", ") + "]"
        } else if let dict = value as? [String: Any] {
            raw = "{" + dict.keys.sorted().map { "\($0): \(compactValue(dict[$0]))" }.joined(separator: ", ") + "}"
        } else {
            raw = "\(value)"
        }
        let flattened = raw.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return flattened.count > 80 ? String(flattened.prefix(80)) + "…" : flattened
    }

    nonisolated static func bounded(_ raw: String, limit: Int) -> String {
        guard raw.count > limit else { return raw }
        return String(raw.prefix(limit)) + "…"
    }

    // MARK: - Terminal opening

    /// Shared action for the status bar and its terminal button. Calls the app's open handler and
    /// records the request so the click path is testable without rendering SwiftUI.
    func requestTerminalOpen(via open: (() -> Void)?) {
        terminalOpenRequestCount += 1
        open?()
    }

    // MARK: - Sandbox readiness

    func refreshReadiness() async {
        readinessGeneration += 1
        let generation = readinessGeneration
        let prepared = await LinuxSandbox.shared.isSandboxPrepared()
        let installed = LinuxRootfsManager.shared.isInstalled
        let resetWhileBooted = LinuxRootfsManager.shared.didResetWhileBooted
        guard generation == readinessGeneration else { return }
        readiness = Self.resolvedReadiness(prepared: prepared, rootfsInstalled: installed, didResetWhileBooted: resetWhileBooted)
    }

    /// True readiness from the three facts, including the reset-while-booted case where the
    /// kernel still reports prepared but the rootfs is gone until relaunch.
    static func resolvedReadiness(prepared: Bool, rootfsInstalled: Bool, didResetWhileBooted: Bool) -> MuseSandboxReadiness {
        if !rootfsInstalled || didResetWhileBooted { return .notInstalled }
        return prepared ? .ready : .rootfsInstalled
    }

    // MARK: - Helpers

    private func append(_ kind: MuseSandboxTerminalLine.Kind, token: UUID?, text: String, at: Date) {
        lines.append(MuseSandboxTerminalLine(token: token, kind: kind, text: text, at: at))
        if lines.count > Self.maxTerminalLines {
            lines.removeFirst(lines.count - Self.maxTerminalLines)
        }
    }

    static func cleanTitle(_ title: String, fallback: String) -> String {
        let flattened = title.replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let base = flattened.isEmpty ? fallback : flattened
        return base.count > 80 ? String(base.prefix(80)) + "…" : base
    }

    static func sanitize(_ raw: String) -> String {
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        guard normalized.count > maxLineCharacters else { return normalized }
        return String(normalized.prefix(maxLineCharacters)) + "…"
    }

    nonisolated static func formatDuration(_ seconds: TimeInterval) -> String {
        let whole = max(0, Int(seconds.rounded(.down)))
        return "\(whole)s"
    }

    nonisolated static func elapsedSeconds(since start: Date, now: Date = Date()) -> Int {
        max(0, Int(now.timeIntervalSince(start)))
    }
}
