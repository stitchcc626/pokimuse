import Foundation
import PokiCore
import UIKit

/// What Poki did and why, for the Debug tab's Copy log and the Log Center: runner starts, stops and
/// restarts (with the reason), agent steps, approvals, relay and Live Activity changes. Kept in
/// memory (the last 600 lines) and in `LogCenter`'s files in Caches so a log survives Poki being
/// closed. Lines never hold keys or other secrets: each message passes PokiCore's
/// `StepLabels.withoutTypedText` and `LogRecord.normalize` (which masks secrets) before it is kept.
@MainActor
@Observable
final class AppLog {
    static let shared = AppLog()

    private(set) var lines: [String] = []
    private let limit = 600
    @ObservationIgnored private let store: LogCenter

    private init() {
        let store = LogCenter.shared
        self.store = store
        lines = Array(store.recentLines(limit: limit).suffix(limit))
        add("app", "Poki started (\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?") build \(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"))")
    }

    /// Adds one line, classified from its area and message. The line keeps the existing format
    /// (`HH:mm:ss.SSS [area] message`) in memory and in `poki-log.txt`; `LogCenter` appends it,
    /// rotates the files at the configured size and records the exact date and level beside them.
    func add(_ area: String, _ message: String) {
        add(area, message, level: nil, audit: nil)
    }

    /// Adds one line with an explicit level, or a classified level when `level` is nil.
    func add(_ area: String, _ message: String, level: LogLevel?) {
        add(area, message, level: level, audit: nil)
    }

    /// Adds a security audit event: recorded with `level` and copied to the durable audit log so
    /// rotation never drops it. Call this for approvals, pairing, refused secrets and similar.
    func addAudit(_ area: String, _ message: String, level: LogLevel = .info) {
        add(area, message, level: level, audit: true)
    }

    private func add(_ area: String, _ message: String, level: LogLevel?, audit: Bool?) {
        let date = Date()
        let clean = LogRecord.normalize(message: StepLabels.withoutTypedText(message))
        let line = LogLineCodec.legacyLine(date: date, source: area, message: clean)
        lines.append(line)
        if lines.count > limit { lines.removeFirst(lines.count - limit) }
        let record = LogRecord(
            date: date,
            level: level ?? LogLevel.infer(source: area, message: clean),
            source: area,
            message: clean,
            isAudit: audit ?? LogRecord.looksLikeAudit(source: area, message: clean)
        )
        store.append(record)
    }

    /// Clears the in-memory lines and deletes the log files, archives and audit log.
    func clear() {
        lines = []
        store.clear()
    }

    /// The whole log as text, with a header that says which phone and system it came from.
    var text: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let header = [
            "Poki log, \(ISO8601DateFormatter().string(from: Date()))",
            "Poki \(info["CFBundleShortVersionString"] as? String ?? "?") (\(info["CFBundleVersion"] as? String ?? "?")), \(UIDevice.current.model), iOS \(UIDevice.current.systemVersion)",
            "Relay \(RelayAddress.saved?.origin.host() ?? "not set")",
        ].joined(separator: "\n")
        return ([header] + lines).joined(separator: "\n")
    }
}
