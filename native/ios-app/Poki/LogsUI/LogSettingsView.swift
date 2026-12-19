import SwiftUI

/// Rotation limits and current log storage. Changes apply immediately to new lines and to the
/// active file on its next write; lowering the retention count prunes older archives at once.
struct LogSettingsView: View {
    private let store = LogCenter.shared
    @Environment(\.dismiss) private var dismiss
    @State private var maxMegabytes: Int
    @State private var retention: Int
    @State private var stats = LogStoreStats()

    init() {
        let configuration = LogCenter.shared.settings
        _maxMegabytes = State(initialValue: max(1, configuration.maxFileSizeBytes / LogConfiguration.megabyte))
        _retention = State(initialValue: configuration.retentionCount)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Stepper(value: $maxMegabytes, in: 1...64) {
                        LabeledContent {
                            Text(verbatim: "\(maxMegabytes) MB")
                                .monospacedDigit()
                        } label: {
                            Text(verbatim: LogsText.t("Max File Size"))
                        }
                    }
                    .onChange(of: maxMegabytes) { _, megabytes in
                        store.setMaxFileSizeBytes(megabytes * LogConfiguration.megabyte)
                        refreshStats()
                    }
                    .accessibilityIdentifier("logs.settings.maxSize")
                    Stepper(value: $retention, in: 1...20) {
                        LabeledContent {
                            Text(verbatim: "\(retention)")
                                .monospacedDigit()
                        } label: {
                            Text(verbatim: LogsText.t("Retained Files"))
                        }
                    }
                    .onChange(of: retention) { _, count in
                        store.setRetentionCount(count)
                        refreshStats()
                    }
                    .accessibilityIdentifier("logs.settings.retention")
                } header: {
                    Text(verbatim: LogsText.t("Rotation"))
                } footer: {
                    Text(verbatim: String(format: LogsText.t("Poki keeps the active log and up to %d recent rotated archives. It rotates automatically when the active file reaches its size limit. Audit events are kept in a separate audit log and are never dropped by rotation."), retention))
                        .font(.allo(.footnote))
                        .foregroundStyle(Color(.secondaryLabel))
                }

                Section {
                    LabeledContent {
                        Text(verbatim: LogsText.bytes(stats.activeBytes))
                    } label: {
                        Text(verbatim: LogsText.t("Active File"))
                    }
                    LabeledContent {
                        Text(verbatim: "\(stats.archiveCount) · \(LogsText.bytes(stats.totalBytes - stats.activeBytes - stats.auditBytes))")
                    } label: {
                        Text(verbatim: LogsText.t("Archives"))
                    }
                    LabeledContent {
                        Text(verbatim: LogsText.bytes(stats.auditBytes))
                    } label: {
                        Text(verbatim: LogsText.t("Audit Log"))
                    }
                } header: {
                    Text(verbatim: LogsText.t("Storage"))
                }
            }
            .navigationTitle(LogsText.t("Log Settings"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Text(verbatim: LogsText.t("Done"))
                    }
                }
            }
        }
        .onAppear { refreshStats() }
    }

    private func refreshStats() {
        stats = store.statsSync()
    }
}
