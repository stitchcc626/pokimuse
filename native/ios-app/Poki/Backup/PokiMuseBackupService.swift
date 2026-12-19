import Foundation

extension Notification.Name {
    /// Posted on the main actor after a backup has been merged in or replaced data.
    static let pokimuseBackupDidRestore = Notification.Name("pokimuse.backup.restored")
}

struct BackupSessionRestoreOutcome: Equatable, Sendable {
    var restored: Int = 0
    var failed: Int = 0
}

struct BackupPluginRestoreOutcome: Equatable, Sendable {
    var applied: Int = 0
    var failed: Int = 0
    var warnings: [String] = []
}

/// Everything the backup service touches, as closures around the app's own stores. The live wiring
/// lives in `PokiMuseBackupLive`; tests supply in-memory implementations of the same shape.
struct PokiMuseBackupEnvironment {
    var appVersion: String = "0.0.0"
    var defaults: UserDefaults = .standard
    var readMemory: () throws -> BackupValue? = { nil }
    var writeMemory: (_ memory: BackupValue, _ mode: BackupRestoreMode) throws -> String = { _, _ in "" }
    var readMuseGoals: () throws -> BackupValue? = { nil }
    var writeMuseGoals: (_ goals: BackupValue, _ mode: BackupRestoreMode) throws -> Int = { _, _ in 0 }
    var readSessions: () -> [BackupValue] = { [] }
    var writeSessions: (_ sessions: [BackupValue], _ mode: BackupRestoreMode) throws -> BackupSessionRestoreOutcome = { _, _ in BackupSessionRestoreOutcome() }
    var readPlugins: () -> [BackupPluginEntry] = { [] }
    var writePlugins: ((_ plugins: [BackupPluginEntry], _ mode: BackupRestoreMode) throws -> BackupPluginRestoreOutcome)? = nil
    /// Only these folders are listed or written by a backup. Empty means no sandbox files.
    var sandboxRoots: [BackupSandboxRoot] = []
    /// Where automatic pre-restore snapshots go (outside the sandbox folders, never listed by a backup).
    var snapshotsDirectory: URL = FileManager.default.temporaryDirectory.appendingPathComponent("pokimuse-backups", isDirectory: true)
    /// Awaited before export or restore; the live one waits for the session list to finish loading.
    var prepare: (() async -> Void)? = nil
}

struct PokimuseBackupExport: Equatable, Sendable {
    let data: Data
    let filename: String
    let summary: PokimuseBackupSummary
}

struct PokimuseBackupRestoreReport: Equatable, Sendable {
    var mode: BackupRestoreMode
    var summary: PokimuseBackupSummary
    var snapshotFilename: String? = nil
    var memoryMessage: String? = nil
    var museGoalsRestored: Int = 0
    var sessionsRestored: Int = 0
    var sessionsFailed: Int = 0
    var pluginsRestored: Int = 0
    var pluginsFailed: Int = 0
    var settingsRestored: Int = 0
    var sandboxFilesWritten: Int = 0
    var sandboxFilesSkipped: Int = 0
    var warnings: [String] = []
}

/// Exports and restores a pokimuse backup. Every entry point decodes and verifies the whole file
/// (size, format, version, SHA-256) before changing anything; a damaged or truncated file fails
/// with the phone's data untouched. Replace mode first writes an automatic local snapshot of the
/// current data and stops if that snapshot cannot be saved.
@MainActor
final class PokiMuseBackupService {
    let environment: PokiMuseBackupEnvironment

    init(environment: PokiMuseBackupEnvironment) {
        self.environment = environment
    }

    /// Waits until the stores the live environment reads are ready. A no-op for other environments.
    func prepare() async {
        await environment.prepare?()
    }

    // MARK: Export

    func makePayload(includeSandboxContents: Bool, now: Date = Date()) throws -> PokimuseBackupPayload {
        var payload = PokimuseBackupPayload()
        payload.settings = BackupSettingsPolicy.export(from: environment.defaults)
        payload.memory = try environment.readMemory()
        payload.museGoals = try environment.readMuseGoals()
        payload.sessions = environment.readSessions()
        payload.plugins = environment.readPlugins()
        var sandbox: [BackupSandboxEntry] = []
        for root in environment.sandboxRoots {
            sandbox.append(contentsOf: BackupSandbox.scan(root: root, includeContents: includeSandboxContents))
        }
        payload.sandbox = sandbox.sorted { $0.path < $1.path }
        return payload
    }

    /// What a backup made right now would contain, for the screen's summary.
    func currentSummary(now: Date = Date()) -> PokimuseBackupSummary {
        let payload = (try? makePayload(includeSandboxContents: false, now: now)) ?? PokimuseBackupPayload()
        return payload.summary(schemaVersion: PokimuseBackupCodec.currentVersion, exportedAt: PokimuseBackupCodec.iso8601(now), appVersion: environment.appVersion)
    }

