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
/// current data and stops if that snapshot cannot be saved. A restore that fails halfway puts the
/// sections it already wrote back from a checkpoint taken before it started.
///
/// The `...InBackground` entry points are the screen's: file walking, hashing, JSON encoding and
/// file reads run off the main actor. Reading and writing the app's stores stays on it, because
/// they belong to it. The plain entry points stay for callers that are already synchronous.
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

    /// The sections that live in the app's stores. Read on the main actor; they belong to it.
    private func storedPayload() throws -> PokimuseBackupPayload {
        var payload = PokimuseBackupPayload()
        payload.settings = BackupSettingsPolicy.export(from: environment.defaults)
        payload.memory = try environment.readMemory()
        payload.museGoals = try environment.readMuseGoals()
        payload.sessions = environment.readSessions()
        payload.plugins = environment.readPlugins()
        return payload
    }

    nonisolated private static func scanSandbox(roots: [BackupSandboxRoot], includeContents: Bool) -> [BackupSandboxEntry] {
        var sandbox: [BackupSandboxEntry] = []
        for root in roots { sandbox.append(contentsOf: BackupSandbox.scan(root: root, includeContents: includeContents)) }
        return sandbox.sorted { $0.path < $1.path }
    }

    func makePayload(includeSandboxContents: Bool, now: Date = Date()) throws -> PokimuseBackupPayload {
        var payload = try storedPayload()
        payload.sandbox = Self.scanSandbox(roots: environment.sandboxRoots, includeContents: includeSandboxContents)
        return payload
    }

    /// The screen's path: the sandbox scan (walking, sizing, hashing) runs off the main actor.
    func makePayloadInBackground(includeSandboxContents: Bool, now: Date = Date()) async throws -> PokimuseBackupPayload {
        var payload = try storedPayload()
        let roots = environment.sandboxRoots
        payload.sandbox = await Task.detached(priority: .userInitiated) {
            Self.scanSandbox(roots: roots, includeContents: includeSandboxContents)
        }.value
        return payload
    }

    /// What a backup made right now would contain, for the screen's summary.
    func currentSummary(now: Date = Date()) -> PokimuseBackupSummary {
        let payload = (try? makePayload(includeSandboxContents: false, now: now)) ?? PokimuseBackupPayload()
        return payload.summary(schemaVersion: PokimuseBackupCodec.currentVersion, exportedAt: PokimuseBackupCodec.iso8601(now), appVersion: environment.appVersion)
    }

    func currentSummaryInBackground(now: Date = Date()) async -> PokimuseBackupSummary {
        let payload = (try? await makePayloadInBackground(includeSandboxContents: false, now: now)) ?? PokimuseBackupPayload()
        return payload.summary(schemaVersion: PokimuseBackupCodec.currentVersion, exportedAt: PokimuseBackupCodec.iso8601(now), appVersion: environment.appVersion)
    }

    func export(includeSandboxContents: Bool, now: Date = Date()) throws -> PokimuseBackupExport {
        let payload = try makePayload(includeSandboxContents: includeSandboxContents, now: now)
        let data = try PokimuseBackupCodec.encode(payload, exportedAt: now, appVersion: environment.appVersion)
        return Self.result(payload: payload, data: data, now: now, appVersion: environment.appVersion)
    }

    /// JSON encoding and the SHA-256 over it run off the main actor.
    func exportInBackground(includeSandboxContents: Bool, now: Date = Date()) async throws -> PokimuseBackupExport {
        let payload = try await makePayloadInBackground(includeSandboxContents: includeSandboxContents, now: now)
        let appVersion = environment.appVersion
        let data = try await Task.detached(priority: .userInitiated) {
            try PokimuseBackupCodec.encode(payload, exportedAt: now, appVersion: appVersion)
        }.value
        return Self.result(payload: payload, data: data, now: now, appVersion: appVersion)
    }

    nonisolated private static func result(payload: PokimuseBackupPayload, data: Data, now: Date, appVersion: String) -> PokimuseBackupExport {
        PokimuseBackupExport(
            data: data,
            filename: "pokimuse-backup-\(PokimuseBackupCodec.filenameDate(now)).json",
            summary: payload.summary(schemaVersion: PokimuseBackupCodec.currentVersion, exportedAt: PokimuseBackupCodec.iso8601(now), appVersion: appVersion)
        )
    }

    /// Verifies a picked file and describes it, without touching any data.
    func inspect(_ data: Data) throws -> PokimuseBackupSummary {
        try PokimuseBackupCodec.decode(data).summary
    }

    func inspectInBackground(_ data: Data) async throws -> PokimuseBackupSummary {
        try await Task.detached(priority: .userInitiated) { try PokimuseBackupCodec.decode(data).summary }.value
    }

    // MARK: Snapshots

    /// Writes a complete backup of the current data (sandbox contents included) into the snapshots
    /// directory and returns its URL. Used before a replace and available on its own.
    @discardableResult
    func saveSnapshot(now: Date = Date(), reason: String = "pre-restore") throws -> URL {
        let payload = try makePayload(includeSandboxContents: true, now: now)
        return try Self.persistSnapshot(payload, now: now, reason: reason, directory: environment.snapshotsDirectory, appVersion: environment.appVersion)
    }

    /// The snapshot and the payload it was made from, so the restore checkpoint costs no second read.
    private func makeSnapshotInBackground(now: Date, reason: String) async throws -> (url: URL, payload: PokimuseBackupPayload) {
        let payload = try await makePayloadInBackground(includeSandboxContents: true, now: now)
        let appVersion = environment.appVersion
        let data = try await Task.detached(priority: .userInitiated) {
            try PokimuseBackupCodec.encode(payload, exportedAt: now, appVersion: appVersion)
        }.value
        let directory = environment.snapshotsDirectory
        let url = try await Task.detached(priority: .userInitiated) {
            try Self.writeSnapshot(data, directory: directory, now: now, reason: reason)
        }.value
        return (url, payload)
    }

    nonisolated private static func persistSnapshot(_ payload: PokimuseBackupPayload, now: Date, reason: String, directory: URL, appVersion: String) throws -> URL {
        let data = try PokimuseBackupCodec.encode(payload, exportedAt: now, appVersion: appVersion)
        return try writeSnapshot(data, directory: directory, now: now, reason: reason)
    }

    nonisolated private static func writeSnapshot(_ data: Data, directory: URL, now: Date, reason: String) throws -> URL {
        let base = "\(reason)-\(PokimuseBackupCodec.filenameDate(now))"
        let url = uniqueURL(in: directory, base: base)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {
            throw PokimuseBackupError.snapshotFailed(error.localizedDescription)
        }
        return url
    }

    nonisolated static func uniqueURL(in directory: URL, base: String, fileManager: FileManager = .default) -> URL {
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
        let file = try PokimuseBackupCodec.decode(data)
        let snapshot = try snapshotBeforeRestore(mode: mode, now: now)
        return try apply(file, mode: mode, now: now, snapshot: snapshot)
    }

    /// The screen's path: verifying and decoding the file (JSON + SHA-256) runs off the main actor.
    func restoreInBackground(_ data: Data, mode: BackupRestoreMode, now: Date = Date()) async throws -> PokimuseBackupRestoreReport {
        let file = try await Task.detached(priority: .userInitiated) { try PokimuseBackupCodec.decode(data) }.value
        let snapshot = try await snapshotBeforeRestoreInBackground(mode: mode, now: now)
        return try apply(file, mode: mode, now: now, snapshot: snapshot)
    }

    /// Replace keeps its automatic local snapshot (and stops without one). Merge never deletes
    /// anything, so it is undone from the in-memory checkpoint instead of a file on disk.
    private func snapshotBeforeRestore(mode: BackupRestoreMode, now: Date) throws -> (filename: String, payload: PokimuseBackupPayload)? {
        guard mode == .replace else { return nil }
        do {
            let payload = try makePayload(includeSandboxContents: true, now: now)
            let url = try Self.persistSnapshot(payload, now: now, reason: "pre-restore", directory: environment.snapshotsDirectory, appVersion: environment.appVersion)
            return (url.lastPathComponent, payload)
        } catch {
            throw PokimuseBackupError.snapshotFailed(Self.describe(error))
        }
    }

    private func snapshotBeforeRestoreInBackground(mode: BackupRestoreMode, now: Date) async throws -> (filename: String, payload: PokimuseBackupPayload)? {
        guard mode == .replace else { return nil }
        do {
            let snapshot = try await makeSnapshotInBackground(now: now, reason: "pre-restore")
            return (snapshot.url.lastPathComponent, snapshot.payload)
        } catch {
            throw PokimuseBackupError.snapshotFailed(Self.describe(error))
        }
    }

    private enum RestoreSection: String {
        case memory, museGoals, sessions, plugins, settings
    }

    /// What the phone held before a restore started, so a failed section can be undone.
    private struct RestoreCheckpoint {
        var memory: BackupValue?
        var museGoals: BackupValue?
        var sessions: [BackupValue]
        var plugins: [BackupPluginEntry]
        var settings: [String: BackupValue]

        init(payload: PokimuseBackupPayload) {
            memory = payload.memory
            museGoals = payload.museGoals
            sessions = payload.sessions
            plugins = payload.plugins
            settings = payload.settings
        }
    }

    private func checkpoint() -> RestoreCheckpoint {
        RestoreCheckpoint(payload: PokimuseBackupPayload(
            settings: BackupSettingsPolicy.export(from: environment.defaults),
            memory: try? environment.readMemory(),
            museGoals: try? environment.readMuseGoals(),
            sessions: environment.readSessions(),
            plugins: environment.readPlugins()
        ))
    }

    private func apply(_ file: PokimuseBackupFile, mode: BackupRestoreMode, now: Date, snapshot: (filename: String, payload: PokimuseBackupPayload)?) throws -> PokimuseBackupRestoreReport {
        let payload = file.payload
        var report = PokimuseBackupRestoreReport(mode: mode, summary: file.summary)
        report.snapshotFilename = snapshot?.filename
        // Every written section can be put back to this, so a failure halfway leaves the phone as it was.
        let before = snapshot.map { RestoreCheckpoint(payload: $0.payload) } ?? checkpoint()
        var done: [RestoreSection] = []
        do {
            // Memory first: it is the one section that can refuse a file, and it refuses before changing anything.
            if let memory = payload.memory, memory != .null {
                done.append(.memory)
                report.memoryMessage = try Self.wrap("Memory") { try environment.writeMemory(memory, mode) }
            } else {
                report.warnings.append("The backup has no memory section.")
            }
            if let goals = payload.museGoals, goals != .null {
                done.append(.museGoals)
                report.museGoalsRestored = try Self.wrap("Muse Goals") { try environment.writeMuseGoals(goals, mode) }
            }
            done.append(.sessions)
            let sessionOutcome = try Self.wrap("Conversations") { try environment.writeSessions(payload.sessions, mode) }
            report.sessionsRestored = sessionOutcome.restored
            report.sessionsFailed = sessionOutcome.failed
            if sessionOutcome.failed > 0 {
                report.warnings.append("\(sessionOutcome.failed) conversation(s) in the backup could not be restored.")
            }
            if !payload.plugins.isEmpty {
                if let writePlugins = environment.writePlugins {
                    done.append(.plugins)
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
            done.append(.settings)
            report.settingsRestored = BackupSettingsPolicy.apply(payload.settings, to: environment.defaults, mode: mode)
            let sandbox = BackupSandbox.restore(entries: payload.sandbox, roots: environment.sandboxRoots, mode: mode)
            report.sandboxFilesWritten = sandbox.written
            report.sandboxFilesSkipped = sandbox.skipped
            report.warnings.append(contentsOf: sandbox.warnings)
            if !payload.sandbox.isEmpty, payload.sandbox.allSatisfy({ $0.contentBase64 == nil }) {
                report.warnings.append("The backup lists sandbox files without their contents, so no sandbox files were written.")
            }
        } catch {
            throw Self.restoreFailure(error, snapshot: report.snapshotFilename, rollback: rollBack(done, to: before))
        }
        NotificationCenter.default.post(name: .pokimuseBackupDidRestore, object: nil)
        return report
    }

    /// Undoes the sections a failed restore had already started, newest first. Returns the sections
    /// that could not be put back (their names and why), for the error message.
    private func rollBack(_ sections: [RestoreSection], to checkpoint: RestoreCheckpoint) -> [String] {
        var failures: [String] = []
        for section in sections.reversed() {
            do {
                switch section {
                case .memory:
                    if let memory = checkpoint.memory { _ = try environment.writeMemory(memory, .replace) }
                case .museGoals:
                    if let goals = checkpoint.museGoals { _ = try environment.writeMuseGoals(goals, .replace) }
                case .sessions:
                    _ = try environment.writeSessions(checkpoint.sessions, .replace)
                case .plugins:
                    if let writePlugins = environment.writePlugins { _ = try writePlugins(checkpoint.plugins, .replace) }
                case .settings:
                    BackupSettingsPolicy.apply(checkpoint.settings, to: environment.defaults, mode: .replace)
                }
            } catch {
                failures.append("\(section.rawValue): \(Self.detail(of: error))")
            }
        }
        return failures
    }

    private static func restoreFailure(_ error: Error, snapshot: String?, rollback: [String]) -> PokimuseBackupError {
        var detail = detail(of: error)
        if let snapshot { detail += " A local snapshot from before this restore is saved as \(snapshot)." }
        if !rollback.isEmpty { detail += " Some sections could not be put back: \(rollback.joined(separator: "; "))." }
        return .invalidContents(detail)
    }

    /// The text of a backup error without its "The backup could not be read:" prefix, so messages
    /// that wrap another one do not repeat it.
    private static func detail(of error: Error) -> String {
        if let backup = error as? PokimuseBackupError, case .invalidContents(let text) = backup { return text }
        return describe(error)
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