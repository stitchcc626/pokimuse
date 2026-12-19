// FileBrowserSupport.swift — pokimuse
// Small pieces shared by the app file browser and the sandbox browser.
import SwiftUI

struct FileBreadcrumb: Identifiable {
    let id: Int
    let title: String
    let path: String
}

struct FileErrorBanner: View {
    let message: String
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Tint.red)
            Text(message)
                .font(.footnote)
                .foregroundStyle(Tint.redInk)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Tint.redInk)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Tint.redSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

enum FileRowFormat {
    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    static func date(_ date: Date?) -> String {
        guard let date else { return "" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    static func errorText(_ error: Error) -> String {
        if let sandbox = error as? SandboxError { return sandbox.errorDescription ?? "Error" }
        return (error as NSError).localizedDescription
    }
}
