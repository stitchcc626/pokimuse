// PokimuseFilesView.swift — pokimuse
// The entry view for the Files feature: one segmented control with Files (app folders),
// Sandbox (the sandbox root's folder browser) and Terminal (the standalone sandbox CLI).
// Push this view from a NavigationStack, for example a NavigationLink in Settings or Details.
import SwiftUI

struct PokimuseFilesView: View {
    enum FilesTab: String, CaseIterable, Identifiable {
        case files = "Files"
        case sandbox = "Sandbox"
        case terminal = "Terminal"

        var id: String { rawValue }
    }

    @State private var selection: FilesTab = .files
    @State private var refreshToken = 0
    @State private var sandbox: SandboxFileSystem

    /// - Parameter fileSystem: injects a sandbox root for tests or previews; nil uses
    ///   Application Support/PokiMuse/Sandbox.
    init(fileSystem: SandboxFileSystem = SandboxFileSystem()) {
        _sandbox = State(initialValue: fileSystem)
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Section", selection: $selection) {
                ForEach(FilesTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 10)

            // All three tabs stay alive in the ZStack, so switching tabs keeps the terminal
            // transcript, the command history cursor, and the browsed folders.
            ZStack {
                AppFilesView(refreshToken: refreshToken)
                    .opacity(selection == .files ? 1 : 0)
                    .allowsHitTesting(selection == .files)
                    .accessibilityHidden(selection != .files)
                SandboxBrowserView(fs: sandbox, refreshToken: refreshToken)
                    .opacity(selection == .sandbox ? 1 : 0)
                    .allowsHitTesting(selection == .sandbox)
                    .accessibilityHidden(selection != .sandbox)
                SandboxTerminalView(fs: sandbox, isActive: selection == .terminal)
                    .opacity(selection == .terminal ? 1 : 0)
                    .allowsHitTesting(selection == .terminal)
                    .accessibilityHidden(selection != .terminal)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("PokiMuse Files")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: selection) { _, _ in refreshToken += 1 }
    }
}
