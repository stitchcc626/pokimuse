// PokimuseTabBar.swift — pokimuse
// The app's nanoMuse-style bottom tab bar: a floating frosted pill with four first-level
// entries (icon + localized label): Chat, Files, Senses and Settings. The selected entry shows
// its filled glyph in Poki's accent; Settings is an action that opens the existing profile cover,
// not a page of its own.
import Combine
import SwiftUI
import UIKit

/// The first-level destinations. Chat keeps the existing navigation; Files hosts the
/// per-conversation file manager (`SessionFilesView`); Senses hosts `HistoryPage`; Settings opens
/// `PokiDetailsView` through `openPokiSettings`. Mode selection lives beside the message field and
/// the Muse sandbox opens from that mode instead of a tab.
enum PokimuseTab: String, CaseIterable, Identifiable {
    case chat
    case files
    case senses
    case settings

    var id: String { rawValue }

    /// Localized label. Chat, Senses and Settings reuse the existing catalog keys; Files is
    /// inline copy so the String Catalog stays untouched.
    var title: String {
        switch self {
        case .chat: AppLocalization.text("Chat")
        case .files: ModeCopy.text(en: "Files", zhHans: "文件", zhHant: "檔案")
        case .senses: AppLocalization.text("Senses")
        case .settings: AppLocalization.text("Settings")
        }
    }

    /// Outlined glyph at rest.
    var symbol: String {
        switch self {
        case .chat: "bubble.left"
        case .files: "folder"
        case .senses: "eye"
        case .settings: "gearshape"
        }
    }

    /// Filled glyph for the selected tab.
    var selectedSymbol: String {
        switch self {
        case .chat: "bubble.left.fill"
        case .files: "folder.fill"
        case .senses: "eye.fill"
        case .settings: "gearshape.fill"
        }
    }

    /// Settings opens the existing full-screen profile cover instead of swapping the page.
    var opensSettings: Bool { self == .settings }

    var accessibilityIdentifier: String { "pokimuse.tab.\(rawValue)" }
}

/// Where the tab bar may appear. It is hidden while a full-screen layer of the app is up:
/// the launch curtain, the first-run welcome, What's New and the iPhone settings cover. The iPad
/// settings sheet is not full screen, so the bar stays.
enum PokimuseTabBarVisibility {
    static func isVisible(curtain: Bool, welcoming: Bool, whatsNewOpen: Bool,
                          detailsOpen: Bool, split: Bool) -> Bool {
        !curtain && !welcoming && !whatsNewOpen && !(detailsOpen && !split)
    }
}

/// The bar itself: a frosted pill, an outlined glyph at rest and a filled glyph on a soft blue
/// pill when selected, with the localized label under each icon.
struct PokimuseTabBar: View {
    @Binding var selection: PokimuseTab
    @Environment(\.openPokiSettings) private var openSettings
    @Namespace private var selectionNamespace

    var body: some View {
        HStack(spacing: 2) {
            ForEach(PokimuseTab.allCases) { tab in
                tabButton(tab)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: 420)
        .glassSurface(in: Capsule(), fallback: .bar)
        .padding(.horizontal, 12)
        .padding(.top, 4)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pokimuse.tabbar")
    }

    private func tabButton(_ tab: PokimuseTab) -> some View {
        let selected = tab == selection && !tab.opensSettings
        return Button {
            if tab.opensSettings {
                openSettings?()
            } else {
                selection = tab
            }
        } label: {
            VStack(spacing: 3) {
                Image(systemName: selected ? tab.selectedSymbol : tab.symbol)
                    .font(.system(size: 18, weight: selected ? .semibold : .regular))
                    .frame(height: 22)
                Text(verbatim: tab.title)
                    .font(.system(size: 10.5, weight: selected ? .semibold : .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .foregroundStyle(selected ? Tint.blueText : Color.secondary)
            .frame(maxWidth: .infinity)
            .frame(height: 48)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Tint.blueSoft)
                        .matchedGeometryEffect(id: "selection", in: selectionNamespace)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(tab.accessibilityIdentifier)
        .accessibilityLabel(Text(verbatim: tab.title))
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

/// Places the bar below the page content so its height is reserved in the layout: the chat
/// composer and other bottom controls always end above the pill instead of sitting under it.
/// While the software keyboard is up the bar steps away, so the fields keep the bottom edge.
struct PokimuseTabBarInset: ViewModifier {
    @Binding var selection: PokimuseTab
    var visible: Bool
    @State private var keyboardVisible = false

    func body(content: Content) -> some View {
        VStack(spacing: 0) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if visible && !keyboardVisible {
                PokimuseTabBar(selection: $selection)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                withAnimation(.easeOut(duration: 0.18)) { keyboardVisible = true }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                withAnimation(.easeOut(duration: 0.18)) { keyboardVisible = false }
            }
    }
}

extension View {
    func pokimuseTabBar(selection: Binding<PokimuseTab>, visible: Bool) -> some View {
        modifier(PokimuseTabBarInset(selection: selection, visible: visible))
    }
}
