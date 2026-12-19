import SwiftUI
import UIKit

/// Settings › Permissions: one read-only page that gathers what Poki may do on this iPhone.
///
/// It shows Poki's own controls (Automation, Approvals, Screen History) and the system permissions
/// (notifications, microphone, speech recognition, camera, photos, local network, location,
/// Background App Refresh), each with its current state and where to change it. Nothing is
/// requested or changed here: every row only opens an existing page or the iPhone's Settings.
///
/// Integration: push `PokimusePermissionsView()` inside a NavigationStack that registers
/// `DetailsRoute` destinations (the Settings stack in `PokiDetailsView`), with `.settingsPage()`
/// applied at the destination, like the other settings pages. App rows then use the existing
/// `DetailsRoute` routes. A host with its own path can pass `navigate:` instead.
struct PokimusePermissionsView: View {
    @Environment(AppModel.self) private var model
    @ObservedObject private var lock = HistoryLock.shared
    @ObservedObject private var capture = HistoryCapture.shared
    @State private var snapshot: PermissionsSnapshot?
    /// Overrides app-page navigation (for a host that appends to its own path). When nil, app rows
    /// are value links to the enclosing stack's `DetailsRoute` destinations.
    var navigate: ((DetailsRoute) -> Void)? = nil
    /// Overrides how a system-settings URL is opened (tests, previews). When nil, UIApplication opens it.
    var openURL: ((URL) -> Void)? = nil

    var body: some View {
        List {
            if let snapshot {
                ForEach(PermissionsCatalog.sections(for: snapshot)) { section in
                    Section {
                        ForEach(section.items) { item in
                            row(item)
                        }
                    } header: {
                        Group {
                            Text(verbatim: AppLocalization.text(section.title)).textCase(nil)
                        }
                        .settingsHeader()
                    } footer: {
                        if let footer = section.footer {
                            Group {
                                Text(verbatim: AppLocalization.text(footer))
                            }
                            .settingsFooter()
                        }
                    }
                }
            } else {
                Section {
                    ProgressView().frame(maxWidth: .infinity)
                }
            }
        }
        .navigationTitle(AppLocalization.text(LocalizedStringResource("Permissions")))
        .navigationBarTitleDisplayMode(.inline)
        .task { await reload() }
        // Coming back from a page this one opened (Approvals, Setup, Screen History) reads the state again.
        .onAppear { Task { @MainActor in await reload() } }
        // Coming back from the iPhone's Settings app reads the system permissions again.
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            Task { @MainActor in await reload() }
        }
    }

    // MARK: Rows

    @ViewBuilder private func row(_ item: PermissionItem) -> some View {
        switch item.action {
        case .appRoute(let route):
            if let navigate {
                Button { navigate(route) } label: { rowContent(item) }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("permissions.\(item.id.rawValue)")
            } else {
                NavigationLink(value: route) { rowContent(item) }
                    .accessibilityIdentifier("permissions.\(item.id.rawValue)")
            }
        case .systemSettings:
            Button { openSystem(UIApplication.openSettingsURLString) } label: { rowContent(item) }
                .buttonStyle(.plain)
                .accessibilityIdentifier("permissions.\(item.id.rawValue)")
        case .notificationSettings:
            Button { openSystem(UIApplication.openNotificationSettingsURLString) } label: { rowContent(item) }
                .buttonStyle(.plain)
                .accessibilityIdentifier("permissions.\(item.id.rawValue)")
        case .none:
            rowContent(item)
                .accessibilityIdentifier("permissions.\(item.id.rawValue)")
        }
    }

    private func rowContent(_ item: PermissionItem) -> some View {
        HStack(spacing: 12) {
            SettingsIcon(symbol: item.symbol, warns: item.tone == .blocked || item.tone == .caution)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: AppLocalization.text(item.title))
                    .font(.allo(.body))
                    .foregroundStyle(Color(.label))
                Text(verbatim: item.detail)
                    .font(.allo(.footnote))
                    .foregroundStyle(Color(.secondaryLabel))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            statusChip(item)
            if item.action == .systemSettings || item.action == .notificationSettings {
                Image(systemName: "arrow.up.forward")
                    .font(.allo(.footnote, .semibold))
                    .foregroundStyle(Color(.tertiaryLabel))
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 3)
        .contentShape(.rect)
    }

    private func statusChip(_ item: PermissionItem) -> some View {
        let style = Self.chip(item.tone)
        return Text(verbatim: item.statusWord)
            .font(.allo(.footnote, .semibold))
            .foregroundStyle(style.ink)
            .multilineTextAlignment(.trailing)
            .lineLimit(2)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(style.fill, in: .capsule)
            .accessibilityIdentifier("permissions.\(item.id.rawValue).status")
    }

    private static func chip(_ tone: PermissionTone) -> (ink: Color, fill: Color) {
        switch tone {
        case .ok: (Tint.greenInk, Tint.greenSoft)
        case .blocked: (Tint.redInk, Tint.redSoft)
        case .caution: (Tint.amberInk, Tint.amberSoft)
        case .neutral: (Color(.secondaryLabel), Color(.tertiarySystemFill))
        case .mode: (Tint.blueText, Tint.blueSoft)
        }
    }

    // MARK: Reading and opening

    /// Re-reads the snapshot. Runs when the page opens and when Poki returns from Settings.
    @MainActor private func reload() async {
        let next = await PermissionsProbe.snapshot(model: model, lock: lock, capture: capture)
        guard !Task.isCancelled else { return }
        snapshot = next
    }

    @MainActor private func openSystem(_ raw: String) {
        guard let url = URL(string: raw) else { return }
        if let openURL {
            openURL(url)
        } else {
            UIApplication.shared.open(url)
        }
    }
}
