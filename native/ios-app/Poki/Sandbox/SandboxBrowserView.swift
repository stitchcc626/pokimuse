// SandboxBrowserView.swift — pokimuse
// The Sandbox tab: a folder browser over the same SandboxFileSystem the terminal uses. Every
// path shown is a virtual sandbox path; the store keeps it inside Application Support/PokiMuse/Sandbox.
import SwiftUI

final class SandboxBrowserModel: ObservableObject {
    let fs: SandboxFileSystem
    @Published var currentPath: String = "/"
    @Published var entries: [SandboxEntry] = []
    @Published var errorMessage: String?
    @Published var isPresentingNewFolder = false
    @Published var newFolderName = ""
    @Published var renameTarget: SandboxEntry?
    @Published var renameText = ""
    @Published var pendingDelete: SandboxEntry?
    @Published var previewTarget: FilePreviewTarget?

    init(fs: SandboxFileSystem) {
        self.fs = fs
    }

    var breadcrumbs: [FileBreadcrumb] {
        var result = [FileBreadcrumb(id: 0, title: "Sandbox", path: "/")]
        var path = ""
        for component in SandboxPath.components(of: currentPath) {
            path += "/" + component
            result.append(FileBreadcrumb(id: result.count, title: component, path: path))
        }
        return result
    }

    var currentLocationTitle: String { currentPath }

    private func sortedEntries(_ path: String) throws -> [SandboxEntry] {
        try fs.list(path).sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            return SandboxFileSystem.compareNames(lhs.name, rhs.name)
        }
    }

    func reload() {
        do {
            entries = try sortedEntries(currentPath)
            errorMessage = nil
        } catch {
            // A folder removed from elsewhere (for example `rm` in the Terminal tab) falls back to the root.
            if currentPath != "/", let rootEntries = try? sortedEntries("/") {
                currentPath = "/"
                entries = rootEntries
                errorMessage = nil
                return
            }
            entries = []
            errorMessage = FileRowFormat.errorText(error)
        }
    }

    func go(to path: String) {
        guard path != currentPath else { return }
        currentPath = path
        reload()
    }

    func enter(_ entry: SandboxEntry) {
        let isDirectory = entry.isDirectory || ((try? fs.isDirectory(entry.virtualPath)) ?? false)
        if isDirectory {
            currentPath = entry.virtualPath
            reload()
        } else {
            openPreview(entry)
        }
    }

    func goUp() {
        guard currentPath != "/" else { return }
        currentPath = SandboxPath.parent(of: currentPath) ?? "/"
        reload()
    }

    func beginNewFolder() {
        newFolderName = ""
        isPresentingNewFolder = true
    }

    func createFolder() {
        let name = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
        newFolderName = ""
        guard SandboxPath.isValidName(name) else {
            errorMessage = SandboxError.invalidName(name).errorDescription
            return
        }
        do {
            try fs.createDirectory(SandboxPath.appending(currentPath, name), intermediates: false)
            reload()
        } catch {
            errorMessage = FileRowFormat.errorText(error)
        }
    }

    func beginRename(_ entry: SandboxEntry) {
        renameText = entry.name
        renameTarget = entry
    }

    func commitRename() {
        guard let target = renameTarget else { return }
        let name = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        renameTarget = nil
        renameText = ""
        guard SandboxPath.isValidName(name) else {
            errorMessage = SandboxError.invalidName(name).errorDescription
            return
        }
        let parent = SandboxPath.parent(of: target.virtualPath) ?? "/"
        do {
            try fs.move(from: target.virtualPath, to: SandboxPath.appending(parent, name))
            reload()
        } catch {
            errorMessage = FileRowFormat.errorText(error)
        }
    }

    func cancelRename() {
        renameTarget = nil
        renameText = ""
    }

    func beginDelete(_ entry: SandboxEntry) {
        pendingDelete = entry
    }

    func confirmDelete() {
        guard let target = pendingDelete else { return }
        pendingDelete = nil
        do {
            try fs.remove(target.virtualPath, recursive: true, force: false)
            reload()
        } catch {
            errorMessage = FileRowFormat.errorText(error)
        }
    }

    func openPreview(_ entry: SandboxEntry) {
        do {
            let url = try fs.resolve(entry.virtualPath)
            let content = try fs.preview(entry.virtualPath)
            previewTarget = FilePreviewTarget(name: entry.name, url: url, content: content)
        } catch {
            errorMessage = FileRowFormat.errorText(error)
        }
    }
}

struct SandboxBrowserView: View {
    @StateObject private var model: SandboxBrowserModel
    let refreshToken: Int

