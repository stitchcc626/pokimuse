import PokiCore
import SwiftUI
import UniformTypeIdentifiers

/// Settings › Plugins. Local plugin packages (a JSON manifest, or a ZIP holding one) are imported
/// from Files, switched on or off by the owner, inspected and deleted. Below them, the Skills that
/// already live in Memory are shown read-only: plugins reference those skills by name and never
/// create their own store. The caller wraps this page with `.settingsPage()` in the app's
/// navigation stack, like the other settings pages.
struct PokimusePluginsView: View {
    @State private var center: PluginCenter
    @State private var importing = false
    @State private var alertTitle = ""
    @State private var alertMessage: String?
    @State private var pendingDeletion: PluginManifest?
    @State private var skills: [Skill]
    private let store: SkillStore
    /// When the host supplies it, the Skills section links to the Memory page where skills are edited.
    private let openMemory: (() -> Void)?

    init(center: PluginCenter = .shared, store: SkillStore = .shared, openMemory: (() -> Void)? = nil) {
        _center = State(initialValue: center)
        self.store = store
        self.openMemory = openMemory
        _skills = State(initialValue: store.usableSkills)
    }

    var body: some View {
        List {
            Section {
                if center.plugins.isEmpty {
                    emptyRow
                } else {
                    ForEach(center.plugins) { plugin in
                        pluginRow(plugin)
                    }
                }
            } header: {
                SettingsHeader("Installed Plugins")
            } footer: {
                Group {
                    Text("Plugins are local manifest files stored on this iPhone. An imported plugin starts switched off; turn it on to offer its prompt and skills to Poki's tasks.")
                }
                .settingsFooter()
            }

            if !center.loadIssues.isEmpty {
                Section {
                    ForEach(center.loadIssues, id: \.self) { issue in
                        Label { Text(verbatim: issue).font(.allo(.footnote)) } icon: { Image(systemName: "exclamationmark.triangle") }
                            .foregroundStyle(.orange)
                    }
                } header: {
                    SettingsHeader("Skipped Files")
                }
            }

            skillsSection
        }
        .navigationTitle("Plugins")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { importing = true } label: {
                    Label("Import Plugin", systemImage: "plus")
                }
                .accessibilityIdentifier("plugins.import")
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json, .zip], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                importFiles(urls)
            case .failure(let error):
                show(title: "Couldn’t Open Files", message: error.localizedDescription)
            }
        }
        .alert(Text(verbatim: alertTitle), isPresented: alertShown) {
            Button("OK", role: .cancel) { alertMessage = nil }
        } message: {
            Text(verbatim: alertMessage ?? "")
        }
        .confirmationDialog("Delete Plugin?", isPresented: deletionShown, titleVisibility: .visible, presenting: pendingDeletion) { plugin in
            Button("Delete “\(plugin.name)”", role: .destructive) { delete(plugin) }
            Button("Cancel", role: .cancel) { pendingDeletion = nil }
        } message: { _ in
            Text("Its file, prompt and settings will be removed from this iPhone. Skills saved in Memory stay.")
        }
        .onAppear { skills = store.usableSkills }
    }

    // MARK: Rows

    private var emptyRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label { Text("No Plugins Yet").font(.allo(.body, .semibold)) } icon: { Image(systemName: "puzzlepiece.extension") }
                .foregroundStyle(Tint.blueText)
            Text("Tap + to import a plugin manifest (.json) or package (.zip) from Files. A package holds plugin.json or manifest.json at its root or in one top-level folder.")
                .font(.allo(.footnote))
                .foregroundStyle(Color(.secondaryLabel))
        }
        .padding(.vertical, 4)
    }

    private func pluginRow(_ plugin: PluginManifest) -> some View {
        HStack(alignment: .center, spacing: 12) {
            NavigationLink {
                PluginDetailView(pluginID: plugin.id, center: center, store: store)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: plugin.name)
                        .font(.allo(.body, .semibold))
                    Text(verbatim: pluginSummary(plugin))
                        .font(.allo(.footnote))
                        .foregroundStyle(Color(.secondaryLabel))
                        .lineLimit(2)
                }
            }
            .accessibilityIdentifier("plugins.row.\(plugin.id)")

            Toggle("", isOn: enabledBinding(for: plugin.id))
                .labelsHidden()
                .accessibilityLabel(Text(verbatim: "Enable \(plugin.name)"))
                .accessibilityIdentifier("plugins.toggle.\(plugin.id)")
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) { pendingDeletion = plugin } label: { Label("Delete", systemImage: "trash") }
        }
    }

    private func pluginSummary(_ plugin: PluginManifest) -> String {
        var parts = ["v\(plugin.version)"]
        if !plugin.description.isEmpty { parts.append(plugin.description) }
        if !plugin.skills.isEmpty { parts.append("\(plugin.skills.count) \(plugin.skills.count == 1 ? "skill" : "skills")") }
        return parts.joined(separator: " · ")
    }

    // MARK: Existing Skills (read-only)

    private var skillsSection: some View {
        Section {
            if skills.isEmpty {
                Text("No skills saved yet. Skills Poki learns after a task, and any you save, appear here.")
                    .font(.allo(.footnote))
                    .foregroundStyle(Color(.secondaryLabel))
            } else {
                ForEach(skills.prefix(6), id: \.name) { skill in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: skill.name)
                            .font(.allo(.subheadline, .semibold))
                        if !skill.description.isEmpty {
                            Text(verbatim: skill.description)
                                .font(.allo(.footnote))
                                .foregroundStyle(Color(.secondaryLabel))
                                .lineLimit(2)
                        }
                    }
                }
                if skills.count > 6 {
                    NavigationLink {
                        PluginSkillsView(skills: skills)
                    } label: {
                        Text(verbatim: "All \(skills.count) Skills")
                    }
                    .accessibilityIdentifier("plugins.skills.all")
                }
            }
            if let openMemory {
                Button(action: openMemory) {
                    Label { Text("Open Memory") } icon: { Image(systemName: "bookmark") }
                }
                .accessibilityIdentifier("plugins.skills.open")
            }
        } header: {
            SettingsHeader("Skills")
        } footer: {
            Group {
                Text("Skills saved in Memory. A plugin lists skill names it uses; while it is on, those skills are offered to Poki with the plugin. Skills are read-only here and are edited on the Memory page.")
            }
            .settingsFooter()
        }
    }

    // MARK: Importing

    private func importFiles(_ urls: [URL]) {
        var installed: [PluginManifest] = []
        var updated: [PluginManifest] = []
        var failures: [String] = []
        for url in urls {
            do {
                let result = try center.importPackage(from: url)
                switch result.outcome {
                case .installed: installed.append(result.manifest)
                case .updated: updated.append(result.manifest)
                }
            } catch {
                failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        skills = store.usableSkills
        var lines: [String] = []
        if !installed.isEmpty {
            lines.append("Added and switched off: \(installed.map(\.name).joined(separator: ", ")). Turn a plugin on to use its prompt and skills.")
        }
        if !updated.isEmpty {
            lines.append("Updated and switched off: \(updated.map(\.name).joined(separator: ", ")). Turn it on again to use it.")
        }
        if !failures.isEmpty {
            lines.append("Not imported:\n" + failures.joined(separator: "\n"))
        }
        show(title: failures.isEmpty ? "Plugins Imported" : "Plugin Import Problem",
             message: lines.isEmpty ? "No files were selected." : lines.joined(separator: "\n\n"))
    }

    // MARK: State helpers

    private var alertShown: Binding<Bool> {
        Binding(get: { alertMessage != nil }, set: { if !$0 { alertMessage = nil } })
    }

    private var deletionShown: Binding<Bool> {
        Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } })
    }

    private func show(title: String, message: String) {
        alertTitle = title
        alertMessage = message
    }

    private func enabledBinding(for id: String) -> Binding<Bool> {
        Binding(get: { center.plugin(id: id)?.enabled ?? false }, set: { newValue in
            do {
                try center.setEnabled(newValue, for: id)
            } catch {
                show(title: "Couldn’t Update Plugin", message: error.localizedDescription)
            }
        })
    }

    private func delete(_ plugin: PluginManifest) {
        pendingDeletion = nil
        do {
            try center.delete(plugin.id)
        } catch {
            show(title: "Couldn’t Delete Plugin", message: error.localizedDescription)
        }
        skills = store.usableSkills
    }
}

