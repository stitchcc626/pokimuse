// MuseSandboxRuntime.swift — pokimuse
// Shared, observable state for the Muse sandbox: the currently running tool activity (guarded by a
// UUID token so an old task's return cannot clear a newer task), the live command transcript fed
// by LinuxShellExecutor's onLine callback, sandbox readiness, and the terminal-open request used
// by both the status bar and the terminal button.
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

@MainActor
@Observable
final class MuseSandboxRuntime {
    static let shared = MuseSandboxRuntime()
    static let workspacePath = MuseSandboxTools.fileRootGuestPath
    static let workspaceSession = MuseSandboxTools.workspaceSession
    static let maxTerminalLines = 800
    static let maxLineCharacters = 4000

    /// The tool call currently running in Muse mode; nil when idle or stopped.
    private(set) var activity: MuseSandboxActivity?
    /// Live, bounded transcript shared by running tools and the on-demand terminal.
    private(set) var lines: [MuseSandboxTerminalLine] = []
    /// iSH/Alpine readiness shown in the status bar and terminal header.
    private(set) var readiness: MuseSandboxReadiness
    /// Number of terminal-open requests (status bar or terminal button). Testable side effect.
    private(set) var terminalOpenRequestCount = 0
    private var readinessGeneration = 0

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
    /// is replaced, so a stale finish/clear carrying the old token is ignored.
    @discardableResult
    func startActivity(title: String, toolName: String, at: Date = Date()) -> UUID {
        let token = UUID()
        let cleanTitle = Self.cleanTitle(title, fallback: toolName)
        activity = MuseSandboxActivity(token: token, toolName: toolName, title: cleanTitle, startedAt: at)
        append(.info, token: token, text: "● \(cleanTitle) · \(toolName)", at: at)
        return token
    }

    /// Marks the matching activity complete, appends its result line, and clears the live state.
    /// A call with an old token never clears or edits a newer activity.
    func finishActivity(token: UUID, failed: Bool = false, at: Date = Date()) {
        guard let current = activity, current.token == token else { return }
        let elapsed = max(0, at.timeIntervalSince(current.startedAt))
        let mark = failed ? "✗" : "✓"
        append(failed ? .error : .success, token: token,
               text: "\(mark) \(current.title) · \(Self.formatDuration(elapsed))", at: at)
        activity = nil
    }

    /// Clears the live activity only when the token still owns it.
    func clearActivity(token: UUID) {
        guard activity?.token == token else { return }
        activity = nil
    }

    /// ChatModel.stop(): clear any live activity. Terminal history stays readable.
    func resetForStop() {
        activity = nil
    }

    // MARK: - Streaming terminal transcript

    func appendCommand(token: UUID?, command: String, at: Date = Date()) {
        append(.command, token: token, text: "$ " + Self.sanitize(command), at: at)
    }

    func appendOutput(token: UUID?, line: String, at: Date = Date()) {
        let clean = Self.sanitize(line)
        guard !clean.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        append(.output, token: token, text: clean, at: at)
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

    func clearTerminal() {
        lines.removeAll(keepingCapacity: true)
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

    static func formatDuration(_ seconds: TimeInterval) -> String {
        let whole = max(0, Int(seconds.rounded(.down)))
        return "\(whole)s"
    }

    static func elapsedSeconds(since start: Date, now: Date = Date()) -> Int {
        max(0, Int(now.timeIntervalSince(start)))
    }
}
