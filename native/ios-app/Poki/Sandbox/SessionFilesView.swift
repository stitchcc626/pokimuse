// SessionFilesView.swift — pokimuse
// The bottom-bar Files page: files grouped by conversation (Muse sandbox workspace, Poki's
// visible folders, chat attachments) with preview, share and delete. The containment and name
// rules live in SessionFileRegistry so the view only renders what the registry has accepted.
import Combine
import SwiftUI

struct SessionFilesView: View {
    private let registry: SessionFileRegistry
    private let sessionStore: SessionStore
    @State private var query = ""
    @State private var groups: [SessionFileGroup] = []
    @State private var safeURLs: [String: URL] = [:]
    @State private var reloadGeneration = 0
    @State private var previewTarget: FilePreviewTarget?
    @State private var pendingDelete: SessionFileEntry?
    @State private var errorMessage: String?

    init(registry: SessionFileRegistry = .shared, sessionStore: SessionStore = .shared) {
        self.registry = registry
        self.sessionStore = sessionStore
    }

    var body: some View {
        VStack(spacing: 0) {
            if let errorMessage {
                FileErrorBanner(message: errorMessage) { self.errorMessage = nil }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
            }
            content
            Text(verbatim: ModeCopy.text(
                en: "Only files from Muse workspaces, Documents and PokiMuse Files are shown. Keys, backups, logs, credentials and update packages stay hidden.",
                zhHans: "仅显示 Muse 工作区、Documents 与 PokiMuse Files 中的文件；密钥、备份、日志、凭证与更新包保持隐藏。",
                zhHant: "僅顯示 Muse 工作區、Documents 與 PokiMuse Files 中的檔案；金鑰、備份、日誌、憑證與更新套件保持隱藏。"
            ))
            .font(.caption2)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(Text(verbatim: ModeCopy.text(en: "Session files", zhHans: "会话文件", zhHant: "會話檔案")))
        .navigationBarTitleDisplayMode(.large)
        .searchable(
            text: $query,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: Text(verbatim: ModeCopy.text(en: "Search files", zhHans: "搜索文件", zhHant: "搜尋檔案"))
        )
        .onAppear { reload(discover: true) }
        .onReceive(changePublisher.receive(on: DispatchQueue.main)) { _ in reload(discover: false) }
        .sheet(item: $previewTarget) { target in
            FilePreviewSheet(target: target)
        }
        .confirmationDialog(
            deleteDialogTitle,
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) { confirmDelete() }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        } message: {
            Text(verbatim: ModeCopy.text(
                en: "This file will be removed.",
                zhHans: "此文件将被删除。",
                zhHant: "此檔案將被刪除。"
            ))
        }
    }

    private var deleteDialogTitle: String {
        guard let pendingDelete else {
            return ModeCopy.text(en: "Delete?", zhHans: "删除？", zhHant: "刪除？")
        }
        return ModeCopy.text(
            en: "Delete \"\(pendingDelete.name)\"?",
            zhHans: "删除“\(pendingDelete.name)”？",
            zhHant: "刪除「\(pendingDelete.name)」？"
        )
    }

    private var changePublisher: NotificationCenter.Publisher {
        NotificationCenter.default.publisher(for: SessionFileRegistry.didChangeNotification, object: registry)
    }

    private var displayGroups: [SessionFileGroup] {
        let ordered = SessionFilePresentation.orderedGroups(groups, sessionOrder: sessionStore.ordered.map(\.id))
        return SessionFilePresentation.filteredGroups(ordered, query: query) { sessionTitle(for: $0) }
    }