    init(fs: SandboxFileSystem, refreshToken: Int = 0) {
        _model = StateObject(wrappedValue: SandboxBrowserModel(fs: fs))
        self.refreshToken = refreshToken
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if let errorMessage = model.errorMessage {
                FileErrorBanner(message: errorMessage) { model.errorMessage = nil }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }
            content
            footer
        }
        .background(Color(.systemGroupedBackground))
        .onAppear { model.reload() }
        .onChange(of: refreshToken) { _, _ in model.reload() }
        .sheet(item: $model.previewTarget) { target in
            FilePreviewSheet(target: target)
        }
        .alert("New Folder", isPresented: $model.isPresentingNewFolder) {
            TextField("Folder name", text: $model.newFolderName)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Create") { model.createFolder() }
            Button("Cancel", role: .cancel) { model.newFolderName = "" }
        } message: {
            Text("Create a folder in \(model.currentLocationTitle).")
        }
        .alert("Rename", isPresented: Binding(
            get: { model.renameTarget != nil },
            set: { if !$0 { model.cancelRename() } }
        )) {
            TextField("Name", text: $model.renameText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Rename") { model.commitRename() }
            Button("Cancel", role: .cancel) { model.cancelRename() }
        } message: {
            Text("Enter a new name for this item.")
        }
        .confirmationDialog(
            model.pendingDelete.map { "Delete \"\($0.name)\"?" } ?? "Delete?",
            isPresented: Binding(
                get: { model.pendingDelete != nil },
                set: { if !$0 { model.pendingDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) { model.confirmDelete() }
            Button("Cancel", role: .cancel) { model.pendingDelete = nil }
        } message: {
            Text(model.pendingDelete?.isDirectory == true ? "This folder and everything inside it will be removed from the sandbox." : "This file will be removed from the sandbox.")
        }
    }

    private var header: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "shippingbox.fill")
                        .foregroundStyle(Tint.blue)
                    Text("Sandbox")
                        .font(.subheadline.weight(.semibold))
                    Text(verbatim: "/")
                        .font(.system(.footnote, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Color(.secondarySystemGroupedBackground), in: Capsule())
                Spacer(minLength: 0)
                Button {
                    model.beginNewFolder()
                } label: {
                    Image(systemName: "folder.badge.plus")
                        .font(.body.weight(.semibold))
                        .frame(width: 36, height: 36)
                        .background(Color(.secondarySystemGroupedBackground), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("New Folder")
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(model.breadcrumbs) { crumb in
                        if crumb.id > 0 {
                            Image(systemName: "chevron.right")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        Button { model.go(to: crumb.path) } label: {
                            Text(crumb.title)
                                .font(.system(.footnote, design: .monospaced))
                                .fontWeight(crumb.id == model.breadcrumbs.count - 1 ? .semibold : .regular)
                                .foregroundStyle(crumb.id == model.breadcrumbs.count - 1 ? Color.primary : Color.accentColor)
                                .lineLimit(1)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 2)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private var content: some View {
        if model.entries.isEmpty {
            ContentUnavailableView(
                "Empty Sandbox Folder",
                systemImage: "shippingbox",
                description: Text("Files you create here appear in the Terminal tab at the same path.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                ForEach(model.entries) { entry in
                    Button {
                        model.enter(entry)
                    } label: {
                        row(entry)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button { model.beginRename(entry) } label: {
                            Label("Rename", systemImage: "pencil")
                        }
                        Button(role: .destructive) { model.beginDelete(entry) } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) { model.beginDelete(entry) } label: {
                            Label("Delete", systemImage: "trash")
                        }
                        Button { model.beginRename(entry) } label: {
                            Label("Rename", systemImage: "pencil")
                        }
                        .tint(Tint.blue)
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }

    private var footer: some View {
        Text("Stored at Application Support/PokiMuse/Sandbox. Paths cannot leave this folder, and links that point outside are never followed.")
            .font(.caption2)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
    }

    private func row(_ entry: SandboxEntry) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon(for: entry))
                .font(.title3)
                .foregroundStyle(entry.isDirectory ? Tint.blue : Color.secondary)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name)
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)
                Text(subtitle(for: entry))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if entry.isDirectory {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }

    private func icon(for entry: SandboxEntry) -> String {
        if entry.isDirectory { return "folder.fill" }
        if entry.isSymbolicLink { return "link" }
        if FilePreviewReader.isImageName(entry.name) { return "photo" }
        return "doc.text"
    }

    private func subtitle(for entry: SandboxEntry) -> String {
        if entry.isDirectory { return entry.isSymbolicLink ? "Alias" : "Folder" }
        if entry.isSymbolicLink { return "Alias" }
        let size = FileRowFormat.size(entry.size)
        if let modified = entry.modified {
            return size + " \u{00B7} " + FileRowFormat.date(modified)
        }
        return size
    }
}
