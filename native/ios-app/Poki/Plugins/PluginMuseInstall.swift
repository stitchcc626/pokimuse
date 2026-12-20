import Foundation

// Plugin installation used by the Muse sandbox tools. The bytes are read by the caller within
// PluginLimits and passed to the app's PluginCenter, which keeps validation, size limits and the
// stored-disabled rule; only an explicit enable request turns the stored plugin on afterwards.

@MainActor
enum PluginMuseInstall {
    struct Outcome: Equatable {
        let manifest: PluginManifest
        let outcome: PluginImportResult.Outcome
        let enabled: Bool
    }

    /// Imports one JSON manifest or ZIP package through `center`, then enables it only when asked.
    static func install(data: Data, fileName: String, enable: Bool, center: PluginCenter = .shared) throws -> Outcome {
        let result = try center.importData(data, fileName: fileName)
        var enabled = result.manifest.enabled
        if enable {
            try center.setEnabled(true, for: result.manifest.id)
            enabled = true
        }
        let stored = center.plugin(id: result.manifest.id) ?? result.manifest
        return Outcome(manifest: stored, outcome: result.outcome, enabled: enabled && stored.enabled)
    }

    /// Enables or disables an installed plugin by ID and returns the stored copy.
    static func setEnabled(_ enabled: Bool, id: String, center: PluginCenter = .shared) throws -> PluginManifest {
        try center.setEnabled(enabled, for: id)
        guard let stored = center.plugin(id: id) else { throw PluginPackageError.notInstalled(id) }
        return stored
    }

    /// One-line status for a tool result.
    static func describe(_ outcome: Outcome) -> String {
        let action = outcome.outcome == .updated ? "Updated" : "Installed"
        let state = outcome.enabled ? "enabled" : "disabled"
        var line = "\(action) plugin \"\(outcome.manifest.id)\" (\(outcome.manifest.name), version \(outcome.manifest.version); \(state))."
        if outcome.enabled {
            line += " Its prompt is now injected as low-priority plugin instructions in Muse and Poki tasks."
        } else {
            line += " It is stored disabled; call plugin_enable with its id to turn it on."
        }
        if !outcome.manifest.prompt.isEmpty {
            line += " Prompt: \(outcome.manifest.prompt.count) characters."
        }
        if !outcome.manifest.skills.isEmpty {
            line += " Skills referenced: \(outcome.manifest.skills.joined(separator: ", "))."
        }
        return line
    }

    /// One-line status for a plugin entry (list / enable results).
    static func describe(_ manifest: PluginManifest) -> String {
        let state = manifest.enabled ? "enabled" : "disabled"
        var parts = ["\(manifest.id) | \(manifest.name) | v\(manifest.version) | \(state)"]
        if !manifest.prompt.isEmpty { parts.append("prompt \(manifest.prompt.count) chars") }
        if !manifest.skills.isEmpty { parts.append("skills: \(manifest.skills.joined(separator: ", "))") }
        return parts.joined(separator: " | ")
    }
}
