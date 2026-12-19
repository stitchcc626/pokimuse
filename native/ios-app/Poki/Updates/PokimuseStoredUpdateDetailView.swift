import SwiftUI

/// One stored installer: metadata, checksum, notes, and the only rollback path possible on iOS —
/// sharing the old IPA so the user re-signs and installs it with 全能签.
struct PokimuseStoredUpdateDetailView: View {
    let update: PokimuseStoredUpdate
    let model: PokimuseUpdatesModel

    @Environment(\.dismiss) private var dismiss
    @State private var confirmRollback = false
    @State private var confirmDelete = false
    @State private var shareError: String?

    var body: some View {
        List {
            Section {
                SettingsRow(title: "版本", symbol: "shippingbox.fill",
                            value: update.displayTitle.isEmpty ? update.fileName : update.displayTitle)
                if !update.tag.isEmpty {
                    SettingsRow(title: "发布标签", symbol: "tag", value: update.tag)
                }
                if let source = update.sourceLabel {
                    SettingsRow(title: "下载来源", symbol: "network", value: source)
                }
                SettingsRow(title: "文件大小", symbol: "internaldrive", value: PokimuseByteText.string(update.byteCount))
                SettingsRow(title: "下载时间", symbol: "clock",
                            value: update.downloadedAt.formatted(date: .abbreviated, time: .shortened))
            } footer: {
                Text(verbatim: update.fileName).settingsFooter()
            }

            if let sha = update.metadata.sha256, !sha.isEmpty {
                Section {
                    Text(verbatim: sha)
                        .font(.system(.footnote, design: .monospaced))
                        .foregroundStyle(Color(.label))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                } header: {
                    Text(verbatim: "SHA-256")
                } footer: {
                    Text(verbatim: "下载完成时由本机重新计算，并与同源发布清单或 BUILD-INFO.json 的校验值核对通过。")
                        .settingsFooter()
                }
            }

            if !update.noteBlocks.isEmpty {
                Section {
                    PokimuseNotesView(blocks: update.noteBlocks)
                        .padding(.vertical, 4)
                } header: {
                    Text(verbatim: "更新说明")
                }
            }

            Section {
                Button {
                    share()
                } label: {
                    Label { Text(verbatim: "分享安装包（交给全能签重装）") } icon: { Image(systemName: "square.and.arrow.up") }
                        .font(.allo(.body, .semibold))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Button {
                    confirmRollback = true
                } label: {
                    Label { Text(verbatim: "回滚到该版本") } icon: { Image(systemName: "arrow.uturn.backward.circle") }
                        .font(.allo(.body, .semibold))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Button(role: .destructive) {
                    confirmDelete = true
                } label: {
                    Label { Text(verbatim: "删除此版本") } icon: { Image(systemName: "trash") }
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } header: {
                Text(verbatim: "操作")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: "回滚只会把这个旧版 IPA 交给系统分享面板，由你在全能签里重签并安装。iOS 不允许应用静默降级或覆盖安装自身；此操作不会修改签名密钥、账号或当前应用数据。")
                    if let shareError = shareError {
                        Text(verbatim: shareError).foregroundStyle(Tint.redInk)
                    }
                }
                .settingsFooter()
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(Text(verbatim: "历史版本详情"))
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(Text(verbatim: "回滚到 \(update.displayTitle)？"), isPresented: $confirmRollback, titleVisibility: .visible) {
            Button { share() } label: { Text(verbatim: "分享旧版安装包") }
            Button(role: .cancel) {} label: { Text(verbatim: "取消") }
        } message: {
            Text(verbatim: "iOS 不允许应用静默覆盖安装自身。继续后只打开系统分享面板：请在分享面板中选择“全能签”等重签工具，用旧版 IPA 重签后手动覆盖安装。当前版本的签名密钥与应用数据不会被改动或删除。")
        }
        .confirmationDialog(Text(verbatim: "删除 \(update.fileName)？"), isPresented: $confirmDelete, titleVisibility: .visible) {
            Button(role: .destructive) {
                if model.deleteHistoryItem(update) { dismiss() }
            } label: { Text(verbatim: "删除安装包") }
            Button(role: .cancel) {} label: { Text(verbatim: "取消") }
        } message: {
            Text(verbatim: "只删除 Updates 目录里保存的安装包和校验信息，不会影响当前已安装的应用。")
        }
    }

    private func share() {
        guard let url = model.shareURL(for: update) else {
            shareError = model.actionError ?? "安装包不存在或已不在 Updates 目录内。"
            return
        }
        shareError = PokimuseUpdateShare.present(fileURL: url)
    }
}
