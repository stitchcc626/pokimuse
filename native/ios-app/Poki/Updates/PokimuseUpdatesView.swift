import Foundation
import SwiftUI

/// The update centre's sections: the installed version against the newest release, the
/// available-update card, older releases, the local history of downloaded builds with sharing
/// and rollback (share the old IPA for re-signing; iOS does not allow silent self-replacement),
/// and the update policy. Embedded by the standalone update page and by Settings › About, so
/// the installed version and the update controls live on one page.
struct PokimuseUpdatesSections: View {
    let model: PokimuseUpdatesModel
    /// About shows the installed version in its own row above these sections, so it passes false.
    var showCurrentVersion: Bool = true

    @ViewBuilder var body: some View {
        currentSection
        if let error = model.actionError {
            actionErrorSection(error)
        }
        if let latest = model.latestRelease {
            Section {
                PokimuseReleaseCard(release: latest, model: model)
            } header: {
                Text(verbatim: "可用更新")
            } footer: {
                Text(verbatim: "下载完成后会先核对文件大小与 SHA-256（发布清单或 BUILD-INFO.json 提供时），再保存到历史版本。")
                    .settingsFooter()
            }
        } else {
            noReleaseSection
        }
        olderReleasesSection
        historySection
        policySection
    }

    // MARK: Current version

