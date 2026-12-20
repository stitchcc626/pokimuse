import SwiftUI
import UniformTypeIdentifiers

/// Backup & Restore (the toolbox entry). Exports a versioned, checksummed JSON backup through the
/// share sheet (AirDrop or Files), verifies a picked file before anything changes, and restores it
/// by merging or by replacing after a second confirmation and an automatic local snapshot.
/// A backup never includes Keychain items, API keys, passwords, tokens, relay identity, pairing or
/// signing material, logs or diagnostics.
@MainActor
struct PokimuseBackupView: View {
    private let service: PokiMuseBackupService
    @State private var summary: PokimuseBackupSummary?
    @State private var includeSandboxContents = false
    @State private var exportDocument: BackupJSONDocument?
    @State private var exportFilename = "pokimuse-backup"
    @State private var exporting = false
    @State private var importing = false
    @State private var pendingImport: PendingBackupImport?
    @State private var confirmReplace = false
    @State private var report: PokimuseBackupRestoreReport?
    @State private var banner: BackupBanner?
    @State private var busy = false
    @State private var didPrepare = false

    init(service: PokiMuseBackupService? = nil) {
        self.service = service ?? PokiMuseBackupService.live()
    }

    var body: some View {
        Form {
            Section {
                if let summary {
                    LabeledContent("Format version", value: "\(summary.schemaVersion)")
                    LabeledContent("App version", value: summary.appVersion.isEmpty ? "—" : summary.appVersion)
                    LabeledContent("Settings", value: "\(summary.settings)")
                    LabeledContent("Memory", value: "\(summary.memoryNotes) notes, \(summary.memorySkills) skills")
                    LabeledContent("Muse Goals", value: "\(summary.museGoals)")
                    LabeledContent("Conversations", value: "\(summary.sessions)")
                    LabeledContent("Plugins", value: "\(summary.plugins)")
                    LabeledContent("Sandbox files", value: "\(summary.sandboxFiles)")
                } else {
                    ProgressView()
                }
            } header: {
                Text("On This iPhone")
            } footer: {
                Text("A backup holds allowlisted app settings, Memory, Muse Goals, conversations, the installed plugin list and files from the sandbox folder. Keychain items, API keys, passwords, tokens, relay identity, pairing or signing material, logs and diagnostics are never included.")
            }

            Section {
                Toggle("Include sandbox file contents", isOn: $includeSandboxContents)
                    .accessibilityIdentifier("backup.includeSandboxContents")
                Text("Contents are carried for files up to 1 MB each and 8 MB in total. Without contents a backup lists file names, sizes and SHA-256 only; files over 64 MB are skipped, and hidden, log and credential-like names are never listed.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button {
                    exportBackup()
                } label: {
                    Label("Export Backup", systemImage: "square.and.arrow.up")
                }
                .disabled(busy || summary == nil)
                .accessibilityIdentifier("backup.export")
            } header: {
                Text("Export")
            } footer: {
                Text("The share sheet opens for AirDrop to another iPhone or saving to Files. The file is plain JSON with a version, export time and SHA-256 checksum.")
            }

            Section {
                Button {
                    importing = true
                } label: {
                    Label("Import Backup…", systemImage: "square.and.arrow.down")
                }
                .disabled(busy || exporting)
                .accessibilityIdentifier("backup.import")
            } header: {
                Text("Import")
            } footer: {
                Text("Pick a backup from Files or AirDrop. Its version, size and SHA-256 checksum are verified before anything changes; a damaged or unrelated file leaves this iPhone as it is.")
            }

            if let pending = pendingImport {
                Section {
                    LabeledContent("Exported", value: pending.summary.exportedAt)
                    LabeledContent("App version", value: pending.summary.appVersion.isEmpty ? "—" : pending.summary.appVersion)
                    LabeledContent("Settings", value: "\(pending.summary.settings)")
                    LabeledContent("Memory", value: "\(pending.summary.memoryNotes) notes, \(pending.summary.memorySkills) skills")
                    LabeledContent("Muse Goals", value: "\(pending.summary.museGoals)")
                    LabeledContent("Conversations", value: "\(pending.summary.sessions)")
                    LabeledContent("Plugins", value: "\(pending.summary.plugins)")
                    LabeledContent("Sandbox files", value: pending.summary.sandboxFilesWithContent > 0 ? "\(pending.summary.sandboxFiles) (\(pending.summary.sandboxFilesWithContent) with contents)" : "\(pending.summary.sandboxFiles) (no contents)")
                    Button {
                        apply(.merge)
                    } label: {
                        Label("Merge Into This iPhone", systemImage: "arrow.triangle.merge")
                    }
                    .disabled(busy)
                    .accessibilityIdentifier("backup.merge")
                    Button(role: .destructive) {
                        confirmReplace = true
                    } label: {
                        Label("Replace All Data…", systemImage: "arrow.counterclockwise")
                    }
                    .disabled(busy)
                    .accessibilityIdentifier("backup.replace")
                    Button("Cancel", role: .cancel) { pendingImport = nil }
                } header: {
                    Text("Ready to Restore: \(pending.filename)")
                } footer: {
                    Text("Merge keeps what is on this iPhone and adds what is missing; the newer copy of a conversation wins. Replace clears each backed-up section first, after saving an automatic local snapshot. Plugin sign-ins, API keys and other Keychain items are not part of a backup.")
                }
            }

            if let report {
                reportSection(report)
            }
        }
        .navigationTitle("Backup")
        .navigationBarTitleDisplayMode(.inline)
        .task { await refresh() }
        .fileExporter(isPresented: $exporting, document: exportDocument, contentType: .json, defaultFilename: exportFilename) { result in
            switch result {
            case .success:
                banner = BackupBanner(title: "Backup Exported", message: "The backup file is ready.")
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError {
                    banner = BackupBanner(title: "Export Failed", message: message(for: error))
                }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            switch result {
            case .success(let url):
                loadImport(url)
            case .failure(let error):
                banner = BackupBanner(title: "Import Failed", message: message(for: error))
            }
        }
        .confirmationDialog("Replace all data from this backup?", isPresented: $confirmReplace, titleVisibility: .visible) {
            Button("Replace and Restore", role: .destructive) { apply(.replace) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Settings, Memory, Muse Goals, conversations, installed plugins and sandbox files go back to the backup's state. A local snapshot of this iPhone is saved first. Keychain items and sign-ins are not part of it.")
        }
        .alert(banner?.title ?? "", isPresented: Binding(get: { banner != nil }, set: { if !$0 { banner = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(banner?.message ?? "")
        }
    }

    @ViewBuilder
    private func reportSection(_ report: PokimuseBackupRestoreReport) -> some View {
        Section {
            LabeledContent("Mode", value: report.mode == .replace ? "Replaced" : "Merged")
            if let snapshot = report.snapshotFilename {
                LabeledContent("Local snapshot", value: snapshot)
            }
            LabeledContent("Settings", value: "\(report.settingsRestored)")
            if let memory = report.memoryMessage, !memory.isEmpty {
                LabeledContent("Memory", value: memory)
            }
            LabeledContent("Muse Goals", value: "\(report.museGoalsRestored)")
            LabeledContent("Conversations", value: report.sessionsFailed > 0 ? "\(report.sessionsRestored) restored, \(report.sessionsFailed) failed" : "\(report.sessionsRestored) restored")
            LabeledContent("Plugins", value: report.pluginsFailed > 0 ? "\(report.pluginsRestored) restored, \(report.pluginsFailed) failed" : "\(report.pluginsRestored) restored")
            LabeledContent("Sandbox files", value: report.sandboxFilesSkipped > 0 ? "\(report.sandboxFilesWritten) written, \(report.sandboxFilesSkipped) kept" : "\(report.sandboxFilesWritten) written")
            ForEach(Array(report.warnings.enumerated()), id: \.offset) { _, warning in
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
        } header: {
            Text("Last Restore")
        } footer: {
            if let snapshot = report.snapshotFilename {
                Text("The automatic snapshot \(snapshot) stays in the app's Backups folder; pick it with Import Backup to go back.")
            }
        }
    }

    // MARK: Actions

    private func refresh() async {
        await prepareIfNeeded()
        summary = await service.currentSummaryInBackground()
    }

    private func prepareIfNeeded() async {
        guard !didPrepare else { return }
        await service.prepare()
        didPrepare = true
    }

    private func exportBackup() {
        guard !busy else { return }
        busy = true
        Task { @MainActor in
            await prepareIfNeeded()
            do {
                let output = try await service.exportInBackground(includeSandboxContents: includeSandboxContents)
                exportDocument = BackupJSONDocument(data: output.data)
                exportFilename = output.filename.replacingOccurrences(of: ".json", with: "")
                exporting = true
            } catch {
                banner = BackupBanner(title: "Export Failed", message: message(for: error))
            }
            busy = false
        }
    }

    private func loadImport(_ url: URL) {
        Task { @MainActor in
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                guard size <= PokimuseBackupCodec.maxFileBytes else {
                    throw PokimuseBackupError.tooLarge(bytes: size, limit: PokimuseBackupCodec.maxFileBytes)
                }
                // A picked backup can be tens of megabytes; reading and verifying it belongs off the main actor.
                let data = try await Task.detached(priority: .userInitiated) { try Data(contentsOf: url) }.value
                let inspected = try await service.inspectInBackground(data)
                pendingImport = PendingBackupImport(data: data, summary: inspected, filename: url.lastPathComponent)
                report = nil
            } catch {
                pendingImport = nil
                banner = BackupBanner(title: "Import Failed", message: message(for: error))
            }
        }
    }

    private func apply(_ mode: BackupRestoreMode) {
        guard let pending = pendingImport, !busy else { return }
        busy = true
        confirmReplace = false
        Task { @MainActor in
            await prepareIfNeeded()
            do {
                let outcome = try await service.restoreInBackground(pending.data, mode: mode)
                report = outcome
                pendingImport = nil
                summary = await service.currentSummaryInBackground()
                banner = BackupBanner(
                    title: mode == .replace ? "Data Replaced" : "Backup Merged",
                    message: resultMessage(outcome)
                )
            } catch {
                banner = BackupBanner(title: "Restore Failed", message: message(for: error))
            }
            busy = false
        }
    }

    private func resultMessage(_ outcome: PokimuseBackupRestoreReport) -> String {
        var parts = ["\(outcome.settingsRestored) settings", "\(outcome.museGoalsRestored) Muse Goals", "\(outcome.sessionsRestored) conversations", "\(outcome.sandboxFilesWritten) sandbox files"]
        if let memory = outcome.memoryMessage, !memory.isEmpty { parts.insert("Memory: \(memory)", at: 0) }
        if let snapshot = outcome.snapshotFilename { parts.append("Local snapshot: \(snapshot)") }
        return parts.joined(separator: "\n")
    }

    private func message(for error: Error) -> String {
        if let localized = error as? LocalizedError, let description = localized.errorDescription { return description }
        return error.localizedDescription
    }
}

/// The toolbox and details pages may use either spelling of the entry point.
typealias PokiMuseBackupView = PokimuseBackupView

/// The exported backup as a file document, handed to the system share sheet / Save to Files.
struct BackupJSONDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }

    var data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

@MainActor
private struct PendingBackupImport: Identifiable {
    let id = UUID()
    let data: Data
    let summary: PokimuseBackupSummary
    let filename: String
}

private struct BackupBanner: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}