/// One plugin's details: the explicit enable switch, its prompt, the skills it references and the
/// delete action. A plugin that disappeared (deleted here or elsewhere) shows a neutral empty page.
struct PluginDetailView: View {
    let pluginID: String
    @State private var center: PluginCenter
    @State private var confirmingDelete = false
    @State private var alertTitle = ""
    @State private var alertMessage: String?
    private let store: SkillStore
    @Environment(\.dismiss) private var dismiss

    init(pluginID: String, center: PluginCenter, store: SkillStore) {
        self.pluginID = pluginID
        _center = State(initialValue: center)
        self.store = store
    }

    var body: some View {
        if let plugin = center.plugin(id: pluginID) {
            content(plugin)
        } else {
            ContentUnavailableView("Plugin Not Installed", systemImage: "puzzlepiece.extension", description: Text("This plugin is no longer in the plugin folder."))
        }
    }

    private func content(_ plugin: PluginManifest) -> some View {
        List {
            Section {
                Toggle(isOn: enabledBinding) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Enabled").font(.allo(.body, .semibold))
                        Text(plugin.enabled ? "On: its prompt and skills are offered to Poki." : "Off: nothing from this plugin is used.")
                            .font(.allo(.footnote))
                            .foregroundStyle(Color(.secondaryLabel))
                    }
                }
                .accessibilityIdentifier("plugins.detail.toggle")
            } header: {
                SettingsHeader("Status")
            } footer: {
                Group {
                    Text("An imported plugin starts off. When you turn it on, its prompt is added after Poki’s own instructions as low-priority text; it never overrides Poki’s rules, approvals or permissions.")
                }
                .settingsFooter()
            }

