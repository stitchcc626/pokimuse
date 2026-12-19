import Foundation

/// Rotation limits for Poki's log files on this iPhone. The settings screen offers whole
/// megabytes from 1 to 64; the store accepts any byte count from 1 up to 64 MB.
struct LogConfiguration: Equatable, Sendable {
    static let defaultMaxFileSizeBytes = 2 * 1024 * 1024
    static let defaultRetentionCount = 5
    static let megabyte = 1024 * 1024
    static let maxFileSizeRange: ClosedRange<Int> = 1...(64 * megabyte)
    static let retentionRange: ClosedRange<Int> = 1...50

    var maxFileSizeBytes: Int
    var retentionCount: Int

    init(maxFileSizeBytes: Int = Self.defaultMaxFileSizeBytes, retentionCount: Int = Self.defaultRetentionCount) {
        self.maxFileSizeBytes = min(max(maxFileSizeBytes, Self.maxFileSizeRange.lowerBound), Self.maxFileSizeRange.upperBound)
        self.retentionCount = min(max(retentionCount, Self.retentionRange.lowerBound), Self.retentionRange.upperBound)
    }
}

/// What the log center's files take up right now.
struct LogStoreStats: Equatable, Sendable {
    var activeBytes = 0
    var archiveCount = 0
    var auditBytes = 0
    var totalBytes = 0
    var fileNames: [String] = []
}

/// Names of the files the log center owns in its directory (Caches on the phone; never Documents).
enum LogFileNames {
    /// Plain-text log in the format existing tools parse (`HH:mm:ss.SSS [area] message`).
    static let active = "poki-log.txt"
    /// Structured sidecar for the active log (exact date, level and audit flag).
    static let activeIndex = "poki-log.entries.jsonl"
    /// Durable copy of security audit events; never rotated or pruned.
    static let audit = "poki-audit-log.jsonl"

    static func legacyArchive(_ index: Int) -> String { "poki-log.\(index).txt" }
    static func indexArchive(_ index: Int) -> String { "poki-log.entries.\(index).jsonl" }
}

/// Owns Poki's log files: appends each line from `AppLog`, keeps the plain-text file in its
/// existing format for outside tools, stores a structured sidecar with the exact date and level,
/// rotates when the active file reaches the size limit, keeps the newest `retentionCount`
/// archives, and copies security audit events to a durable audit log that rotation never drops.
final class LogCenter: @unchecked Sendable {
    static let shared = LogCenter()

    static let maxFileSizeKey = "poki.logs.maxFileSizeBytes"
    static let retentionKey = "poki.logs.retentionCount"

    let directory: URL
    private let defaults: UserDefaults?
    private let now: @Sendable () -> Date
    private let queue = DispatchQueue(label: "poki.log-center", qos: .utility)
    private let fileManager = FileManager.default
    private var configuration: LogConfiguration

    /// - Parameters:
    ///   - directory: where the log files live. Defaults to the app's Caches folder.
    ///   - configuration: fixed limits for tests and previews; stored defaults apply when nil.
    ///   - defaults: where the limits persist. Defaults to `.standard` only for the shared store.
    ///   - now: clock used when a legacy line has no date of its own.
    init(directory: URL? = nil, configuration: LogConfiguration? = nil, defaults: UserDefaults? = nil,
         now: @escaping @Sendable () -> Date = { Date() }) {
        let resolvedDirectory = directory
            ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let resolvedDefaults = defaults ?? (directory == nil ? UserDefaults.standard : nil)
        self.directory = resolvedDirectory
        self.defaults = resolvedDefaults
        self.now = now
        if let configuration {
            self.configuration = configuration
        } else if let resolvedDefaults {
            let bytes = resolvedDefaults.object(forKey: Self.maxFileSizeKey) as? Int ?? LogConfiguration.defaultMaxFileSizeBytes
            let retention = resolvedDefaults.object(forKey: Self.retentionKey) as? Int ?? LogConfiguration.defaultRetentionCount
            self.configuration = LogConfiguration(maxFileSizeBytes: bytes, retentionCount: retention)
        } else {
            self.configuration = LogConfiguration()
        }
        reconcileStaleIndexLocked()
    }

    // MARK: Settings

    var settings: LogConfiguration {
        queue.sync { configuration }
    }

    func setMaxFileSizeBytes(_ bytes: Int) {
        queue.sync {
            var next = configuration
            next.maxFileSizeBytes = bytes
            configuration = next
            defaults?.set(configuration.maxFileSizeBytes, forKey: Self.maxFileSizeKey)
        }
    }

