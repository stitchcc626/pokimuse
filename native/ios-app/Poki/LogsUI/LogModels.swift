import Foundation

/// The severity of a log line. `AppLog.add` classifies lines without an explicit level; lines
/// read from plain-text logs written before the log center are classified the same way.
enum LogLevel: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case debug, info, warning, error

    var id: String { rawValue }

    /// Upper-case name shown in details and in exported lines.
    var title: String {
        switch self {
        case .debug: "DEBUG"
        case .info: "INFO"
        case .warning: "WARNING"
        case .error: "ERROR"
        }
    }

    /// Classifies a message logged without a level from its area and its words.
    static func infer(source: String, message: String) -> LogLevel {
        let area = source.lowercased()
        let text = message.lowercased()
        if errorWords.contains(where: { text.contains($0) }) { return .error }
        if warningWords.contains(where: { text.contains($0) }) { return .warning }
        if debugWords.contains(where: { area.contains($0) }) { return .debug }
        return .info
    }

    private static let errorWords = [
        "failed", "failure", "error", "refused", "denied", "fatal", "crash",
        "could not", "couldn't", "unable to", "not allowed", "exceeded", "exceeds",
        "connection lost", "timed out", "timeout",
    ]
    private static let warningWords = [
        "warning", "warn", "retry", "retrying", "fallback", "skipped", "cancelled",
        "canceled", "unavailable", "stale", "busy", "missing",
    ]
    private static let debugWords = ["debug", "timing", "probe", "benchmark", "frame-probe"]
}

/// One log event as stored in the structured index beside the plain-text log.
struct LogRecord: Codable, Equatable, Sendable {
    var date: Date
    var level: LogLevel
    var source: String
    var message: String
    /// Security-relevant events (approvals, pairings, refused secrets, …) are copied to a durable
    /// audit log so rotation never drops them.
    var isAudit: Bool

    init(date: Date, level: LogLevel, source: String, message: String, isAudit: Bool = false) {
        self.date = date
        self.level = level
        self.source = source
        self.message = message
        self.isAudit = isAudit
    }

    enum CodingKeys: String, CodingKey {
        case date = "t", level = "l", source = "s", message = "m", isAudit = "a"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        date = try container.decode(Date.self, forKey: .date)
        level = try container.decode(LogLevel.self, forKey: .level)
        source = try container.decode(String.self, forKey: .source)
        message = try container.decode(String.self, forKey: .message)
        isAudit = try container.decodeIfPresent(Bool.self, forKey: .isAudit) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(date, forKey: .date)
        try container.encode(level, forKey: .level)
        try container.encode(source, forKey: .source)
        try container.encode(message, forKey: .message)
        if isAudit { try container.encode(true, forKey: .isAudit) }
    }

    /// The invariant every stored and exported line keeps: one line, secrets masked.
    static func normalize(message: String) -> String {
        let singleLine = message
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\n", with: "\\n")
        return LogRedactor.redact(singleLine)
    }

    /// Whether a line describes a security-relevant event worth keeping past rotation.
    static func looksLikeAudit(source: String, message: String) -> Bool {
        let area = source.lowercased()
        if auditAreas.contains(where: { area.contains($0) }) { return true }
        let text = message.lowercased()
        return auditWords.contains(where: { text.contains($0) })
    }

    private static let auditAreas = ["audit", "security", "approval", "pairing", "consent", "permission", "vault", "auth"]
    private static let auditWords = [
        "approval", "approved", "denied", "refused", "granted", "not allowed", "blocked",
        "pairing", "keychain", "credential", "secret", "passcode", "unlock", "unauthorized",
        "permission", "access token", "api key",
    ]
}

/// A log line ready for the log center: a record plus the plain-text file it came from.
struct LogEntry: Identifiable, Equatable, Sendable {
    let id: String
    let date: Date
    let level: LogLevel
    let source: String
    let message: String
    /// The plain-text log file the entry lives in (`poki-log.txt`, `poki-log.1.txt`, …).
    let fileName: String
    /// True when the level was classified from the file and message rather than recorded.
    let levelWasInferred: Bool
    /// True for security audit events, which rotation preserves in the durable audit log.
    let isAudit: Bool

