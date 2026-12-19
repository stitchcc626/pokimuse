import XCTest
@testable import Poki

final class PokimuseLogsTests: XCTestCase {
    private var folders: [URL] = []

    override func tearDown() {
        for folder in folders { try? FileManager.default.removeItem(at: folder) }
        folders = []
        super.tearDown()
    }

    private func makeStore(maxFileSizeBytes: Int = 256 * 1024, retentionCount: Int = 5,
                           now: @escaping @Sendable () -> Date = { Date() }) -> LogCenter {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("pokimuse-logs-\(UUID().uuidString)", isDirectory: true)
        folders.append(folder)
        return LogCenter(directory: folder,
                         configuration: LogConfiguration(maxFileSizeBytes: maxFileSizeBytes, retentionCount: retentionCount),
                         now: now)
    }

    private func date(day: Int, hour: Int = 10, minute: Int = 0, second: Int = 0, millisecond: Int = 0) -> Date {
        var components = DateComponents()
        components.year = 2026
        components.month = 12
        components.day = day
        components.hour = hour
        components.minute = minute
        components.second = second
        components.nanosecond = millisecond * 1_000_000
        return Calendar.current.date(from: components)!
    }

    private func filler(_ index: Int, letter: String) -> String {
        "filler-\(String(format: "%03d", index))-" + String(repeating: letter, count: 40)
    }

    // MARK: Configuration

    func testDefaultConfigurationIsTwoMegabytesAndFiveRetainedFiles() {
        let configuration = LogConfiguration()
        XCTAssertEqual(configuration.maxFileSizeBytes, 2 * 1024 * 1024)
        XCTAssertEqual(configuration.retentionCount, 5)
        let low = LogConfiguration(maxFileSizeBytes: 0, retentionCount: 0)
        XCTAssertEqual(low.maxFileSizeBytes, LogConfiguration.maxFileSizeRange.lowerBound)
        XCTAssertEqual(low.retentionCount, LogConfiguration.retentionRange.lowerBound)
        let high = LogConfiguration(maxFileSizeBytes: .max, retentionCount: 999)
        XCTAssertEqual(high.maxFileSizeBytes, LogConfiguration.maxFileSizeRange.upperBound)
        XCTAssertEqual(high.retentionCount, LogConfiguration.retentionRange.upperBound)
    }

    func testSettingsPersistAndReloadFromDefaults() throws {
        let suite = "pokimuse-logs-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("pokimuse-logs-\(UUID().uuidString)", isDirectory: true)
        folders.append(folder)
        let store = LogCenter(directory: folder, defaults: defaults)
        XCTAssertEqual(store.settings.maxFileSizeBytes, 2 * 1024 * 1024)
        XCTAssertEqual(store.settings.retentionCount, 5)
        store.setMaxFileSizeBytes(5 * 1024 * 1024)
        store.setRetentionCount(3)
        let reloaded = LogCenter(directory: folder, defaults: defaults)
        XCTAssertEqual(reloaded.settings.maxFileSizeBytes, 5 * 1024 * 1024)
        XCTAssertEqual(reloaded.settings.retentionCount, 3)
    }

    // MARK: Redaction

