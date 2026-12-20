// ChatViewDensity.swift — pokimuse
// User-selectable chat density shared by ChatView, ContextUsageStrip and MuseSandboxStatusBar.
// 详细视图 (detailed, default) keeps the full usage card and sandbox status visible; 精简视图
// (compact) keeps optional chrome to a thin line/icon and expands it on demand or above threshold.
import Foundation

enum ChatViewDensity: String, CaseIterable, Identifiable {
    case detailed
    case compact

    var id: String { rawValue }
    static let storageKey = "poki.chat.viewDensity"
    static let defaultValue: ChatViewDensity = .detailed

    var title: String {
        switch self {
        case .detailed:
            return ModeCopy.text(en: "Detailed view", zhHans: "详细视图", zhHant: "詳細檢視")
        case .compact:
            return ModeCopy.text(en: "Compact view", zhHans: "精简视图", zhHant: "精簡檢視")
        }
    }

    var symbol: String { self == .detailed ? "list.bullet.rectangle" : "rectangle.compress.vertical" }
    var isCompact: Bool { self == .compact }
}