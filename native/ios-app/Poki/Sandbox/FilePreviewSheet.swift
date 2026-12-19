// FilePreviewSheet.swift — pokimuse
// One preview sheet shared by the app file browser and the sandbox browser: bounded text, image
// data, an unsupported notice, and the system share sheet for the file itself.
import SwiftUI
import UIKit

struct FilePreviewTarget: Identifiable {
    let name: String
    let url: URL
    let content: FilePreviewContent
    /// False when the item must not be offered to the share sheet (set by AppFileStore.canView).
    var canShare: Bool = true
    var id: String { url.path }
}

struct FilePreviewSheet: View {
    let target: FilePreviewTarget
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            preview
                .navigationTitle(target.name)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { dismiss() }
                    }
                    if target.canShare {
                        ToolbarItem(placement: .topBarTrailing) {
                            ShareLink(item: target.url) {
                                Label("Share", systemImage: "square.and.arrow.up")
                            }
                        }
                    }
                }
        }
    }

    @ViewBuilder
    private var preview: some View {
        switch target.content {
        case .text(let text, let truncated):
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if truncated {
                        Label("Showing the first part of this file.", systemImage: "scissors")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Text(text)
                        .font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(16)
            }
            .background(Color(.systemBackground))
        case .image(let data):
            if let image = UIImage(data: data) {
                ScrollView([.horizontal, .vertical]) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity)
                        .padding(12)
                }
                .background(Color(.systemBackground))
            } else {
                ContentUnavailableView("Image Unavailable", systemImage: "photo", description: Text("This image could not be decoded."))
            }
        case .unsupported(let message):
            ContentUnavailableView {
                Label("No Preview", systemImage: "doc")
            } description: {
                Text(message)
            }
        }
    }
}