    func testRedactorMasksAuthorizationTokensAndPasswords() {
        let jwt = "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.c2lnbmF0dXJl"
        let samples: [(input: String, secrets: [String])] = [
            ("Authorization: Bearer \(jwt)", [jwt, "Bearer \(jwt)"]),
            ("authorization: Basic dXNlcjpwYXNz", ["dXNlcjpwYXNz"]),
            ("proxy-authorization=token abc123def456", ["abc123def456"]),
            ("Cookie: session=abc123; theme=dark", ["abc123", "theme=dark"]),
            ("api_key=sk-1234567890abcdefghijklmnop", ["sk-1234567890abcdefghijklmnop"]),
            ("openai key: sk-proj-abcdefghijklmnopqrstuvwx", ["sk-proj-abcdefghijklmnopqrstuvwx"]),
            (#"{"password":"hunter2","refresh_token":"rt_1234567890abcdef","user":"bob"}"#, ["hunter2", "rt_1234567890abcdef"]),
            ("client_secret=xyz789&access_token=at-987654321", ["xyz789", "at-987654321"]),
            ("token: \(jwt)", [jwt]),
            ("https://alice:s3cret@example.com/path", ["s3cret"]),
            ("using ghp_ABCDEFGHIJKLMNOPQRSTUVWX123456 and AIzaSyA1234567890abcdefghijklmnop",
             ["ghp_ABCDEFGHIJKLMNOPQRSTUVWX123456", "AIzaSyA1234567890abcdefghijklmnop"]),
            (#"{"Authorization":"Bearer abc123def456","token":"tok_998877665544"}"#, ["abc123def456", "tok_998877665544"]),
        ]
        for sample in samples {
            let output = LogRedactor.redact(sample.input)
            for secret in sample.secrets {
                XCTAssertFalse(output.contains(secret), "secret \(secret) leaked in: \(output)")
            }
            XCTAssertTrue(output.contains(LogRedactor.mark), "nothing was masked in: \(output)")
            XCTAssertEqual(LogRedactor.redact(output), output, "redaction must be idempotent: \(output)")
        }
    }

    func testRedactorLeavesOrdinaryTextAlone() {
        let ordinary = [
            "Poki started (0.1.0 build 1)",
            "Test Connection, key not set",
            "token count: 3",
            "the password prompt was dismissed",
            "https://example.com/hello?page=2",
            "Basic configuration loaded",
            "keyboard layout changed",
            "monkey: banana",
            "api keys rotate on the server",
            "turn finished",
        ]
        for line in ordinary {
            XCTAssertEqual(LogRedactor.redact(line), line)
        }
    }

    func testExportRedactionAddsLongRandomStringsAndEmailsOnTopOfIngestRules() {
        let uuid = UUID().uuidString
        let marker = "test-flow-\(uuid)"
        XCTAssertEqual(LogRedactor.redact(marker), marker, "ingest keeps identifiers so existing log markers still match")
        let longRandom = "AbCdEfGhIjKlMnOpQrStUvWxYz0123456789abcd"
        let line = "request id \(longRandom) from bob@example.com used \(uuid)"
        XCTAssertEqual(LogRedactor.redact(line), line, "the ingest pass leaves plain identifiers alone")
        let safe = LogRedactor.redactForExport(line)
        XCTAssertFalse(safe.contains(longRandom), safe)
        XCTAssertFalse(safe.contains("bob@example.com"), safe)
        XCTAssertFalse(safe.contains(uuid), safe)
        XCTAssertTrue(safe.contains(LogRedactor.mark), safe)
        XCTAssertEqual(LogRedactor.redactForExport(safe), safe, "export redaction is idempotent")

        // A dirty line that never passed through AppLog is masked again at export time.
        let dirty = "Authorization: Bearer abc123def456 JWT eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.c2lnbmF0dXJl api_key=sk-1234567890abcdefghijklmnop password: hunter2"
        let clean = LogRedactor.redactForExport(dirty)
        for secret in ["abc123def456", "eyJhbGciOiJIUzI1NiJ9", "sk-1234567890abcdefghijklmnop", "hunter2"] {
            XCTAssertFalse(clean.contains(secret), "\(secret) leaked in: \(clean)")
        }
    }

    func testNormalizeKeepsOneLineAndMasksSecrets() {
        let normalized = LogRecord.normalize(message: "first\nsecond Authorization: Bearer topsecret123")
        XCTAssertFalse(normalized.contains("\n"))
        XCTAssertTrue(normalized.contains("\\n"))
        XCTAssertFalse(normalized.contains("topsecret123"))
        XCTAssertEqual(LogRecord.normalize(message: normalized), normalized, "normalize is idempotent")
    }

    // MARK: Filtering

    func testFilterByLevelSourceDayAndSearch() {
        let calendar = Calendar.current
        let day1 = date(day: 18, hour: 9)
        let day2 = date(day: 19, hour: 9)
        let entries = [
            LogEntry(id: "1", date: day1, level: .info, source: "app", message: "Poki started", fileName: "poki-log.txt", levelWasInferred: false),
            LogEntry(id: "2", date: day1, level: .error, source: "runner", message: "runner failed to start", fileName: "poki-log.txt", levelWasInferred: false),
            LogEntry(id: "3", date: day2, level: .warning, source: "voice", message: "connection retry", fileName: "poki-log.1.txt", levelWasInferred: false),
            LogEntry(id: "4", date: day2, level: .debug, source: "voice", message: "bridge chunk timing 12 ms", fileName: "poki-log.txt", levelWasInferred: false),
        ]
        XCTAssertTrue(entries.allSatisfy { LogFilter().matches($0) })
        XCTAssertEqual(entries.filter { LogFilter(levels: [.error, .warning]).matches($0) }.map(\.id), ["2", "3"])
        XCTAssertEqual(entries.filter { LogFilter(source: "voice").matches($0) }.map(\.id), ["3", "4"])
        XCTAssertEqual(entries.filter { LogFilter(day: calendar.startOfDay(for: day2)).matches($0) }.map(\.id), ["3", "4"])
        XCTAssertEqual(entries.filter { LogFilter(searchText: "FAILED").matches($0) }.map(\.id), ["2"])
        XCTAssertEqual(entries.filter { LogFilter(searchText: "voice").matches($0) }.map(\.id), ["3", "4"])
        XCTAssertEqual(entries.filter { LogFilter(searchText: "warning").matches($0) }.map(\.id), ["3"])
        let combined = LogFilter(levels: [.debug, .warning], source: "voice", day: calendar.startOfDay(for: day2), searchText: "timing")
        XCTAssertEqual(entries.filter { combined.matches($0) }.map(\.id), ["4"])
        XCTAssertTrue(combined.isActive)
        XCTAssertFalse(LogFilter().isActive)
    }

    // MARK: Rotation and retention

    func testRotationKeepsActiveLogAndNewestArchivesWithinLimits() {
        let store = makeStore(maxFileSizeBytes: 360, retentionCount: 3)
        for index in 1...40 {
            store.append(LogRecord(date: date(day: 19, hour: 10, minute: 0, second: index), level: .info,
                                   source: "rotate", message: filler(index, letter: "x")))
        }
        store.flush()
        let folder = store.directory
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let archives = names.filter { $0.hasPrefix("poki-log.") && $0.hasSuffix(".txt") && $0 != LogFileNames.active }
        XCTAssertEqual(archives.count, 3, "active log plus the newest three archives are kept")
        let indexArchives = names.filter { $0.hasPrefix("poki-log.entries.") && $0.hasSuffix(".jsonl") && $0 != LogFileNames.activeIndex }
        XCTAssertEqual(indexArchives.count, 3)
        XCTAssertEqual(archives.sorted(), ["poki-log.1.txt", "poki-log.2.txt", "poki-log.3.txt"])
        for name in archives + [LogFileNames.active, LogFileNames.activeIndex] {
            let url = folder.appendingPathComponent(name)
            guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue else { continue }
            XCTAssertLessThanOrEqual(size, 360, "\(name) must stay within the configured limit")
        }
        let entries = store.loadEntriesSync()
        XCTAssertFalse(entries.isEmpty)
        XCTAssertTrue(entries.contains { $0.message.contains("filler-040") }, "newest entry is kept")
        XCTAssertFalse(entries.contains { $0.message.contains("filler-001") }, "oldest entries fall off past retention")
        XCTAssertEqual(entries.map(\.date), entries.map(\.date).sorted(), "archives and active log read oldest first")
        XCTAssertTrue(entries.allSatisfy { $0.level == .info && $0.source == "rotate" && !$0.levelWasInferred })
    }

    func testRetentionSettingPrunesOlderArchivesImmediately() {
        let store = makeStore(maxFileSizeBytes: 360, retentionCount: 5)
        for index in 1...40 {
            store.append(LogRecord(date: date(day: 19, hour: 10, minute: 0, second: index), level: .info,
                                   source: "rotate", message: filler(index, letter: "y")))
        }
        store.flush()
        let folder = store.directory
        func legacyArchives() -> [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
                .filter { $0.hasPrefix("poki-log.") && $0.hasSuffix(".txt") && $0 != LogFileNames.active }
        }
        func indexArchives() -> [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
                .filter { $0.hasPrefix("poki-log.entries.") && $0.hasSuffix(".jsonl") && $0 != LogFileNames.activeIndex }
        }
        XCTAssertEqual(legacyArchives().count, 5)
        store.setRetentionCount(2)
        store.flush()
        XCTAssertEqual(store.settings.retentionCount, 2)
        XCTAssertEqual(legacyArchives().sorted(), ["poki-log.1.txt", "poki-log.2.txt"])
        XCTAssertEqual(indexArchives().sorted(), ["poki-log.entries.1.jsonl", "poki-log.entries.2.jsonl"])
        let entries = store.loadEntriesSync()
        XCTAssertTrue(entries.contains { $0.message.contains("filler-040") })
        XCTAssertFalse(entries.contains { $0.message.contains("filler-001") })
    }

    // MARK: Structured index, legacy fallback and audit

    func testEntriesKeepRecordedDateLevelAndFallBackToLegacyLines() throws {
        let store = makeStore()
        let first = date(day: 18, hour: 23, minute: 59, second: 59, millisecond: 321)
        let second = date(day: 19, hour: 0, minute: 1, second: 5, millisecond: 7)
        store.append(LogRecord(date: first, level: .warning, source: "voice", message: "connection retry"))
        store.append(LogRecord(date: second, level: .error, source: "runner", message: "runner failed: api_key=supersecret123"))
        store.flush()
        let entries = store.loadEntriesSync()
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries[0].date.timeIntervalSince1970, first.timeIntervalSince1970, accuracy: 0.002)
        XCTAssertEqual(entries[0].level, .warning)
        XCTAssertEqual(entries[0].source, "voice")
        XCTAssertFalse(entries[0].levelWasInferred)
        XCTAssertFalse(entries[1].message.contains("supersecret123"), "store redacts on the way in")
        XCTAssertTrue(entries[1].message.contains(LogRedactor.mark))

        // The plain-text file keeps the legacy format external scripts parse.
        let legacyURL = store.directory.appendingPathComponent(LogFileNames.active)
        let legacyText = try String(contentsOf: legacyURL, encoding: .utf8)
        XCTAssertTrue(legacyText.contains("[voice] connection retry"))
        XCTAssertFalse(legacyText.contains("supersecret123"))
        let firstLine = legacyText.split(separator: "\n").first.map(String.init) ?? ""
        XCTAssertNotNil(firstLine.range(of: #"^\d{2}:\d{2}:\d{2}\.\d{3} \[voice\] connection retry$"#, options: .regularExpression), firstLine)

        // Without the sidecar, the log center still parses the plain lines.
        try FileManager.default.removeItem(at: store.directory.appendingPathComponent(LogFileNames.activeIndex))
        let fallback = store.loadEntriesSync()
        XCTAssertEqual(fallback.count, 2)
        XCTAssertEqual(fallback.map(\.message), entries.map(\.message))
        XCTAssertEqual(fallback.map(\.source), ["voice", "runner"])
        XCTAssertTrue(fallback.allSatisfy(\.levelWasInferred))
        XCTAssertEqual(fallback[0].level, .warning)
        XCTAssertEqual(fallback[1].level, .error)
    }

    func testAuditEventsSurviveRotationWithoutDuplicates() throws {
        let store = makeStore(maxFileSizeBytes: 360, retentionCount: 2)
        let auditDate = date(day: 19, hour: 9, minute: 0, second: 0)
        store.append(LogRecord(date: auditDate, level: .warning, source: "approval", message: "owner denied the request", isAudit: true))
        store.append(LogRecord(date: auditDate.addingTimeInterval(1), level: .info, source: "auto", message: "unrelated ordinary line", isAudit: false))
        store.flush()
        XCTAssertEqual(store.loadEntriesSync().filter { $0.message == "owner denied the request" }.count, 1,
                       "still in the main files: shown once")

        for index in 0..<120 {
            store.append(LogRecord(date: auditDate.addingTimeInterval(Double(10 + index)), level: .info,
                                   source: "rotate", message: filler(index, letter: "z"), isAudit: false))
        }
        store.flush()
        let folder = store.directory
        let legacyNames = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { $0.hasPrefix("poki-log.") && $0.hasSuffix(".txt") }
        var combinedLegacy = ""
        for name in legacyNames {
            combinedLegacy += (try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)) ?? ""
        }
        XCTAssertFalse(combinedLegacy.contains("owner denied the request"), "rotation has dropped the original line")

        let entries = store.loadEntriesSync()
        let audits = entries.filter { $0.message == "owner denied the request" }
        XCTAssertEqual(audits.count, 1, "the audit event survives rotation exactly once")
        XCTAssertTrue(audits[0].isAudit)
        XCTAssertEqual(audits[0].source, "approval")
        XCTAssertEqual(audits[0].level, .warning)
        XCTAssertEqual(audits[0].fileName, LogFileNames.audit)
        XCTAssertEqual(audits[0].date.timeIntervalSince1970, auditDate.timeIntervalSince1970, accuracy: 0.002)
        XCTAssertEqual(entries.map(\.date), entries.map(\.date).sorted(), "merged entries stay chronological")
        XCTAssertFalse(entries.contains { $0.message == "unrelated ordinary line" }, "non-audit lines from the same old file are gone")

        let auditURL = folder.appendingPathComponent(LogFileNames.audit)
        XCTAssertTrue(FileManager.default.fileExists(atPath: auditURL.path))
        let auditText = try String(contentsOf: auditURL, encoding: .utf8)
        XCTAssertTrue(auditText.contains("owner denied the request"))

        // Lowering retention prunes archives but never the audit log.
        store.setRetentionCount(1)
        store.flush()
        XCTAssertTrue(FileManager.default.fileExists(atPath: auditURL.path))
        XCTAssertEqual(store.loadEntriesSync().filter { $0.message == "owner denied the request" }.count, 1)
    }

    func testAuditDetectionCoversSecurityEventsAndSkipsOrdinaryLines() {
        XCTAssertTrue(LogRecord.looksLikeAudit(source: "approval", message: "request shown"))
        XCTAssertTrue(LogRecord.looksLikeAudit(source: "pairing", message: "pairing file restored from the Keychain after a reinstall"))
        XCTAssertTrue(LogRecord.looksLikeAudit(source: "chat", message: "refused ask_user requesting a secret or verification code"))
        XCTAssertTrue(LogRecord.looksLikeAudit(source: "notice", message: "notifications denied"))
        XCTAssertFalse(LogRecord.looksLikeAudit(source: "voice", message: "turn finished"))
        XCTAssertFalse(LogRecord.looksLikeAudit(source: "app", message: "Poki started (0.1.0 build 1)"))
        XCTAssertFalse(LogRecord.looksLikeAudit(source: "chat-timing", message: "workspace planning took 120 ms"))
    }

    // MARK: Clearing

    func testClearRemovesActiveLogsArchivesAndAuditLog() {
        let store = makeStore(maxFileSizeBytes: 360, retentionCount: 3)
        store.append(LogRecord(date: date(day: 19, hour: 9), level: .error, source: "pairing",
                               message: "pairing file restored from the Keychain", isAudit: true))
        for index in 0..<40 {
            store.append(LogRecord(date: date(day: 19, hour: 10, second: index), level: .info,
                                   source: "rotate", message: filler(index, letter: "q")))
        }
        store.flush()
        XCTAssertFalse(store.loadEntriesSync().isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.directory.appendingPathComponent(LogFileNames.audit).path))
        store.clear()
        XCTAssertTrue(store.loadEntriesSync().isEmpty)
        let leftovers = ((try? FileManager.default.contentsOfDirectory(atPath: store.directory.path)) ?? [])
            .filter { $0.hasPrefix("poki-log") || $0.hasPrefix("poki-audit") }
        XCTAssertTrue(leftovers.isEmpty, "clear removes every log file, found \(leftovers)")
        store.append(LogRecord(date: date(day: 19, hour: 11), level: .info, source: "app", message: "fresh start"))
        store.flush()
        XCTAssertEqual(store.loadEntriesSync().map(\.message), ["fresh start"])
    }

    // MARK: Export

    func testExportWritesHeaderOrderAndSecondaryRedaction() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("pokimuse-export-\(UUID().uuidString)", isDirectory: true)
        folders.append(folder)
        let now = date(day: 19, hour: 12, minute: 34, second: 56)
        let random = "Zx9Yw8Vu7Ts6Rq5Po4Nm3Lk2Jh1Gf0Ed"
        let entries = [
            LogEntry(id: "1", date: date(day: 19, hour: 10, minute: 0, second: 2), level: .error, source: "runner",
                     message: "runner failed Authorization: Bearer abc123def456 token=abc123secret mail bob@example.com id \(random)",
                     fileName: "poki-log.txt", levelWasInferred: false),
            LogEntry(id: "2", date: date(day: 19, hour: 10, minute: 0, second: 1), level: .info, source: "app",
                     message: "Poki started", fileName: "poki-log.1.txt", levelWasInferred: false),
        ]
        let url = try LogExporter.export(entries: entries, filterSummary: "source=runner", directory: folder, now: now)
        XCTAssertEqual(url.lastPathComponent, "poki-log-20261219-123456.txt")
        XCTAssertEqual(url.deletingLastPathComponent().standardizedFileURL.path, folder.standardizedFileURL.path)
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(text.contains("PokiMuse log export"))
        XCTAssertTrue(text.contains("Entries: 2"))
        XCTAssertTrue(text.contains("Filter: source=runner"))
        for secret in ["abc123def456", "abc123secret", "bob@example.com", random] {
            XCTAssertFalse(text.contains(secret), "\(secret) leaked in export:\n\(text)")
        }
        XCTAssertTrue(text.contains(LogRedactor.mark))
        let lines = text.split(separator: "\n").map(String.init)
        let appLine = try XCTUnwrap(lines.first { $0.contains("Poki started") })
        XCTAssertTrue(appLine.hasPrefix("2026-12-19 10:00:01.000 [INFO] [app] "), appLine)
        let appIndex = try XCTUnwrap(lines.firstIndex(of: appLine))
        let runnerIndex = try XCTUnwrap(lines.firstIndex { $0.contains("runner failed") })
        XCTAssertLessThan(appIndex, runnerIndex, "oldest entry is written first")
        // The export never touches Documents.
        XCTAssertFalse(url.path.contains("/Documents"))
    }