    private var emptyTitle: String {
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return ModeCopy.text(en: "No session files yet", zhHans: "还没有会话文件", zhHant: "還沒有會話檔案")
        }
        return ModeCopy.text(en: "No matching files", zhHans: "没有匹配的文件", zhHant: "沒有符合的檔案")
    }

    private var emptyDescription: String {
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return ModeCopy.text(
                en: "Files that Muse Sandbox or Poki create for a conversation appear here, grouped by conversation.",
                zhHans: "Muse 沙箱或 Poki 为会话创建的文件会按会话显示在这里。",
                zhHant: "Muse 沙箱或 Poki 為會話建立的檔案會按會話顯示在這裡。"
            )
        }
        return ModeCopy.text(en: "Try another name or conversation title.", zhHans: "换个文件名或会话标题试试。", zhHant: "換個檔案名稱或會話標題試試。")
    }

    @ViewBuilder
    private var content: some View {
        let displayed = displayGroups
        if displayed.isEmpty {
            ContentUnavailableView {
                Label(emptyTitle, systemImage: "folder")
            } description: {
                Text(verbatim: emptyDescription)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                ForEach(displayed) { group in
                    section(for: group)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .refreshable { await reloadNow(discover: true) }
        }
    }

    @ViewBuilder
    private func section(for group: SessionFileGroup) -> some View {
        Section {
            ForEach(group.entries) { entry in
                fileRow(entry, url: safeURLs[entry.id])
            }
        } header: {
            sectionHeader(for: group)
        }
    }

    private func sectionHeader(for group: SessionFileGroup) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: sessionTitle(for: group.sessionID))
                .font(.headline)
                .foregroundStyle(Color.primary)
                .lineLimit(1)
            HStack(spacing: 6) {
                if let date = sessionDate(for: group) {
                    Text(verbatim: FileRowFormat.date(date))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(group.sources, id: \.self) { source in
                    Text(verbatim: SessionFilePresentation.sourceLabel(source))
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(Tint.blueText)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Tint.blueSoft, in: Capsule())
                }
            }
        }
        .textCase(nil)
        .padding(.vertical, 2)
    }

    private func fileRow(_ entry: SessionFileEntry, url: URL?) -> some View {
        Button { openPreview(entry) } label: {
            HStack(spacing: 12) {
                Image(systemName: icon(for: entry))
                    .font(.title3)
                    .foregroundStyle(FilePreviewReader.isImageName(entry.name) ? Tint.blue : Color.secondary)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: entry.name)
                        .font(.body)
                        .foregroundStyle(Color.primary)
                        .lineLimit(1)
                    Text(verbatim: subtitle(for: entry))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            if let url {
                ShareLink(item: url) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
            }
            Button(role: .destructive) { pendingDelete = entry } label: {
                Label("Delete", systemImage: "trash")
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) { pendingDelete = entry } label: {
                Label("Delete", systemImage: "trash")
            }
            if let url {
                ShareLink(item: url) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
                .tint(Tint.blue)
            }
        }
    }

    private func icon(for entry: SessionFileEntry) -> String {
        if FilePreviewReader.isImageName(entry.name) { return "photo" }
        if (entry.name as NSString).pathExtension.lowercased() == "pdf" { return "doc.richtext" }
        return "doc.text"
    }

    private func subtitle(for entry: SessionFileEntry) -> String {
        let size = FileRowFormat.size(entry.size)
        let source = SessionFilePresentation.sourceLabel(entry.source)
        let date = FileRowFormat.date(entry.modifiedAt)
        return date.isEmpty ? size + " \u{00B7} " + source : size + " \u{00B7} " + source + " \u{00B7} " + date
    }

    private func sessionTitle(for sessionID: String) -> String {
        if sessionID == SessionFileRegistry.unassignedSessionID {
            return SessionFilePresentation.unassignedTitle()
        }
        let session = sessionStore.session(sessionID)
        return SessionFilePresentation.sessionTitle(
            customName: session?.customName,
            autoName: session?.autoName,
            title: session?.title,
            sessionID: sessionID
        )
    }

    private func sessionDate(for group: SessionFileGroup) -> Date? {
        if group.sessionID == SessionFileRegistry.unassignedSessionID { return nil }
        if let session = sessionStore.session(group.sessionID) { return session.updated }
        return group.updatedAt
    }

    private func reload(discover: Bool) {
        Task { await reloadNow(discover: discover) }
    }

    /// Recomputes the groups and the share URLs the rows need. Pruning and discovery walk whole
    /// directory trees and the index can hold thousands of entries, so the work runs off the main
    /// thread; only the newest reload publishes its result.
    @MainActor
    private func reloadNow(discover: Bool) async {
        reloadGeneration &+= 1
        let generation = reloadGeneration
        let registry = self.registry
        let windows = discover
            ? sessionStore.sessions.map {
                SessionFileWindow(id: $0.id, started: $0.started, updated: $0.updated)
            }
            : []
        let result = await Task.detached(priority: discover ? .userInitiated : .utility) {
            if discover {
                registry.pruneMissing()
                registry.discover(sessions: windows)
            }
            let groups = registry.allSessions()
            return (groups, registry.safeURLs(for: groups.flatMap(\.entries)))
        }.value
        guard generation == reloadGeneration else { return }
        groups = result.0
        safeURLs = result.1
    }

    private func openPreview(_ entry: SessionFileEntry) {
        do {
            previewTarget = try registry.preview(entry)
        } catch {
            errorMessage = FileRowFormat.errorText(error)
            reload(discover: false)
        }
    }

    private func confirmDelete() {
        guard let target = pendingDelete else { return }
        pendingDelete = nil
        do {
            try registry.deleteFile(target)
        } catch {
            errorMessage = FileRowFormat.errorText(error)
        }
        reload(discover: false)
    }
}
