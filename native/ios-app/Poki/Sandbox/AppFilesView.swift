// AppFilesView.swift — pokimuse
// The Files tab: browses the app's readable folders (Documents, Application Support, Caches,
// Temporary), creates folders, renames, deletes, previews text and images, and shares files.
// The model is separate from the view so its rules are easy to test.
import SwiftUI

final class AppFilesModel: ObservableObject {
    let store: AppFileStore
    @Published var rootID: String
    @Published var relativePath: String = ""
    @Published var items: [AppFileItem] = []
    @Published var errorMessage: String?
    @Published var isPresentingNewFolder = false
    @Published var newFolderName = ""
    @Published var renameTarget: AppFileItem?
    @Published var renameText = ""
    @Published var pendingDelete: AppFileItem?
    @Published var previewTarget: FilePreviewTarget?

    init(store: AppFileStore = AppFileStore()) {
        self.store = store
        self.rootID = store.roots.first?.id ?? ""
    }

    var root: AppFileRoot {
        store.roots.first { $0.id == rootID } ?? store.roots[0]
    }

    var currentURL: URL {
        var url = root.url
        for component in relativePath.split(separator: "/") {
            url.appendPathComponent(String(component), isDirectory: true)
        }
        return url
    }

    var currentLocationTitle: String {
        relativePath.isEmpty ? root.title : root.title + "/" + relativePath
    }

    var breadcrumbs: [FileBreadcrumb] {
        var result: [FileBreadcrumb] = [FileBreadcrumb(id: 0, title: root.title, path: "")]
        var path = ""
        for component in relativePath.split(separator: "/") {
            let name = String(component)
            path = path.isEmpty ? name : path + "/" + name
            result.append(FileBreadcrumb(id: result.count, title: name, path: path))
        }
        return result
    }

    /// Whether the New Folder button is available at the current location.
    var canCreateFolder: Bool { store.canCreate(in: currentURL) }

    /// Renaming and deleting go through AppFileStore.canModify.
    func canModify(_ item: AppFileItem) -> Bool { store.canModify(item.url) }

    /// Sharing goes through AppFileStore.canView.
    func canShare(_ item: AppFileItem) -> Bool { store.canView(item.url) }

    func reload() {
        do {
            items = try store.items(in: currentURL)
            errorMessage = nil
        } catch {
            items = []
            errorMessage = FileRowFormat.errorText(error)
        }
    }

    func selectRoot(_ id: String) {
        guard id != rootID else { return }
        rootID = id
        relativePath = ""
    }

    func go(to path: String) {
        guard path != relativePath else { return }
        relativePath = path
    }

    func enter(_ item: AppFileItem) {
        guard store.canView(item.url) else {
            errorMessage = "This item is hidden and cannot be opened."
            return
        }
        if item.isDirectory || store.isDirectory(item.url) {
            relativePath = relativePath.isEmpty ? item.name : relativePath + "/" + item.name
            reload()
        } else {
            openPreview(item)
        }
    }

    func beginNewFolder() {
        newFolderName = ""
        isPresentingNewFolder = true
    }

    func createFolder() {
        let name = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
        newFolderName = ""
        guard canCreateFolder else {
            errorMessage = "Folders cannot be created here."
            return
        }
        do {
            try store.createFolder(named: name, in: currentURL)
            reload()
        } catch {
            errorMessage = FileRowFormat.errorText(error)
        }
    }

    func beginRename(_ item: AppFileItem) {
        guard canModify(item) else {
            errorMessage = "This item cannot be renamed."
            return
        }
        renameText = item.name
        renameTarget = item
    }

    func commitRename() {
        guard let target = renameTarget else { return }
        let name = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        renameTarget = nil
        renameText = ""
        do {
            try store.rename(target.url, to: name)
            reload()
        } catch {
            errorMessage = FileRowFormat.errorText(error)
        }
    }

    func cancelRename() {
        renameTarget = nil
        renameText = ""
    }

    func beginDelete(_ item: AppFileItem) {
        guard canModify(item) else {
            errorMessage = "This item cannot be deleted."
            return
        }
        pendingDelete = item
    }