    func setRetentionCount(_ count: Int) {
        queue.sync {
            var next = configuration
            next.retentionCount = count
            configuration = next
            defaults?.set(configuration.retentionCount, forKey: Self.retentionKey)
            pruneArchivesLocked()
        }
    }

    // MARK: Writing

    /// Records one log event. The plain-text file keeps the existing line format; the structured
    /// sidecar carries the exact date, level and audit flag. Secrets are masked before writing.
    func append(_ record: LogRecord) {
        queue.async { [self] in
            appendLocked(record)
        }
    }

    /// Waits for every append queued so far to reach disk.
    func flush() {
        queue.sync {}
    }

    /// Removes the active log, every rotated archive and the audit log. Waits for pending
    /// writes first so nothing queued before the clear can be appended after it returns.
    func clear() {
        queue.sync {
            let names = (try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? []
            for name in names where Self.isOwnedLogFile(name) {
                try? fileManager.removeItem(at: directory.appendingPathComponent(name))
            }
        }
    }

    // MARK: Reading

    /// All entries from oldest to newest: rotated archives, the active log, and any audit event
    /// whose original file has already rotated away.
    func loadEntries() async -> [LogEntry] {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                continuation.resume(returning: readEntriesLocked())
            }
        }
    }

    func loadEntriesSync() -> [LogEntry] {
        queue.sync { readEntriesLocked() }
    }

    /// The last `limit` plain-text lines, newest active file first and older archives after it.
    /// Used by `AppLog` when it loads its in-memory lines.
    func recentLines(limit: Int) -> [String] {
        queue.sync {
            guard limit > 0 else { return [] }
            var collected: [String] = []
            let activeText = try? String(contentsOf: directory.appendingPathComponent(LogFileNames.active), encoding: .utf8)
            let activeLines = (activeText ?? "").split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            if !activeLines.isEmpty {
                collected = Array(activeLines.suffix(limit))
            }
            var index = 1
            while collected.count < limit {
                let archive = directory.appendingPathComponent(LogFileNames.legacyArchive(index))
                guard let text = try? String(contentsOf: archive, encoding: .utf8) else { break }
                let lines = text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
                let take = Array(lines.suffix(limit - collected.count))
                collected.insert(contentsOf: take, at: 0)
                index += 1
            }
            return Array(collected.suffix(limit))
        }
    }

    func stats() async -> LogStoreStats {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                continuation.resume(returning: statsLocked())
            }
        }
    }

    func statsSync() -> LogStoreStats {
        queue.sync { statsLocked() }
    }

    // MARK: Locked implementation

    private func appendLocked(_ record: LogRecord) {
        ensureDirectoryLocked()
        let message = LogRecord.normalize(message: record.message)
        let source = record.source.replacingOccurrences(of: "\n", with: " ")
        let isAudit = record.isAudit || LogRecord.looksLikeAudit(source: source, message: message)
        let clean = LogRecord(date: record.date, level: record.level, source: source, message: message, isAudit: isAudit)
        let line = LogLineCodec.legacyLine(date: record.date, source: source, message: message)
        guard let lineData = (line + "\n").data(using: .utf8) else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        guard let indexJSON = try? encoder.encode(clean),
              let indexData = (String(decoding: indexJSON, as: UTF8.self) + "\n").data(using: .utf8) else { return }
        let activeURL = directory.appendingPathComponent(LogFileNames.active)
        let indexURL = directory.appendingPathComponent(LogFileNames.activeIndex)
        let limit = configuration.maxFileSizeBytes
        let legacySize = fileSize(activeURL)
        let indexSize = fileSize(indexURL)
        if (legacySize > 0 || indexSize > 0), (legacySize + lineData.count > limit || indexSize + indexData.count > limit) {
            rotateLocked()
        }
        appendBytes(lineData, to: activeURL)
        appendBytes(indexData, to: indexURL)
        if clean.isAudit {
            appendBytes(indexData, to: directory.appendingPathComponent(LogFileNames.audit))
        }
        if fileSize(activeURL) >= limit || fileSize(indexURL) >= limit {
            rotateLocked()
        }
    }

    /// Active → archive 1, archive i → archive i + 1, the oldest archive past `retentionCount`
    /// falls off. The durable audit log is never touched.
    private func rotateLocked() {
        let retention = configuration.retentionCount
        removePairLocked(index: retention)
        if retention > 1 {
            for index in stride(from: retention - 1, through: 1, by: -1) {
                moveItem(archiveURL(kind: .legacy, index: index), archiveURL(kind: .legacy, index: index + 1))
                moveItem(archiveURL(kind: .index, index: index), archiveURL(kind: .index, index: index + 1))
            }
        }
        moveItem(directory.appendingPathComponent(LogFileNames.active), archiveURL(kind: .legacy, index: 1))
        moveItem(directory.appendingPathComponent(LogFileNames.activeIndex), archiveURL(kind: .index, index: 1))
        // Keep an active log file in place (empty until the next line) so the store always holds
        // the current active log plus up to `retentionCount` rotated archives.
        let active = directory.appendingPathComponent(LogFileNames.active)
        if !fileManager.fileExists(atPath: active.path) {
            _ = fileManager.createFile(atPath: active.path, contents: nil)
        }
    }

    private func pruneArchivesLocked() {
        let retention = configuration.retentionCount
        let names = (try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names {
            if let index = Self.legacyArchiveIndex(name), index > retention {
                try? fileManager.removeItem(at: directory.appendingPathComponent(name))
            } else if let index = Self.indexArchiveIndex(name), index > retention {
                try? fileManager.removeItem(at: directory.appendingPathComponent(name))
            }
        }
    }

    /// An outside tool (the simulator benchmark scripts) may delete only `poki-log.txt`. Drop
    /// the structured sidecars that no longer match a plain-text file so stale entries never
    /// resurface; the durable audit log is independent and stays.
    private func reconcileStaleIndexLocked() {
        let names = Set((try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? [])
        let activeLegacyExists = names.contains(LogFileNames.active)
        let anyLegacyArchive = names.contains { Self.legacyArchiveIndex($0) != nil }
        if !activeLegacyExists {
            try? fileManager.removeItem(at: directory.appendingPathComponent(LogFileNames.activeIndex))
        }
        if !activeLegacyExists && !anyLegacyArchive {
            for name in names where Self.indexArchiveIndex(name) != nil {
                try? fileManager.removeItem(at: directory.appendingPathComponent(name))
            }
        }
        for name in names {
            if let index = Self.indexArchiveIndex(name), !names.contains(LogFileNames.legacyArchive(index)) {
                try? fileManager.removeItem(at: directory.appendingPathComponent(name))
            }
        }
    }

    private func readEntriesLocked() -> [LogEntry] {
        var entries = readMainEntriesLocked()
        let audit = readAuditEntriesLocked()
        guard !audit.isEmpty else { return entries }
        var seen = Set(entries.map(Self.identity))
        var added = false
        for entry in audit where !seen.contains(Self.identity(entry)) {
            seen.insert(Self.identity(entry))
            entries.append(entry)
            added = true
        }
        guard added else { return entries }
        // Keep chronological order while preserving file order for entries with equal dates.
        return entries.enumerated().sorted { lhs, rhs in
            if lhs.element.date != rhs.element.date { return lhs.element.date < rhs.element.date }
            return lhs.offset < rhs.offset
        }.map { $0.element }
    }

    private func readMainEntriesLocked() -> [LogEntry] {
        let names = (try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? []
        let archives = names.compactMap { name -> (Int, String)? in
            guard let index = Self.legacyArchiveIndex(name) else { return nil }
            return (index, name)
        }.sorted { $0.0 > $1.0 }
        var entries: [LogEntry] = []
        for (index, name) in archives {
            entries.append(contentsOf: entriesLocked(legacyName: name, indexName: LogFileNames.indexArchive(index)))
        }
        entries.append(contentsOf: entriesLocked(legacyName: LogFileNames.active, indexName: LogFileNames.activeIndex))
        return entries
    }

    private func readAuditEntriesLocked() -> [LogEntry] {
        let url = directory.appendingPathComponent(LogFileNames.audit)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        let records = decodeRecords(text)
        guard !records.isEmpty else { return [] }
        return records.enumerated().map { index, record in
            LogEntry(id: "\(LogFileNames.audit)#\(index)", date: record.date, level: record.level, source: record.source,
                     message: record.message, fileName: LogFileNames.audit, levelWasInferred: false,
                     isAudit: true)
        }
    }

    private func entriesLocked(legacyName: String, indexName: String) -> [LogEntry] {
        let legacyURL = directory.appendingPathComponent(legacyName)
        guard let legacyText = try? String(contentsOf: legacyURL, encoding: .utf8) else { return [] }
        let lines = legacyText.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        guard !lines.isEmpty else { return [] }
        let attributes = try? fileManager.attributesOfItem(atPath: legacyURL.path)
        let fallbackDate = (attributes?[.modificationDate] as? Date) ?? now()
        if let indexText = try? String(contentsOf: directory.appendingPathComponent(indexName), encoding: .utf8) {
            let records = decodeRecords(indexText)
            if records.count == lines.count {
                return records.enumerated().map { index, record in
                    LogEntry(id: "\(legacyName)#\(index)", date: record.date, level: record.level, source: record.source,
                             message: record.message, fileName: legacyName, levelWasInferred: false,
                             isAudit: record.isAudit)
                }
            }
        }
        // No matching sidecar (a log written before the log center, or by an outside tool):
        // parse the plain lines and classify their level from the text.
        let calendar = Calendar.current
        return lines.enumerated().map { index, line in
            let record = LogLineCodec.parse(line: line, fallbackDate: fallbackDate, calendar: calendar)
            return LogEntry(id: "\(legacyName)#\(index)", date: record.date, level: record.level, source: record.source,
                            message: record.message, fileName: legacyName, levelWasInferred: true,
                            isAudit: LogRecord.looksLikeAudit(source: record.source, message: record.message))
        }
    }

    private func decodeRecords(_ text: String) -> [LogRecord] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        var records: [LogRecord] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let data = line.data(using: .utf8), let record = try? decoder.decode(LogRecord.self, from: data) else {
                return []
            }
            records.append(record)
        }
        return records
    }

    private func statsLocked() -> LogStoreStats {
        var stats = LogStoreStats()
        let names = ((try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? []).sorted()
        for name in names {
            let url = directory.appendingPathComponent(name)
            if name == LogFileNames.active {
                stats.activeBytes = fileSize(url)
                stats.totalBytes += stats.activeBytes
                stats.fileNames.append(name)
            } else if name == LogFileNames.audit {
                stats.auditBytes = fileSize(url)
                stats.totalBytes += stats.auditBytes
                stats.fileNames.append(name)
            } else if Self.legacyArchiveIndex(name) != nil {
                stats.archiveCount += 1
                stats.totalBytes += fileSize(url)
                stats.totalBytes += fileSize(directory.appendingPathComponent(LogFileNames.indexArchive(Self.legacyArchiveIndex(name) ?? 0)))
                stats.fileNames.append(name)
            }
        }
        return stats
    }

    // MARK: Helpers

    private enum ArchiveKind { case legacy, index }

    private func archiveURL(kind: ArchiveKind, index: Int) -> URL {
        let name = kind == .legacy ? LogFileNames.legacyArchive(index) : LogFileNames.indexArchive(index)
        return directory.appendingPathComponent(name)
    }

    private func removePairLocked(index: Int) {
        try? fileManager.removeItem(at: archiveURL(kind: .legacy, index: index))
        try? fileManager.removeItem(at: archiveURL(kind: .index, index: index))
    }

    private func ensureDirectoryLocked() {
        guard !fileManager.fileExists(atPath: directory.path) else { return }
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private func fileSize(_ url: URL) -> Int {
        ((try? fileManager.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue ?? 0
    }

    private func appendBytes(_ data: Data, to url: URL) {
        if !fileManager.fileExists(atPath: url.path) {
            _ = fileManager.createFile(atPath: url.path, contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data)
    }

    private func moveItem(_ from: URL, _ to: URL) {
        guard fileManager.fileExists(atPath: from.path) else { return }
        try? fileManager.removeItem(at: to)
        try? fileManager.moveItem(at: from, to: to)
    }

    private static func identity(_ entry: LogEntry) -> String {
        "\(Int64((entry.date.timeIntervalSince1970 * 1000).rounded()))|\(entry.source)|\(entry.message)"
    }

    private static func legacyArchiveIndex(_ name: String) -> Int? {
        guard name.hasPrefix("poki-log."), name.hasSuffix(".txt") else { return nil }
        let middle = name.dropFirst("poki-log.".count).dropLast(".txt".count)
        guard !middle.isEmpty, middle.allSatisfy(\.isNumber), let index = Int(middle), index > 0 else { return nil }
        return index
    }

    private static func indexArchiveIndex(_ name: String) -> Int? {
        guard name.hasPrefix("poki-log.entries."), name.hasSuffix(".jsonl") else { return nil }
        let middle = name.dropFirst("poki-log.entries.".count).dropLast(".jsonl".count)
        guard !middle.isEmpty, middle.allSatisfy(\.isNumber), let index = Int(middle), index > 0 else { return nil }
        return index
    }

    private static func isOwnedLogFile(_ name: String) -> Bool {
        name == LogFileNames.active || name == LogFileNames.activeIndex || name == LogFileNames.audit
            || legacyArchiveIndex(name) != nil || indexArchiveIndex(name) != nil
    }
}
