import SwiftUI

/// Level names, colours and symbols in Poki's palette.
enum LogLevelStyle {
    static func name(_ level: LogLevel) -> String {
        switch level {
        case .debug: LogsText.t("Debug")
        case .info: LogsText.t("Info")
        case .warning: LogsText.t("Warning")
        case .error: LogsText.t("Error")
        }
    }

    static func color(_ level: LogLevel) -> Color {
        switch level {
        case .debug: Color(.secondaryLabel)
        case .info: Tint.blueText
        case .warning: Tint.amberInk
        case .error: Tint.red
        }
    }

    static func symbol(_ level: LogLevel) -> String {
        switch level {
        case .debug: "ladybug"
        case .info: "info"
        case .warning: "exclamationmark.triangle"
        case .error: "xmark.octagon"
        }
    }

    static func tint(_ level: LogLevel) -> Color {
        switch level {
        case .debug: Color(.tertiarySystemFill)
        case .info: Tint.blueSoft
        case .warning: Tint.amberSoft
        case .error: Tint.redSoft
        }
    }
}

/// One log line in the log center's list.
struct LogEntryRow: View {
    let entry: LogEntry

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: LogLevelStyle.symbol(entry.level))
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(LogLevelStyle.color(entry.level))
                .frame(width: 22, height: 22)
                .background(LogLevelStyle.tint(entry.level), in: .circle)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if entry.isAudit {
                        Image(systemName: "lock.shield")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Tint.greenInk)
                            .accessibilityLabel(Text(verbatim: LogsText.t("Audit")))
                    }
                    Text(verbatim: entry.source)
                        .font(.allo(.caption, .semibold))
                        .foregroundStyle(Color(.secondaryLabel))
                        .lineLimit(1)
                    Text(verbatim: LogLevelStyle.name(entry.level))
                        .font(.allo(.caption2, .semibold))
                        .foregroundStyle(LogLevelStyle.color(entry.level))
                    Spacer(minLength: 4)
                    Text(verbatim: LogsText.timestamp(entry.date))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(Color(.tertiaryLabel))
                }
                Text(verbatim: entry.message)
                    .font(.allo(.subheadline))
                    .foregroundStyle(Color(.label))
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
            }
        }
        .padding(.vertical, 9)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 14, style: .continuous))
        .contentShape(.rect)
    }
}
