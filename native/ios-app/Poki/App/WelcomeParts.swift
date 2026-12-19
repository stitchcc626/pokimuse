import SwiftUI

// The welcome panel's rows for parts of Poki that other branches are reworking (Nov 20 2026): the
// cellular loopback shortcut and Senses/Screen History. Each row opens that part's own page, so
// the panel never holds a copy of it.

/// The Poki Loopback shortcut, which keeps the loopback on cellular: the loopback page's own section
/// (optional but strongly encouraged, and needed for Screen History, the owner, 2026-11-19).
struct WelcomeCellularSection: View {
    var body: some View { CellularShortcutSection() }
}

/// Screen History, the page Settings has, which turns on only once the shortcut has run.
struct WelcomeSensesRow: View {
    /// Opens Senses, once the system prompt passed where Screen History is on.
    var open: () -> Void
    @ObservedObject private var history = HistoryCapture.shared
    @ObservedObject private var reconnect = HistoryReconnect.shared

    var body: some View {
        UnlockLink(whenOff: true, go: open) {
            SettingsRow(title: "Screen History",
                        caption: history.enabled || reconnect.isSetUp ? "Experimental Feature" : "Needs the Poki Loopback shortcut",
                        symbol: "rectangle.stack",
                        value: AppLocalization.text(LocalizedStringResource(history.enabled ? "On" : "Off")))
        }
        .accessibilityIdentifier("firstRun.screenHistory")
    }
}
