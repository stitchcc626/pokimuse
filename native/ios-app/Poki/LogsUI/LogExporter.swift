import Foundation

/// Builds a redacted text export of the log entries the log center is showing, in the temporary
/// folder, and returns its URL for the share sheet. Nothing is written to Documents or exposed
/// through File Sharing. Every line passes `LogRedactor.redactForExport` a second time before it
/// is written: Authorization headers, Bearer/Basic credentials, token/api_key/password/cookie
/// fields, JWTs, URL credentials, long random strings and email addresses are masked.
enum LogExporter {
    static func fileName(at date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "poki-log-\(formatter.string(from: date)).txt"
    }

    /// Writes the entries oldest first with a short header and returns the file URL.
    static func export(entries: [LogEntry], filterSummary: String?, directory: URL? = nil,
                       now: Date = Date()) throws -> URL {
        let folder = directory ?? FileManager.default.temporaryDirectory
        if !FileManager.default.fileExists(atPath: folder.path) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let ordered = entries.enumerated().sorted { lhs, rhs in
            if lhs.element.date != rhs.element.date { return lhs.element.date < rhs.element.date }
            return lhs.offset < rhs.offset
        }.map { $0.element }
        let iso = ISO8601DateFormatter()
        var output: [String] = []
        output.append("PokiMuse log export")
        output.append("Exported: \(iso.string(from: now))")
        output.append("Entries: \(ordered.count)")
        output.append("Filter: \(filterSummary ?? "all entries")")
        output.append("Secrets are masked as \(LogRedactor.mark).")
        output.append("")
        for entry in ordered {
            output.append(LogLineCodec.exportLine(date: entry.date, level: entry.level, source: entry.source, message: entry.message))
        }
        // Second pass over the whole document: the ingest rules again, then long random strings
        // and email addresses in anything a line, a legacy file or the filter summary carried.
        let body = LogRedactor.redactForExport(output.joined(separator: "\n") + "\n")
        let url = folder.appendingPathComponent(fileName(at: now))
        try body.write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}