    func export(includeSandboxContents: Bool, now: Date = Date()) throws -> PokimuseBackupExport {
        let payload = try makePayload(includeSandboxContents: includeSandboxContents, now: now)
        let data = try PokimuseBackupCodec.encode(payload, exportedAt: now, appVersion: environment.appVersion)
        let summary = payload.summary(schemaVersion: PokimuseBackupCodec.currentVersion, exportedAt: PokimuseBackupCodec.iso8601(now), appVersion: environment.appVersion)
        return PokimuseBackupExport(data: data, filename: "pokimuse-backup-\(PokimuseBackupCodec.filenameDate(now)).json", summary: summary)
    }

    /// Verifies a picked file and describes it, without touching any data.
    func inspect(_ data: Data) throws -> PokimuseBackupSummary {
        try PokimuseBackupCodec.decode(data).summary
    }

    // MARK: Snapshots

    /// Writes a complete backup of the current data (sandbox contents included) into the snapshots
    /// directory and returns its URL. Used before a replace and available on its own.
    @discardableResult
    func saveSnapshot(now: Date = Date(), reason: String = "pre-restore") throws -> URL {
        let payload = try makePayload(includeSandboxContents: true, now: now)
        let data = try PokimuseBackupCodec.encode(payload, exportedAt: now, appVersion: environment.appVersion)
        let directory = environment.snapshotsDirectory
        let base = "\(reason)-\(PokimuseBackupCodec.filenameDate(now))"
        let url = Self.uniqueURL(in: directory, base: base)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {
            throw PokimuseBackupError.snapshotFailed(error.localizedDescription)
        }
        return url
    }

    static func uniqueURL(in directory: URL, base: String, fileManager: FileManager = .default) -> URL {
        var candidate = directory.appendingPathComponent(base + ".json")
        var suffix = 2
        while fileManager.fileExists(atPath: candidate.path), suffix < 1000 {
            candidate = directory.appendingPathComponent("\(base)-\(suffix).json")
            suffix += 1
        }
        return candidate
    }

    // MARK: Restore

    /// Applies a whole, verified backup. Merge adds what is missing and keeps newer local data;
    /// replace first saves a local snapshot and then puts each section back to the backup's state.
    func restore(_ data: Data, mode: BackupRestoreMode, now: Date = Date()) throws -> PokimuseBackupRestoreReport {
        // Checks size, format, version and SHA-256. Throws before any store is touched.
        let file = try PokimuseBackupCodec.decode(data)
        let payload = file.payload
        var report = PokimuseBackupRestoreReport(mode: mode, summary: file.summary)

        if mode == .replace {
            do {
                report.snapshotFilename = try saveSnapshot(now: now).lastPathComponent
            } catch {
                throw PokimuseBackupError.snapshotFailed(Self.describe(error))
            }
        }

        // Memory first: it is the one section that can refuse a file, and it refuses before changing anything.
        if let memory = payload.memory, memory != .null {
            report.memoryMessage = try Self.wrap("Memory") { try environment.writeMemory(memory, mode) }
        } else {
            report.warnings.append("The backup has no memory section.")
        }
        if let goals = payload.museGoals, goals != .null {
            report.museGoalsRestored = try Self.wrap("Muse Goals") { try environment.writeMuseGoals(goals, mode) }
        }
        let sessionOutcome = try Self.wrap("Conversations") { try environment.writeSessions(payload.sessions, mode) }
        report.sessionsRestored = sessionOutcome.restored
        report.sessionsFailed = sessionOutcome.failed
        if sessionOutcome.failed > 0 {
            report.warnings.append("\(sessionOutcome.failed) conversation(s) in the backup could not be restored.")
        }
        if !payload.plugins.isEmpty {
            if let writePlugins = environment.writePlugins {
                let pluginOutcome = try Self.wrap("Plugins") { try writePlugins(payload.plugins, mode) }
                report.pluginsRestored = pluginOutcome.applied
                report.pluginsFailed = pluginOutcome.failed
                report.warnings.append(contentsOf: pluginOutcome.warnings)
                if pluginOutcome.failed > 0 {
                    report.warnings.append("\(pluginOutcome.failed) plugin(s) in the backup could not be restored.")
                }
            } else {
                report.warnings.append("The backup lists plugins, but no plugin writer is connected; the plugin list was left as it is.")
            }
        }
        report.settingsRestored = BackupSettingsPolicy.apply(payload.settings, to: environment.defaults, mode: mode)
        let sandbox = BackupSandbox.restore(entries: payload.sandbox, roots: environment.sandboxRoots, mode: mode)
        report.sandboxFilesWritten = sandbox.written
        report.sandboxFilesSkipped = sandbox.skipped
        report.warnings.append(contentsOf: sandbox.warnings)
        if !payload.sandbox.isEmpty, payload.sandbox.allSatisfy({ $0.contentBase64 == nil }) {
            report.warnings.append("The backup lists sandbox files without their contents, so no sandbox files were written.")
        }
        NotificationCenter.default.post(name: .pokimuseBackupDidRestore, object: nil)
        return report
    }

    private static func wrap<T>(_ section: String, _ body: () throws -> T) throws -> T {
        do {
            return try body()
        } catch let error as PokimuseBackupError {
            throw error
        } catch {
            throw PokimuseBackupError.invalidContents("\(section): \(describe(error))")
        }
    }

    private static func describe(_ error: Error) -> String {
        if let localized = error as? LocalizedError, let description = localized.errorDescription { return description }
        return String(describing: error)
    }
}