    @ViewBuilder private var currentSection: some View {
        Section {
            checkForUpdatesButton
            if showCurrentVersion {
                SettingsRow(title: "当前版本", symbol: "app.badge", value: model.currentVersionText)
            }
            if let latest = model.latestRelease {
                let relation = model.relation(for: latest)
                SettingsRow(title: "最新版本", symbol: "sparkles", value: latestVersionText(for: latest),
                            warns: relation == .updateAvailable)
                SettingsRow(title: "更新状态", symbol: statusSymbol(relation),
                            value: relation.summary, warns: relation == .updateAvailable,
                            accessory: relation == .upToDate ? .done : nil)
                if let source = model.sourceLabel {
                    SettingsRow(title: "更新来源", symbol: "network", value: source)
                }
            } else {
                SettingsRow(title: "最新版本", symbol: "sparkles", value: statusPlaceholder)
                if model.hasLoaded && model.loadError == nil {
                    SettingsRow(title: "更新状态", symbol: "tray", value: "暂无发布版本")
                }
                if let source = model.sourceLabel {
                    SettingsRow(title: "更新来源", symbol: "network", value: source)
                }
            }
            if let checked = model.lastCheckedAt {
                SettingsRow(title: "检查时间", symbol: "clock",
                            value: checked.formatted(date: .omitted, time: .shortened))
            }
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: "点按“检查更新”或下拉刷新即可重新检查；检查时会同时读取最新 Release 的 BUILD-INFO.json，用于比较构建号。")
                Text(verbatim: statusExplanation)
                Text(verbatim: "优先从 AtomGit 获取发布信息；AtomGit 返回空列表、网络错误、HTTP 404 或解析失败时，依次回退到 Gitee 与 GitHub。")
                if let fallback = model.fallbackNotice {
                    Text(verbatim: fallback).foregroundStyle(Tint.amberInk)
                }
                if let error = model.loadError {
                    Text(verbatim: error).foregroundStyle(Tint.redInk)
                }
            }
            .settingsFooter()
        }
    }

    private var checkForUpdatesButton: some View {
        Button {
            Task { await model.refresh() }
        } label: {
            HStack(spacing: 8) {
                if model.isLoading {
                    ProgressView().controlSize(.small)
                    Text(verbatim: "正在检查…")
                } else {
                    Image(systemName: "arrow.clockwise")
                    Text(verbatim: "检查更新")
                }
            }
            .font(.allo(.body, .semibold))
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .tint(Tint.blue)
        .disabled(model.isLoading)
        .accessibilityLabel(Text(verbatim: model.isLoading ? "正在检查更新" : "检查更新"))
        .accessibilityIdentifier("updates.check")
    }

    private func latestVersionText(for release: PokimuseRelease) -> String {
        if let build = model.buildInfos[release.id]?.build, !build.isEmpty {
            return "\(release.displayVersion)（构建 \(build)）"
        }
        return release.displayVersion
    }

    private func statusSymbol(_ relation: PokimuseUpdateRelation) -> String {
        switch relation {
        case .updateAvailable: return "arrow.down.circle"
        case .upToDate: return "checkmark.circle.fill"
        case .installedNewer: return "checkmark.circle"
        case .unknown: return "questionmark.circle"
        case .noRelease: return "tray"
        }
    }

    /// One plain-language line under the status so "up to date" is not inferred from colour alone.
    private var statusExplanation: String {
        if model.isLoading { return "正在检查更新…" }
        if model.loadError != nil { return "未能获取发布信息，可稍后再次点按“检查更新”。" }
        if let latest = model.latestRelease {
            let relation = model.relation(for: latest)
            switch relation {
            case .updateAvailable:
                return "发现可下载的新版本：\(latestVersionText(for: latest))；当前安装的是 \(model.currentVersionText)。"
            case .upToDate, .installedNewer:
                return "更新状态为“\(relation.summary)”时，表示当前版本号/构建号不低于最新 Release。"
            case .unknown:
                return "当前版本号或 Release 标签无法比较，可对照上方版本号判断。"
            case .noRelease:
                return "暂无发布版本。"
            }
        }
        if model.hasLoaded { return "暂无发布版本：AtomGit、Gitee 与 GitHub 当前都没有可用的 Release。" }
        return "尚未检查，点按“检查更新”开始。"
    }

    private var statusPlaceholder: String {
        if model.isLoading { return "检查中…" }
        if model.loadError != nil { return "获取失败，可重试" }
        if model.hasLoaded { return "暂无发布版本" }
        return "尚未检查"
    }

    private func actionErrorSection(_ error: String) -> some View {
        Section {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: model.stagingURL != nil ? "arrow.triangle.2.circlepath" : "exclamationmark.triangle.fill")
                    .foregroundStyle(model.stagingURL != nil ? Tint.blueText : Tint.amberInk)
                Text(verbatim: error)
                    .font(.allo(.footnote))
                    .foregroundStyle(Color(.label))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if model.stagingURL != nil {
                Button { model.retrySave() } label: {
                    Label { Text(verbatim: "重试保存到历史版本") } icon: { Image(systemName: "arrow.clockwise") }
                }
            }
            Button(role: .cancel) { model.actionError = nil } label: {
                Text(verbatim: "知道了").frame(maxWidth: .infinity)
            }
        }
    }

    @ViewBuilder private var noReleaseSection: some View {
        if model.hasLoaded && model.loadError == nil {
            Section {
                Label { Text(verbatim: "AtomGit、Gitee 与 GitHub 目前都没有发布版本。") } icon: { Image(systemName: "tray") }
                    .font(.allo(.subheadline))
                    .foregroundStyle(Color(.label))
                if let summary = model.attemptSummary {
                    Text(verbatim: summary)
                        .font(.allo(.footnote))
                        .foregroundStyle(Color(.secondaryLabel))
                        .fixedSize(horizontal: false, vertical: true)
                }
            } header: {
                Text(verbatim: "暂无可用版本")
            }
        }
    }

    @ViewBuilder private var olderReleasesSection: some View {
        if model.releases.count > 1 {
            Section {
                ForEach(Array(model.releases.dropFirst())) { release in
                    NavigationLink {
                        PokimuseReleaseDetailView(release: release, model: model)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: release.displayName)
                                .font(.allo(.body))
                                .foregroundStyle(Color(.label))
                                .lineLimit(1)
                            Text(verbatim: "版本 \(release.displayVersion) · \(release.source.displayName)")
                                .font(.allo(.footnote))
                                .foregroundStyle(Color(.secondaryLabel))
                        }
                    }
                }
            } header: {
                Text(verbatim: "更早的发布版本")
            }
        }
    }

    // MARK: History

    @ViewBuilder private var historySection: some View {
        Section {
            if model.history.isEmpty {
                Text(verbatim: "还没有下载过安装包。下载的版本会保存在“文件”App › 我的 iPhone › PokiMuse › Updates 中。")
                    .font(.allo(.subheadline))
                    .foregroundStyle(Color(.secondaryLabel))
            } else {
                ForEach(model.history) { update in
                    NavigationLink {
                        PokimuseStoredUpdateDetailView(update: update, model: model)
                    } label: {
                        PokimuseStoredUpdateRow(update: update)
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            model.deleteHistoryItem(update)
                        } label: {
                            Label { Text(verbatim: "删除") } icon: { Image(systemName: "trash") }
                        }
                    }
                }
            }
        } header: {
            HStack {
                Text(verbatim: "历史版本")
                Spacer()
                if !model.history.isEmpty {
                    Text(verbatim: "\(model.history.count) 个")
                        .font(.allo(.footnote))
                        .foregroundStyle(Color(.secondaryLabel))
                }
            }
        } footer: {
            Text(verbatim: "iOS 不允许应用静默覆盖安装自身。重装或回滚时，请在历史版本详情里分享安装包，由全能签重签后安装；这里只保存和分享 IPA，不会修改签名密钥或覆盖当前应用数据。")
                .settingsFooter()
        }
    }

    @ViewBuilder private var policySection: some View {
        Section {
            SettingsRow(title: "下载与校验", symbol: "checkmark.shield",
                        value: "仅 HTTPS · 大小与 SHA-256")
            SettingsRow(title: "断点续传", symbol: "arrow.triangle.2.circlepath",
                        value: "校验 ETag / 总长度")
        } header: {
            Text(verbatim: "更新策略")
        } footer: {
            Text(verbatim: "只从 AtomGit、Gitee、GitHub 及其资产域名（或发布清单明确列出的 HTTPS 域名）下载。安装包先写入临时目录，校验长度和 SHA-256 通过后才移入 Updates 目录；校验失败会丢弃临时文件并提示重试。")
                .settingsFooter()
        }
    }
}