    init(id: String, date: Date, level: LogLevel, source: String, message: String, fileName: String,
         levelWasInferred: Bool, isAudit: Bool = false) {
        self.id = id
        self.date = date
        self.level = level
        self.source = source
        self.message = message
        self.fileName = fileName
        self.levelWasInferred = levelWasInferred
        self.isAudit = isAudit
    }
}

extension LogEntry {
    /// The line in the existing `poki-log.txt` format, with secrets masked.
    var legacyLine: String {
        LogLineCodec.legacyLine(date: date, source: source, message: LogRedactor.redact(message))
    }

    /// The line with its full date, level and source, as details and exports show it.
    var formattedLine: String {
        LogLineCodec.exportLine(date: date, level: level, source: source, message: LogRedactor.redactForExport(message))
    }
}

/// Filters applied by the log center. Empty levels, nil source and nil day mean no restriction.
struct LogFilter: Equatable, Sendable {
    var levels: Set<LogLevel> = []
    var source: String?
    var day: Date?
    var searchText: String = ""

    var isActive: Bool {
        !levels.isEmpty || source != nil || day != nil
            || !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func matches(_ entry: LogEntry, calendar: Calendar = .current) -> Bool {
        if !levels.isEmpty, !levels.contains(entry.level) { return false }
        if let source, entry.source != source { return false }
        if let day, !calendar.isDate(entry.date, inSameDayAs: day) { return false }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            let needle = query.lowercased()
            let fields = [entry.message, entry.source, entry.level.rawValue, entry.level.title]
            if !fields.contains(where: { $0.lowercased().contains(needle) }) { return false }
        }
        return true
    }
}

/// Formats and parses the plain-text log line. The format `HH:mm:ss.SSS [area] message` is shared
/// with existing tools that read `poki-log.txt`, so the plain-text file keeps it unchanged.
enum LogLineCodec {
    private static let timeFormatter = makeFormatter("HH:mm:ss.SSS")
    private static let exportFormatter = makeFormatter("yyyy-MM-dd HH:mm:ss.SSS")
    private static let lineExpression = try! NSRegularExpression(
        pattern: #"^(\d{2}):(\d{2}):(\d{2})\.(\d{3})\s+\[([^\]]+)\]\s+(.*)$"#)

    private static func makeFormatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = format
        return formatter
    }

    /// `10:21:48.123 [voice] turn finished` — the format existing readers of `poki-log.txt` expect.
    static func legacyLine(date: Date, source: String, message: String) -> String {
        "\(timeFormatter.string(from: date)) [\(source)] \(message)"
    }

    /// `2026-12-19 10:21:48.123 [INFO] [voice] turn finished` — details and exports.
    static func exportLine(date: Date, level: LogLevel, source: String, message: String) -> String {
        "\(exportFormatter.string(from: date)) [\(level.title)] [\(source)] \(message)"
    }

    /// Reads a legacy-format line, or keeps the text as the message with the fallback day.
    static func parse(line: String, fallbackDate: Date, calendar: Calendar = .current) -> LogRecord {
        let range = NSRange(line.startIndex..., in: line)
        if let match = lineExpression.firstMatch(in: line, range: range), match.numberOfRanges == 7,
           let hour = int(line, match.range(at: 1)), let minute = int(line, match.range(at: 2)),
           let second = int(line, match.range(at: 3)), let millisecond = int(line, match.range(at: 4)),
           let source = string(line, match.range(at: 5)), let message = string(line, match.range(at: 6)) {
            var components = calendar.dateComponents([.year, .month, .day], from: fallbackDate)
            components.hour = hour
            components.minute = minute
            components.second = second
            components.nanosecond = millisecond * 1_000_000
            let date = calendar.date(from: components) ?? fallbackDate
            let clean = LogRedactor.redact(message.trimmingCharacters(in: .newlines))
            return LogRecord(date: date, level: LogLevel.infer(source: source, message: clean), source: source, message: clean)
        }
        let message = LogRedactor.redact(line)
        return LogRecord(date: fallbackDate, level: LogLevel.infer(source: "log", message: message), source: "log", message: message)
    }

    private static func int(_ text: String, _ range: NSRange) -> Int? {
        guard let range = Range(range, in: text) else { return nil }
        return Int(text[range])
    }

    private static func string(_ text: String, _ range: NSRange) -> String? {
        guard let range = Range(range, in: text) else { return nil }
        return String(text[range])
    }
}