    func testSharedStoreLivesInCachesAndDefaultExportStaysInTemporaryDirectory() throws {
        let caches = try XCTUnwrap(FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first)
        XCTAssertEqual(LogCenter.shared.directory.standardizedFileURL, caches.standardizedFileURL)
        XCTAssertFalse(LogCenter.shared.directory.path.contains("/Documents"))
        let url = try LogExporter.export(entries: [], filterSummary: nil)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(url.deletingLastPathComponent().standardizedFileURL.path,
                       FileManager.default.temporaryDirectory.standardizedFileURL.path)
        XCTAssertFalse(url.path.contains("/Documents"))
    }

    // MARK: Legacy format and AppLog integration

    func testLegacyLineParserReadsTheExistingFormat() throws {
        let fallback = date(day: 19, hour: 15, minute: 30)
        let parsed = LogLineCodec.parse(line: "09:08:07.654 [voice] turn finished", fallbackDate: fallback, calendar: .current)
        XCTAssertEqual(parsed.source, "voice")
        XCTAssertEqual(parsed.message, "turn finished")
        XCTAssertEqual(parsed.level, .info)
        let components = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second, .nanosecond], from: parsed.date)
        XCTAssertEqual(components.year, 2026)
        XCTAssertEqual(components.month, 12)
        XCTAssertEqual(components.day, 19)
        XCTAssertEqual(components.hour, 9)
        XCTAssertEqual(components.minute, 8)
        XCTAssertEqual(components.second, 7)
        XCTAssertEqual((components.nanosecond ?? 0) / 1_000_000, 654)
        XCTAssertEqual(LogLineCodec.legacyLine(date: parsed.date, source: "voice", message: "turn finished"),
                       "09:08:07.654 [voice] turn finished")
        let raw = LogLineCodec.parse(line: "plain continuation line", fallbackDate: fallback, calendar: .current)
        XCTAssertEqual(raw.message, "plain continuation line")
        XCTAssertEqual(raw.source, "log")
    }

    @MainActor
    func testAppLogRedactsSecretsAndClearEmptiesTheSharedLog() async throws {
        AppLog.shared.clear()
        defer { AppLog.shared.clear() }
        let secret = "sk-test-\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        let marker = "audit-\(UUID().uuidString)"
        AppLog.shared.add("logs-test", "Authorization: Bearer \(secret)")
        AppLog.shared.add("voice", "turn finished")
        AppLog.shared.addAudit("security", "owner approved the pairing \(marker)")
        XCTAssertTrue(AppLog.shared.lines.contains { $0.hasSuffix("[voice] turn finished") },
                      "existing line format stays suffix-compatible")
        XCTAssertFalse(AppLog.shared.lines.joined(separator: "\n").contains(secret))
        XCTAssertTrue(AppLog.shared.lines.contains { $0.contains("[REDACTED]") })

        LogCenter.shared.flush()
        let stored = LogCenter.shared.loadEntriesSync()
        let voice = try XCTUnwrap(stored.last { $0.message == "turn finished" })
        XCTAssertEqual(voice.source, "voice")
        XCTAssertEqual(voice.level, .info)
        XCTAssertFalse(stored.contains { $0.message.contains(secret) }, "secrets never reach the log files")
        let audit = try XCTUnwrap(stored.last { $0.message.contains(marker) })
        XCTAssertTrue(audit.isAudit)
        let caches = try XCTUnwrap(FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first)
        let auditText = try String(contentsOf: caches.appendingPathComponent(LogFileNames.audit), encoding: .utf8)
        XCTAssertTrue(auditText.contains(marker))

        AppLog.shared.clear()
        XCTAssertTrue(AppLog.shared.lines.isEmpty)
        XCTAssertTrue(LogCenter.shared.loadEntriesSync().isEmpty)
    }
}