/// The standalone update page: the shared sections in their own List with refresh chrome.
/// Kept for previews and navigation compatibility; Settings › About embeds `PokimuseUpdatesSections`.
struct PokimuseUpdatesView: View {
    @State private var model: PokimuseUpdatesModel
    @Environment(\.scenePhase) private var scenePhase

    @MainActor
    init(model: PokimuseUpdatesModel? = nil) {
        _model = State(initialValue: model ?? PokimuseUpdatesModel())
    }

    var body: some View {
        List {
            PokimuseUpdatesSections(model: model)
        }
        .listStyle(.insetGrouped)
        .navigationTitle(Text(verbatim: "更新中心"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await model.refresh() }
                } label: {
                    if model.isLoading {
                        ProgressView()
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .disabled(model.isLoading)
                .accessibilityLabel(Text(verbatim: "检查更新"))
            }
        }
        .refreshable { await model.refresh() }
        .task {
            if !model.hasLoaded { await model.refresh() }
        }
        .onChange(of: scenePhase) { _, phase in
            // Leaving the foreground pauses the transfer so URLSession resume data is kept.
            if phase == .background { model.pauseDownloadIfNeeded() }
        }
    }
}

// MARK: - Release card

/// A release with its readable notes, asset facts, `BUILD-INFO.json` verification details and the
/// download controls. Used for the newest release inline and for older releases on their own page.
struct PokimuseReleaseCard: View {
    let release: PokimuseRelease
    let model: PokimuseUpdatesModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if release.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(verbatim: "该版本未附带更新说明。")
                    .font(.allo(.subheadline))
                    .foregroundStyle(Color(.secondaryLabel))
            } else {
                PokimuseNotesView(blocks: release.noteBlocks)
            }
            assetsSummary
            buildInfoSection
            downloadControls
            if let stored = model.storedUpdate(for: release) {
                Label {
                    Text(verbatim: "已保存在历史版本：\(stored.fileName)")
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "checkmark.seal.fill")
                }
                .font(.allo(.footnote))
                .foregroundStyle(Tint.greenInk)
            }
        }
        .padding(.vertical, 4)
        .task(id: release.id) {
            await model.loadBuildInfo(for: release)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: release.displayName)
                    .font(.allo(.headline, .semibold))
                    .foregroundStyle(Color(.label))
                Spacer(minLength: 8)
                if release.isPrerelease {
                    Text(verbatim: "预发布")
                        .font(.allo(.caption, .semibold))
                        .foregroundStyle(Tint.amberInk)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Tint.amberSoft, in: .capsule)
                }
            }
            HStack(spacing: 6) {
                Text(verbatim: "版本 \(release.displayVersion)")
                    .font(.allo(.subheadline))
                    .foregroundStyle(Tint.blueText)
                if let date = release.publishedAt {
                    Text(verbatim: "· \(date.formatted(date: .abbreviated, time: .shortened))")
                        .font(.allo(.footnote))
                        .foregroundStyle(Color(.secondaryLabel))
                }
                Text(verbatim: "· \(release.source.displayName)")
                    .font(.allo(.footnote))
                    .foregroundStyle(Color(.secondaryLabel))
            }
        }
    }

    @ViewBuilder private var assetsSummary: some View {
        if let ipa = release.ipaAsset {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "shippingbox")
                    .foregroundStyle(Tint.blueText)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: ipa.name)
                        .font(.allo(.footnote))
                        .foregroundStyle(Color(.label))
                        .lineLimit(2)
                    HStack(spacing: 6) {
                        if let size = ipa.size, size > 0 {
                            Text(verbatim: PokimuseByteText.string(size))
                        }
                        if let digest = PokimuseDownloadExpectation.normalizedSHA256(ipa.digest) {
                            Text(verbatim: "SHA-256 \(digest.prefix(12))…")
                        } else if let digest = PokimuseDownloadExpectation.normalizedSHA256(model.buildInfos[release.id]?.sha256) {
                            Text(verbatim: "SHA-256 \(digest.prefix(12))…")
                        }
                    }
                    .font(.allo(.caption))
                    .foregroundStyle(Color(.secondaryLabel))
                }
            }
        } else {
            Label { Text(verbatim: "该版本未附带 .ipa 安装包") } icon: { Image(systemName: "exclamationmark.triangle") }
                .font(.allo(.footnote))
                .foregroundStyle(Tint.amberInk)
        }
    }

    @ViewBuilder private var buildInfoSection: some View {
        if let info = model.buildInfos[release.id] {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: "构建信息（BUILD-INFO.json）")
                    .font(.allo(.footnote, .semibold))
                    .foregroundStyle(Color(.label))
                if let version = info.version {
                    infoLine("版本", version + (info.build.map { " (\($0))" } ?? ""))
                }
                if let arch = info.arch {
                    infoLine("架构", arch + (info.launcher.map { " · launcher \($0)" } ?? ""))
                }
                if let sha = PokimuseDownloadExpectation.normalizedSHA256(info.sha256) {
                    infoLine("SHA-256", sha, monospaced: true)
                }
                if let builtAt = info.builtAt {
                    infoLine("构建时间", builtAt)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Tint.fill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        } else if model.isLoadingBuildInfo(release) {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(verbatim: "正在读取 BUILD-INFO.json…")
            }
            .font(.allo(.caption))
            .foregroundStyle(Color(.secondaryLabel))
        } else if release.buildInfoAsset != nil, let error = model.buildInfoErrors[release.id] {
            Text(verbatim: error)
                .font(.allo(.caption))
                .foregroundStyle(Tint.amberInk)
        }
    }

    private func infoLine(_ title: String, _ value: String, monospaced: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(verbatim: title)
                .font(.allo(.caption))
                .foregroundStyle(Color(.secondaryLabel))
                .frame(width: 58, alignment: .leading)
            Text(verbatim: value)
                .font(monospaced ? .system(.caption, design: .monospaced) : .allo(.caption))
                .foregroundStyle(Color(.label))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var downloadControls: some View {
        if let ipa = release.ipaAsset {
            if model.downloadSnapshot.assetURL == ipa.downloadURL {
                activeDownloadControls(ipa)
            } else if model.preparingReleaseID == release.id {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(verbatim: "正在获取 BUILD-INFO.json 校验信息…")
                        .font(.allo(.footnote))
                        .foregroundStyle(Color(.secondaryLabel))
                }
            } else {
                startButton(ipa)
            }
        }
    }

    @ViewBuilder private func activeDownloadControls(_ ipa: PokimuseReleaseAsset) -> some View {
        switch model.downloadSnapshot.phase {
        case .downloading:
            downloadingView
        case .paused:
            pausedView
        case .failed(let message):
            failedView(message)
        case .completed:
            completedView
        case .idle:
            startButton(ipa)
        }
    }

    private func startButton(_ ipa: PokimuseReleaseAsset) -> some View {
        Button {
            Task { await model.download(release) }
        } label: {
            Label {
                Text(verbatim: "下载安装包" + (ipa.size.map { "（\(PokimuseByteText.string($0))）" } ?? ""))
            } icon: {
                Image(systemName: "arrow.down.circle.fill")
            }
            .font(.allo(.body, .semibold))
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .tint(Tint.blue)
    }

    private var downloadingView: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let fraction = model.downloadSnapshot.fractionCompleted {
                ProgressView(value: fraction).tint(Tint.blue)
            } else {
                ProgressView().tint(Tint.blue)
            }
            HStack(spacing: 8) {
                Text(verbatim: progressText)
                    .font(.allo(.footnote))
                    .foregroundStyle(Color(.label))
                    .monospacedDigit()
                Spacer(minLength: 8)
                if model.downloadSnapshot.bytesPerSecond > 0 {
                    Text(verbatim: PokimuseByteText.speed(model.downloadSnapshot.bytesPerSecond))
                        .font(.allo(.footnote))
                        .foregroundStyle(Tint.blueText)
                        .monospacedDigit()
                }
            }
            if let remaining = model.downloadSnapshot.remainingSeconds {
                Text(verbatim: "剩余约 \(PokimuseByteText.duration(remaining))")
                    .font(.allo(.caption))
                    .foregroundStyle(Color(.secondaryLabel))
            }
            if let note = model.downloadSnapshot.statusNote {
                Text(verbatim: note)
                    .font(.allo(.caption))
                    .foregroundStyle(Color(.secondaryLabel))
            }
            HStack(spacing: 12) {
                Button { model.pauseDownload() } label: {
                    Label { Text(verbatim: "暂停") } icon: { Image(systemName: "pause.fill") }
                }
                .buttonStyle(.bordered)
                Button(role: .destructive) { model.cancelDownload() } label: {
                    Label { Text(verbatim: "取消") } icon: { Image(systemName: "xmark") }
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private var progressText: String {
        let snapshot = model.downloadSnapshot
        let received = PokimuseByteText.string(snapshot.bytesReceived)
        if let total = snapshot.totalBytes, total > 0 {
            let percent = Int((snapshot.fractionCompleted ?? 0) * 100)
            return "已下载 \(received) / \(PokimuseByteText.string(total))（\(percent)%）"
        }
        return "已下载 \(received)"
    }

    private var pausedView: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let total = model.downloadSnapshot.totalBytes, total > 0 {
                ProgressView(value: model.downloadSnapshot.fractionCompleted ?? 0).tint(Tint.amber)
            }
            Text(verbatim: pausedText)
                .font(.allo(.footnote))
                .foregroundStyle(Color(.label))
            if let note = model.downloadSnapshot.statusNote {
                Text(verbatim: note)
                    .font(.allo(.caption))
                    .foregroundStyle(Color(.secondaryLabel))
            }
            Text(verbatim: model.downloadSnapshot.resumeDataSaved
                 ? "继续时会先校验服务器文件的 ETag / Last-Modified / 总长度；内容变化或不支持 Range 时自动重新下载。"
                 : "没有可用的续传数据，继续时将从零开始下载。")
                .font(.allo(.caption))
                .foregroundStyle(Color(.secondaryLabel))
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                Button { model.resumeDownload() } label: {
                    Label { Text(verbatim: "继续下载") } icon: { Image(systemName: "play.fill") }
                }
                .buttonStyle(.borderedProminent)
                .tint(Tint.blue)
                Button(role: .destructive) { model.cancelDownload() } label: {
                    Label { Text(verbatim: "取消") } icon: { Image(systemName: "xmark") }
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private var pausedText: String {
        let snapshot = model.downloadSnapshot
        var text = "已暂停"
        if snapshot.bytesReceived > 0 {
            text += " · 已下载 \(PokimuseByteText.string(snapshot.bytesReceived))"
        }
        if let total = snapshot.totalBytes, total > 0 {
            text += " / \(PokimuseByteText.string(total))"
        }
        return text
    }

    private func failedView(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                Text(verbatim: message)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
            }
            .font(.allo(.footnote))
            .foregroundStyle(Tint.redInk)
            HStack(spacing: 12) {
                Button { model.retryDownload() } label: {
                    Label { Text(verbatim: "重试") } icon: { Image(systemName: "arrow.clockwise") }
                }
                .buttonStyle(.borderedProminent)
                .tint(Tint.blue)
                Button(role: .destructive) { model.cancelDownload() } label: {
                    Label { Text(verbatim: "取消") } icon: { Image(systemName: "xmark") }
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private var completedView: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                Text(verbatim: "下载完成，正在校验并保存到历史版本…")
            } icon: {
                Image(systemName: "checkmark.circle.fill")
            }
            .font(.allo(.subheadline))
            .foregroundStyle(Tint.greenInk)
            if model.stagingURL != nil {
                HStack(spacing: 12) {
                    Button { model.retrySave() } label: {
                        Label { Text(verbatim: "重试保存到历史版本") } icon: { Image(systemName: "arrow.clockwise") }
                    }
                    .buttonStyle(.bordered)
                    Button(role: .destructive) { model.cancelDownload() } label: {
                        Label { Text(verbatim: "取消") } icon: { Image(systemName: "xmark") }
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
    }
}

/// An older release's page: the same card (notes, verification facts, download controls) plus a
/// link back to the release page when the API provides one.
struct PokimuseReleaseDetailView: View {
    let release: PokimuseRelease
    let model: PokimuseUpdatesModel

    var body: some View {
        List {
            Section {
                PokimuseReleaseCard(release: release, model: model)
            }
            if let url = release.htmlURL {
                Section {
                    Link(destination: url) {
                        Label { Text(verbatim: "在 \(release.source.displayName) 查看发布页") } icon: { Image(systemName: "safari") }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(Text(verbatim: release.displayVersion))
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Release notes

/// Renders parsed release-note blocks with inline Markdown (bold, links, code) per paragraph.
struct PokimuseNotesView: View {
    let blocks: [PokimuseNotesBlock]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { entry in
                blockView(entry.element)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func blockView(_ block: PokimuseNotesBlock) -> some View {
        switch block {
        case .heading(let level, let text):
            Text(inline(text))
                .font(headingFont(level))
                .foregroundStyle(Color(.label))
                .fixedSize(horizontal: false, vertical: true)
        case .paragraph(let text):
            Text(inline(text))
                .font(.allo(.subheadline))
                .foregroundStyle(Color(.label))
                .fixedSize(horizontal: false, vertical: true)
        case .bullet(let text):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: "•")
                    .font(.allo(.subheadline, .semibold))
                    .foregroundStyle(Tint.blueText)
                Text(inline(text))
                    .font(.allo(.subheadline))
                    .foregroundStyle(Color(.label))
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .numbered(let text, let marker):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: marker)
                    .font(.allo(.subheadline, .semibold))
                    .foregroundStyle(Tint.blueText)
                    .monospacedDigit()
                Text(inline(text))
                    .font(.allo(.subheadline))
                    .foregroundStyle(Color(.label))
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .quote(let text):
            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(Tint.blueLine)
                    .frame(width: 3)
                Text(inline(text))
                    .font(.allo(.footnote))
                    .foregroundStyle(Color(.secondaryLabel))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .fixedSize(horizontal: false, vertical: true)
        case .code(let text):
            Text(verbatim: text)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(Color(.label))
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Tint.fill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        case .divider:
            Divider()
        }
    }

    private func headingFont(_ level: Int) -> Font {
        if level <= 1 { return .allo(.title3, .bold) }
        if level == 2 { return .allo(.headline, .semibold) }
        return .allo(.subheadline, .semibold)
    }

    private func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}

// MARK: - History row & formatting

struct PokimuseStoredUpdateRow: View {
    let update: PokimuseStoredUpdate

    var body: some View {
        HStack(spacing: 12) {
            SettingsIcon(symbol: "shippingbox.fill")
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: update.displayTitle)
                    .font(.allo(.body))
                    .foregroundStyle(Color(.label))
                    .lineLimit(1)
                Text(verbatim: update.fileName)
                    .font(.allo(.footnote))
                    .foregroundStyle(Color(.secondaryLabel))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(verbatim: detailLine)
                    .font(.allo(.caption))
                    .foregroundStyle(Color(.secondaryLabel))
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
        }
        .accessibilityElement(children: .combine)
    }

    private var detailLine: String {
        var parts: [String] = [PokimuseByteText.string(update.byteCount)]
        if let source = update.sourceLabel { parts.append(source) }
        parts.append(update.downloadedAt.formatted(date: .abbreviated, time: .shortened))
        return parts.joined(separator: " · ")
    }
}

enum PokimuseByteText {
    static func string(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.isAdaptive = true
        return formatter.string(fromByteCount: max(0, bytes))
    }

    static func speed(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond.isFinite, bytesPerSecond > 0 else { return "0 KB/s" }
        return string(Int64(bytesPerSecond)) + "/s"
    }

    static func duration(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds > 0 else { return "不到 1 秒" }
        let total = Int(seconds.rounded())
        if total < 60 { return "\(max(1, total)) 秒" }
        if total < 3600 { return "\(total / 60) 分 \(total % 60) 秒" }
        return "\(total / 3600) 小时 \(total % 3600 / 60) 分"
    }
}
