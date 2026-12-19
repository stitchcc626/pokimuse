import SwiftUI
import UIKit

/// One log entry: its message, when and where it was recorded, the raw line, and a copy button.
struct LogEntryDetailView: View {
    let entry: LogEntry
    @State private var copied = false

    var body: some View {
        List {
            Section {
                Text(verbatim: entry.message)
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(Color(.label))
                    .textSelection(.enabled)
                    .accessibilityIdentifier("logs.detail.message")
            } header: {
                sectionHeader(LogsText.t("Message"))
            }

            Section {
                detailRow(LogsText.t("Time"), value: LogsText.fullTimestamp(entry.date))
                detailRow(LogsText.t("Level"), value: LogLevelStyle.name(entry.level))
                detailRow(LogsText.t("Source"), value: entry.source)
                detailRow(LogsText.t("File"), value: entry.fileName)
                if entry.isAudit {
                    Label { Text(verbatim: LogsText.t("Audit events are kept in the audit log and survive rotation.")) } icon: { Image(systemName: "lock.shield") }
                        .font(.allo(.footnote))
                        .foregroundStyle(Tint.greenInk)
                }
            } header: {
                sectionHeader(LogsText.t("Details"))
            }

            Section {
                Text(verbatim: entry.legacyLine)
                    .font(.caption.monospaced())
                    .foregroundStyle(Color(.secondaryLabel))
                    .textSelection(.enabled)
            } header: {
                sectionHeader(LogsText.t("Raw Line"))
            } footer: {
                Text(verbatim: LogsText.t("Secrets such as keys, tokens, passwords, cookies and Authorization headers are masked as [REDACTED]. Exports are masked again before sharing."))
                    .font(.allo(.footnote))
                    .foregroundStyle(Color(.secondaryLabel))
            }
        }
        .background(Tint.page.ignoresSafeArea())
        .scrollContentBackground(.hidden)
        .navigationTitle(LogsText.t("Log Entry"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    UIPasteboard.general.string = entry.formattedLine
                    copied = true
                } label: {
                    Label {
                        Text(verbatim: copied ? LogsText.t("Copied") : LogsText.t("Copy"))
                    } icon: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    }
                }
                .accessibilityIdentifier("logs.detail.copy")
            }
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(verbatim: title)
            .font(.allo(.footnote, .semibold))
            .foregroundStyle(Color(.secondaryLabel))
            .textCase(nil)
    }

    private func detailRow(_ title: String, value: String) -> some View {
        LabeledContent {
            Text(verbatim: value)
                .font(.allo(.subheadline))
                .foregroundStyle(Color(.secondaryLabel))
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        } label: {
            Text(verbatim: title)
                .font(.allo(.subheadline))
                .foregroundStyle(Color(.label))
        }
    }
}