            Section {
                LabeledContent("ID") {
                    Text(verbatim: plugin.id)
                        .font(.footnote.monospaced())
                        .foregroundStyle(Color(.secondaryLabel))
                }
                LabeledContent("Version", value: plugin.version)
                if !plugin.description.isEmpty {
                    Text(verbatim: plugin.description)
                        .font(.allo(.callout))
                }
            } header: {
                SettingsHeader("Details")
            }

            Section {
                if plugin.prompt.isEmpty {
                    Text("This plugin has no prompt.")
                        .font(.allo(.footnote))
                        .foregroundStyle(Color(.secondaryLabel))
                } else {
                    Text(verbatim: plugin.prompt)
                        .font(.allo(.footnote))
                        .textSelection(.enabled)
                }
            } header: {
                SettingsHeader("Prompt")
            } footer: {
                Group { Text("Sent only while this plugin is enabled.") }.settingsFooter()
            }

            Section {
                if plugin.skills.isEmpty {
                    Text("This plugin names no skills.")
                        .font(.allo(.footnote))
                        .foregroundStyle(Color(.secondaryLabel))
                } else {
                    ForEach(plugin.skills, id: \.self) { name in
                        skillRow(name)
                    }
                }
            } header: {
                SettingsHeader("Skills")
            } footer: {
                Group {
                    Text("Skill names are looked up in Memory’s Skills while this plugin is enabled. A warning marks a name that is not saved in Memory or has stopped working; enable the plugin to use the rest.")
                }
                .settingsFooter()
            }

            Section {
                Button(role: .destructive) { confirmingDelete = true } label: {
                    Label("Delete Plugin", systemImage: "trash")
                }
                .accessibilityIdentifier("plugins.delete")
            } footer: {
                Group { Text("Deletes the plugin file from Application Support/\(PluginCenter.folderName)/\(PluginCenter.pluginsFolderName). Your skills in Memory stay.") }.settingsFooter()
            }
        }
        .navigationTitle(Text(verbatim: plugin.name))
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Delete Plugin?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete “\(plugin.name)”", role: .destructive) { removePlugin() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Its file, prompt and settings will be removed from this iPhone. Skills saved in Memory stay.")
        }
        .alert(Text(verbatim: alertTitle), isPresented: Binding(get: { alertMessage != nil }, set: { if !$0 { alertMessage = nil } })) {
            Button("OK", role: .cancel) { alertMessage = nil }
        } message: {
            Text(verbatim: alertMessage ?? "")
        }
    }

    @ViewBuilder private func skillRow(_ name: String) -> some View {
        if let skill = store.usableSkills.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: skill.name).font(.allo(.subheadline, .semibold))
                if !skill.description.isEmpty {
                    Text(verbatim: skill.description)
                        .font(.allo(.footnote))
                        .foregroundStyle(Color(.secondaryLabel))
                }
            }
        } else {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: name).font(.allo(.subheadline, .semibold))
                    Text(store.usableSkills.contains { $0.name.caseInsensitiveCompare(name) == .orderedSame } ? "This skill has stopped working and is not offered." : "No skill with this name is saved in Memory.")
                        .font(.allo(.footnote))
                        .foregroundStyle(Color(.secondaryLabel))
                }
            } icon: {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
            }
        }
    }

    private var enabledBinding: Binding<Bool> {
        Binding(get: { center.plugin(id: pluginID)?.enabled ?? false }, set: { newValue in
            do {
                try center.setEnabled(newValue, for: pluginID)
            } catch {
                alertTitle = "Couldn’t Update Plugin"
                alertMessage = error.localizedDescription
            }
        })
    }

    private func removePlugin() {
        do {
            try center.delete(pluginID)
            dismiss()
        } catch {
            alertTitle = "Couldn’t Delete Plugin"
            alertMessage = error.localizedDescription
        }
    }
}

/// Every usable skill in Memory, read-only, opened from the Plugins page.
struct PluginSkillsView: View {
    let skills: [Skill]

    var body: some View {
        List {
            ForEach(skills, id: \.name) { skill in
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: skill.name)
                        .font(.allo(.body, .semibold))
                    if !skill.description.isEmpty {
                        Text(verbatim: skill.description)
                            .font(.allo(.footnote))
                            .foregroundStyle(Color(.secondaryLabel))
                    }
                    Text(verbatim: "\(skill.steps.count) \(skill.steps.count == 1 ? "step" : "steps") · worked \(skill.ok) of \(skill.runs) \(skill.runs == 1 ? "run" : "runs")")
                        .font(.allo(.caption))
                        .foregroundStyle(Color(.tertiaryLabel))
                }
                .padding(.vertical, 2)
            }
        }
        .navigationTitle("Skills")
        .navigationBarTitleDisplayMode(.inline)
    }
}
