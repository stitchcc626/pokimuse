import Foundation
import PokiCore

/// Wires `PokiMuseBackupEnvironment` to the app's live stores. Every read and write goes through
/// the stores' own entry points (RoutineStore/SkillStore export and import, SessionStore all and
/// restore, MuseGoalStore, the sandbox file system's own root, PluginCenter's manifests). Nothing
/// here reads Keychain, SettingsVault, relays, pairing or signing files, logs, diagnostic bundles,
/// temporary files or downloads.
extension PokiMuseBackupService {
    static func live() -> PokiMuseBackupService {
        PokiMuseBackupService(environment: PokiMuseBackupLive.environment())
    }
}

@MainActor
enum PokiMuseBackupLive {
    /// The sandbox root the sandbox feature owns (SandboxFileSystem.defaultRootURL():
    /// Application Support/PokiMuse/Sandbox). Only this folder is listed or written; the rest of
    /// the container (pairing, signing, logs, downloads, temp files) is never walked.
    static let sandboxSupportFolder = "PokiMuse"
    static let sandboxFolderName = "Sandbox"
    static let sandboxRootName = "sandbox"

    static func appVersion() -> String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.0.0"
    }

    static func applicationSupportDirectory() -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
    }

    /// Safety snapshots live in Application Support/Poki/Backups, outside every sandbox folder, so
    /// a backup never lists them.
    static func snapshotsDirectory() -> URL {
        AppFiles.support.appendingPathComponent("Backups", isDirectory: true)
    }

    static func sandboxRoots() -> [BackupSandboxRoot] {
        let url = applicationSupportDirectory()
            .appendingPathComponent(sandboxSupportFolder, isDirectory: true)
            .appendingPathComponent(sandboxFolderName, isDirectory: true)
        guard let root = BackupSandboxRoot(name: sandboxRootName, url: url) else { return [] }
        return [root]
    }

    static func environment() -> PokiMuseBackupEnvironment {
        var environment = PokiMuseBackupEnvironment()
        environment.appVersion = appVersion()
        environment.defaults = .standard
        environment.readMemory = { try memoryValue(from: RoutineStore.shared) }
        environment.writeMemory = { value, mode in try restoreMemoryValue(value, into: RoutineStore.shared, mode: mode) }
        environment.readMuseGoals = { try museGoalValue(MuseGoalStore.all()) }
        environment.writeMuseGoals = { value, mode in try restoreMuseGoals(value, mode: mode) }
        environment.readSessions = { sessionValues(from: SessionStore.shared) }
        environment.writeSessions = { values, mode in try restoreSessionValues(values, into: SessionStore.shared, mode: mode) }
        environment.readPlugins = { pluginEntries() }
        environment.writePlugins = { entries, mode in restorePluginEntries(entries, mode: mode) }
        environment.sandboxRoots = sandboxRoots()
        environment.snapshotsDirectory = snapshotsDirectory()
        environment.prepare = { await SessionStore.shared.waitUntilLoaded() }
        return environment
    }

    // MARK: Memory (RoutineStore is SkillStore)

    static func memoryValue(from store: RoutineStore) throws -> BackupValue {
        let data = try store.exportData(includeExtras: false)
        do {
            return try JSONDecoder().decode(BackupValue.self, from: data)
        } catch {
            throw PokimuseBackupError.invalidContents("memory: \(error.localizedDescription)")
        }
    }

    /// Replace validates the memory on a scratch store first, so an unreadable backup never clears
    /// the owner's memory, and keeps a copy of the current memory so a failed write after the clear
    /// puts it back. Merge lets SkillStore's own import keep newer local copies.
    @discardableResult
    static func restoreMemoryValue(_ value: BackupValue, into store: RoutineStore, mode: BackupRestoreMode) throws -> String {
        let data: Data
        do {
            data = try JSONEncoder().encode(value)
        } catch {
            throw PokimuseBackupError.invalidContents("memory: \(error.localizedDescription)")
        }
        let scratch = RoutineStore(url: nil)
        let message: String
        do {
            message = try scratch.importData(data, by: "restore")
        } catch {
            throw PokimuseBackupError.invalidContents("memory: \(error)")
        }
        guard mode == .replace else {
            do { return try store.importData(data, by: "import") }
            catch { throw PokimuseBackupError.invalidContents("memory: \(error)") }
        }
        // The scratch import already proved the file is readable, so the only way the real import
        // fails after the clear is a write problem; the old memory is kept to undo the clear.
        let previous = try? store.exportData(includeExtras: false)
        store.clearAll()
        do { _ = try store.importData(data, by: "restore") }
        catch {
            if let previous {
                store.clearAll()
                _ = try? store.importData(previous, by: "restore")
            }
            throw PokimuseBackupError.invalidContents("memory: \(error)")
        }
        return message
    }

    // MARK: Muse Goals

    static func museGoalValue(_ goals: [MuseGoal]) throws -> BackupValue {
        let data = try JSONEncoder().encode(goals)
        return try JSONDecoder().decode(BackupValue.self, from: data)
    }

    static func museGoals(from value: BackupValue) throws -> [MuseGoal] {
        let data = try JSONEncoder().encode(value)
        do { return try JSONDecoder().decode([MuseGoal].self, from: data) }
        catch { throw PokimuseBackupError.invalidContents("Muse Goals: \(error.localizedDescription)") }
    }

    /// Merge adds goals whose id is not on the phone and leaves existing goals alone; replace saves
    /// exactly the backup's list.
    @discardableResult
    static func restoreMuseGoals(_ value: BackupValue, mode: BackupRestoreMode) throws -> Int {
        let incoming = try museGoals(from: value)
        let existing = MuseGoalStore.all()
        if mode == .merge {
            let ids = Set(existing.map(\.id))
            let added = incoming.filter { !ids.contains($0.id) }
            guard !added.isEmpty else { return 0 }
            MuseGoalStore.save(existing + added)
            return added.count
        }
        MuseGoalStore.save(incoming)
        return incoming.count
    }

    // MARK: Conversations

    static func sessionValues(from store: SessionStore) -> [BackupValue] {
        store.all().compactMap { try? JSONDecoder().decode(BackupValue.self, from: $0) }
    }

    /// Replace checks every incoming conversation before touching the current list, and removes
    /// the conversations the backup does not have only once every one it does have is in, so a
    /// failure halfway never leaves a half-deleted list. Merge keeps SessionStore's own rule: the
    /// newer copy of a conversation wins.
    @discardableResult
    static func restoreSessionValues(_ values: [BackupValue], into store: SessionStore, mode: BackupRestoreMode) throws -> BackupSessionRestoreOutcome {
        var outcome = BackupSessionRestoreOutcome()
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var decoded: [(data: Data, session: SavedSession)] = []
        for value in values {
            do {
                let data = try JSONEncoder().encode(value)
                decoded.append((data, try decoder.decode(SavedSession.self, from: data)))
            } catch {
                outcome.failed += 1
            }
        }
        if mode == .replace, outcome.failed > 0 {
            throw PokimuseBackupError.invalidContents("\(outcome.failed) conversation(s) in the backup are unreadable; the current conversations were kept")
        }
        let backupIDs = Set(decoded.map(\.session.id))
        for item in decoded {
            do {
                try store.restore(item.data)
                outcome.restored += 1
            } catch {
                outcome.failed += 1
            }
        }
        if mode == .replace, outcome.failed == 0 {
            for id in store.sessions.map(\.id) where !backupIDs.contains(id) { store.delete(id) }
        }
        return outcome
    }

    // MARK: Plugins (Poki/Plugins: PluginCenter)

    /// The installed plugin manifest. Only manifest fields are carried; the manifest JSON is kept so
    /// PluginCenter can read the plugin back on restore. No Keychain item, token or sign-in is read.
    static func pluginEntries(from center: PluginCenter = .shared) -> [BackupPluginEntry] {
        center.reload()
        return center.plugins.map { manifest in
            BackupPluginEntry(
                id: manifest.id,
                name: manifest.name,
                version: manifest.version,
                enabled: manifest.enabled,
                skills: manifest.skills,
                manifestBase64: (try? JSONEncoder().encode(manifest))?.base64EncodedString()
            )
        }
    }

    /// Merge adds plugins that are not installed and leaves installed ones alone. Replace also puts
    /// installed plugins back to the backup's manifest and enabled state. Plugins not in the backup
    /// are never deleted; a plugin that fails to import is counted and reported without stopping the
    /// rest of the restore.
    @discardableResult
    static func restorePluginEntries(_ entries: [BackupPluginEntry], mode: BackupRestoreMode) -> BackupPluginRestoreOutcome {
        let center = PluginCenter.shared
        center.reload()
        var outcome = BackupPluginRestoreOutcome()
        for entry in entries {
            let installed = center.plugins.contains { $0.id == entry.id }
            if mode == .merge, installed { continue }
            // The same ID rules PluginCenter validates: no path separators, no traversal, no odd characters.
            guard BackupPluginEntry.isValidID(entry.id) else {
                outcome.failed += 1
                outcome.warnings.append("Skipped a plugin with an unsafe id: \(entry.id)")
                continue
            }
            guard let base64 = entry.manifestBase64, let data = Data(base64Encoded: base64) else {
                outcome.failed += 1
                outcome.warnings.append("Plugin \(entry.id) has no manifest in the backup.")
                continue
            }
            do {
                _ = try center.importData(data, fileName: entry.id + ".json")
                try center.setEnabled(entry.enabled, for: entry.id)
                outcome.applied += 1
            } catch {
                outcome.failed += 1
                outcome.warnings.append("Plugin \(entry.id) could not be restored: \(error.localizedDescription)")
            }
        }
        return outcome
    }
}