    func confirmDelete() {
        guard let target = pendingDelete else { return }
        pendingDelete = nil
        do {
            try store.delete(target.url)
            reload()
        } catch {
            errorMessage = FileRowFormat.errorText(error)
        }
    }

    func openPreview(_ item: AppFileItem) {
        guard store.canView(item.url) else {
            errorMessage = "This item is hidden and cannot be previewed or shared."
            return
        }
        do {
            let content = try store.preview(item.url)
            previewTarget = FilePreviewTarget(name: item.name, url: item.url, content: content, canShare: store.canView(item.url))
        } catch {
            errorMessage = FileRowFormat.errorText(error)
        }
    }
}

struct AppFilesView: View {
    @StateObject private var model: AppFilesModel
    let refreshToken: Int

    init(store: AppFileStore = AppFileStore(), refreshToken: Int = 0) {
        _model = StateObject(wrappedValue: AppFilesModel(store: store))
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
            Text("Only Documents and PokiMuse Files are shown. Pairing records, keys, credentials, backups, context archives, logs, updates and the Sandbox stay hidden here.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
        }
        .background(Color(.systemGroupedBackground))
        .onAppear { model.reload() }
        .onChange(of: model.rootID) { _, _ in model.reload() }
        .onChange(of: model.relativePath) { _, _ in model.reload() }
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
            Text(model.pendingDelete?.isDirectory == true ? "This folder and everything inside it will be removed." : "This file will be removed.")
        }
    }

    private var header: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Menu {
                    ForEach(model.store.roots) { root in
                        Button {
                            model.selectRoot(root.id)
                        } label: {
                            Label(root.title, systemImage: root.id == model.rootID ? "checkmark" : root.systemImage)
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: model.root.systemImage)
                        Text(model.root.title)
                            .font(.subheadline.weight(.semibold))
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2)
                    }
                    .foregroundStyle(Color.primary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Color(.secondarySystemGroupedBackground), in: Capsule())
                }
                .accessibilityLabel("Location: \(model.root.title)")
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
                .disabled(!model.canCreateFolder)
                .opacity(model.canCreateFolder ? 1 : 0.35)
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
                                .font(.footnote.weight(crumb.id == model.breadcrumbs.count - 1 ? .semibold : .regular))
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
        if model.items.isEmpty {
            ContentUnavailableView(
                "Empty Folder",
                systemImage: "folder",
                description: Text("This folder has no files yet. Use the folder button to add one.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                ForEach(model.items) { item in
                    Button {
                        model.enter(item)
                    } label: {
                        row(item)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        if model.canModify(item) {
                            Button { model.beginRename(item) } label: {
                                Label("Rename", systemImage: "pencil")
                            }
                        }
                        if model.canShare(item) {
                            ShareLink(item: item.url) {
                                Label("Share", systemImage: "square.and.arrow.up")
                            }
                        }
                        if model.canModify(item) {
                            Button(role: .destructive) { model.beginDelete(item) } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        if model.canModify(item) {
                            Button(role: .destructive) { model.beginDelete(item) } label: {
                                Label("Delete", systemImage: "trash")
                            }
                            Button { model.beginRename(item) } label: {
                                Label("Rename", systemImage: "pencil")
                            }
                            .tint(Tint.blue)
                        }
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }

    private func row(_ item: AppFileItem) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon(for: item))
                .font(.title3)
                .foregroundStyle(item.isDirectory ? Tint.blue : Color.secondary)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .font(.body)
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)
                Text(subtitle(for: item))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if item.isDirectory {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }

    private func icon(for item: AppFileItem) -> String {
        if item.isDirectory { return "folder.fill" }
        if item.isSymbolicLink { return "link" }
        if FilePreviewReader.isImageFile(item.url) { return "photo" }
        return "doc.text"
    }

    private func subtitle(for item: AppFileItem) -> String {
        if item.isDirectory { return item.isSymbolicLink ? "Alias" : "Folder" }
        let size = FileRowFormat.size(item.size)
        if let modified = item.modified {
            return size + " \u{00B7} " + FileRowFormat.date(modified)
        }
        return size
    }
}
