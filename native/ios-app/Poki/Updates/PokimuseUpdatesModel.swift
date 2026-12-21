import Foundation
import Observation

/// State and actions behind `PokimuseUpdatesView`: looks up releases (AtomGit first, Gitee then
/// GitHub as fallbacks), reads `BUILD-INFO.json` for verification, downloads an IPA with pause/resume,
/// verifies and stores it in `Documents/Updates`, and exposes the local history.
@MainActor
@Observable
final class PokimuseUpdatesModel {
    let installedVersion: String
    let installedBuild: String
    let service: PokimuseUpdateService
    let library: PokimuseUpdateLibrary
    let downloader: PokimuseIPADownloader
    let buildInfoFetcher: any PokimuseReleaseFetching

    private(set) var releases: [PokimuseRelease] = []
    private(set) var sourceUsed: PokimuseReleaseSource?
    private(set) var attempts: [PokimuseFeedAttempt] = []
    private(set) var isLoading = false
    private(set) var hasLoaded = false
    private(set) var loadError: String?
    private(set) var lastCheckedAt: Date?
    private(set) var history: [PokimuseStoredUpdate] = []
    private(set) var downloadSnapshot = PokimuseDownloadSnapshot()
    private(set) var buildInfos: [String: PokimuseBuildInfo] = [:]
    private(set) var buildInfoErrors: [String: String] = [:]
    private(set) var preparingReleaseID: String?
    /// Error from the last user action (download, save, delete, share) or an update note for it.
    var actionError: String?
    /// A verified staging file that could not be saved yet; the user can retry saving it.
    private(set) var stagingURL: URL?

    private var loadingBuildInfo: Set<String> = []
    private var activeRelease: PokimuseRelease?

    nonisolated static var bundleVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }

    nonisolated static var bundleBuild: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
    }

    init(
        installedVersion: String = PokimuseUpdatesModel.bundleVersion,
        installedBuild: String = PokimuseUpdatesModel.bundleBuild,
        service: PokimuseUpdateService = PokimuseUpdateService(),
        library: PokimuseUpdateLibrary = PokimuseUpdateLibrary(),
        downloader: PokimuseIPADownloader? = nil,
        buildInfoFetcher: any PokimuseReleaseFetching = PokimuseURLSessionFetcher()
    ) {
        self.installedVersion = installedVersion
        self.installedBuild = installedBuild
        self.service = service
        self.library = library
        self.buildInfoFetcher = buildInfoFetcher
        let resolvedDownloader = downloader ?? PokimuseIPADownloader(partialDirectory: library.partialDirectoryURL)
        self.downloader = resolvedDownloader
        resolvedDownloader.onSnapshot = { [weak self] snapshot in
            Task { @MainActor [weak self] in self?.apply(snapshot) }
        }
        self.history = library.storedUpdates()
        resolvedDownloader.restoreSavedSession()
        self.downloadSnapshot = resolvedDownloader.currentSnapshot()
    }

    // MARK: Derived state

    var currentVersionText: String {
        let build = installedBuild.trimmingCharacters(in: .whitespacesAndNewlines)
        return build.isEmpty ? installedVersion : "\(installedVersion) (\(build))"
    }

    var latestRelease: PokimuseRelease? { releases.first }

    func relation(for release: PokimuseRelease) -> PokimuseUpdateRelation {
        PokimuseVersionCompare.relation(
            installedVersion: installedVersion,
            installedBuild: installedBuild,
            release: release,
            releaseBuild: buildInfos[release.id]?.build
        )
    }

    var updateRelation: PokimuseUpdateRelation {
        guard let latest = latestRelease else { return .noRelease }
        return relation(for: latest)
    }

    var hasUpdate: Bool { updateRelation == .updateAvailable }

    var sourceLabel: String? {
        guard let sourceUsed else { return nil }
        switch sourceUsed {
        case .atomgit: return "AtomGit（主源）"
        case .gitee, .github: return "\(sourceUsed.displayName)（备用源）"
        }
    }

    /// One line per attempted feed, shown when all feeds failed or fell back.
    var attemptSummary: String? {
        guard !attempts.isEmpty else { return nil }
        return attempts.map { "\($0.source.displayName)：\($0.outcome.label)" }.joined(separator: "\n")
    }

    var fallbackNotice: String? {
        guard let sourceUsed, sourceUsed != .atomgit, let last = attempts.last else { return nil }
        guard last.source == sourceUsed, case .succeeded = last.outcome else { return nil }
        let failed = attempts.dropLast().filter { attempt in
            if case .succeeded = attempt.outcome { return false }
            return true
        }
        guard !failed.isEmpty else { return nil }
        let lines = failed.map { "\($0.source.displayName) 未返回可用版本（\($0.outcome.label)）" }
        return lines.joined(separator: "；") + "，已切换到 \(sourceUsed.displayName) 备用源。"
    }

    func storedUpdate(for release: PokimuseRelease) -> PokimuseStoredUpdate? {
        history.first { $0.metadata.tag == release.tag && $0.metadata.source == release.source.rawValue }
    }

    // MARK: Release list

    func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        loadError = nil
        defer {
            isLoading = false
            hasLoaded = true
            lastCheckedAt = Date()
        }
        do {
            let result = try await service.fetchReleases()
            releases = result.releases
            sourceUsed = result.sourceUsed
            attempts = result.attempts
            if let active = activeRelease {
                activeRelease = result.releases.first { $0.id == active.id } ?? active
            }
            // Load the newest release's manifest so a same-version build bump is detected right away.
            // Cached manifests for an unchanged release are reused; a different release loads its own.
            if let latest = releases.first, latest.buildInfoAsset != nil {
                await loadBuildInfo(for: latest)
            }
        } catch {
            attempts = (error as? PokimuseUpdateServiceError)?.attempts ?? []
            loadError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    // MARK: BUILD-INFO

    /// Loads `BUILD-INFO.json` from the same release/source as the release it describes.
    func loadBuildInfo(for release: PokimuseRelease) async {
        guard buildInfos[release.id] == nil else { return }
        if loadingBuildInfo.contains(release.id) {
            // Another caller (a card's .task or a download) is already fetching this manifest; wait for it.
            while loadingBuildInfo.contains(release.id) && !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            return
        }
        guard let asset = release.buildInfoAsset else { return }
        guard PokimuseURLPolicy.isAllowed(asset.downloadURL) else {
            buildInfoErrors[release.id] = "BUILD-INFO.json 地址不在允许的 HTTPS 域名内。"
            return
        }
        loadingBuildInfo.insert(release.id)
        defer { loadingBuildInfo.remove(release.id) }
        do {
            let (data, _) = try await buildInfoFetcher.data(from: asset.downloadURL)
            if let info = PokimuseBuildInfo.parse(data) {
                buildInfos[release.id] = info
                buildInfoErrors[release.id] = nil
            } else {
                buildInfoErrors[release.id] = "BUILD-INFO.json 解析失败。"
            }
        } catch {
            buildInfoErrors[release.id] = "BUILD-INFO.json 获取失败：\((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
        }
    }

    func isLoadingBuildInfo(_ release: PokimuseRelease) -> Bool {
        loadingBuildInfo.contains(release.id)
    }

    // MARK: Download

    /// Starts (or continues) the download of a release's IPA. When the release carries a
    /// `BUILD-INFO.json`, it is fetched from the same source first so size and SHA-256 can be
    /// verified when the download completes.
    func download(_ release: PokimuseRelease) async {
        guard let asset = release.ipaAsset else {
            actionError = "该版本没有可下载的 .ipa 安装包。"
            return
        }
        guard PokimuseURLPolicy.isAllowed(asset.downloadURL) else {
            actionError = "安装包下载地址不在允许的 HTTPS 域名内：\(asset.downloadURL.host ?? "未知")"
            return
        }
        // Same-release verification data: fetch BUILD-INFO.json before the package when present.
        if release.buildInfoAsset != nil, buildInfos[release.id] == nil {
            preparingReleaseID = release.id
            actionError = nil
            await loadBuildInfo(for: release)
            // A card's .task may already be fetching the same manifest; wait for it to finish.
            while loadingBuildInfo.contains(release.id) {
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            preparingReleaseID = nil
            guard buildInfos[release.id] != nil else {
                actionError = buildInfoErrors[release.id] ?? "无法获取 BUILD-INFO.json 校验信息，未开始下载。"
                return
            }
        }

        // Integrity gate: at least one trusted SHA-256 must come from the same release/source
        // (the asset's own digest or the same release's BUILD-INFO.json). Otherwise refuse,
        // including before continuing a paused or failed transfer.
        do {
            _ = try PokimuseDownloadPolicy.expectation(asset: asset, buildInfo: buildInfos[release.id])
        } catch {
            actionError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return
        }

        if downloadSnapshot.assetURL == asset.downloadURL {
            switch downloadSnapshot.phase {
            case .downloading:
                return
            case .paused, .failed:
                downloader.retry()
                return
            case .completed:
                return
            case .idle:
                break
            }
        } else if downloadSnapshot.isActive {
            actionError = "已有其他版本正在下载，请先暂停或取消。"
            return
        }

        activeRelease = release
        stagingURL = nil
        actionError = nil
        downloader.start(assetURL: asset.downloadURL, suggestedFileName: asset.name)
    }

    func pauseDownload() { downloader.pause() }
    func resumeDownload() { downloader.resume() }
    func retryDownload() { downloader.retry() }

    func cancelDownload() {
        actionError = nil
        stagingURL = nil
        activeRelease = nil
        downloader.cancel()
    }

    func pauseDownloadIfNeeded() {
        if downloadSnapshot.isActive { downloader.pause() }
    }

    /// Retry saving a verified staging file whose move into Updates failed (for example disk full).
    func retrySave() {
        guard let stagingURL else { return }
        completeTransfer(stagingURL: stagingURL)
    }

    private func apply(_ snapshot: PokimuseDownloadSnapshot) {
        downloadSnapshot = snapshot
        switch snapshot.phase {
        case .completed(let fileURL):
            stagingURL = fileURL
            completeTransfer(stagingURL: fileURL)
        case .idle:
            stagingURL = nil
        default:
            break
        }
    }

    private func completeTransfer(stagingURL: URL) {
        guard let release = activeRelease ?? release(forAssetURL: downloadSnapshot.assetURL),
              let asset = release.ipaAsset else {
            actionError = "找不到已下载安装包对应的版本信息，已丢弃临时文件。"
            self.stagingURL = nil
            activeRelease = nil
            downloader.cancel()
            return
        }
        // Verification data comes only from the same release/source that supplied the download URL.
        let buildInfo = buildInfos[release.id]
        do {
            let expectation = try PokimuseDownloadPolicy.expectation(asset: asset, buildInfo: buildInfo)
            let stored = try library.store(downloadedFileAt: stagingURL, release: release, asset: asset,
                                           buildInfo: buildInfo, expectation: expectation)
            _ = stored
            history = library.storedUpdates()
            actionError = nil
            self.stagingURL = nil
            activeRelease = nil
            downloader.resetAfterCompletion()
        } catch {
            actionError = "保存安装包失败：\((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
        }
    }

    private func release(forAssetURL url: URL?) -> PokimuseRelease? {
        guard let url else { return nil }
        return releases.first { $0.ipaAsset?.downloadURL == url }
    }

    // MARK: History

    func refreshHistory() {
        history = library.storedUpdates()
    }

    /// Resolves a history item to a file that is verified to live directly inside Updates.
    func shareURL(for update: PokimuseStoredUpdate) -> URL? {
        guard let url = library.validatedURL(for: update) else {
            actionError = "安装包不存在或已不在 Updates 目录内。"
            refreshHistory()
            return nil
        }
        return url
    }

    @discardableResult
    func deleteHistoryItem(_ update: PokimuseStoredUpdate) -> Bool {
        guard library.validatedURL(for: update) != nil else {
            actionError = "该文件不在 Updates 目录内，已拒绝删除。"
            refreshHistory()
            return false
        }
        do {
            try library.delete(update)
            refreshHistory()
            actionError = nil
            return true
        } catch {
            actionError = "删除失败：\(error.localizedDescription)"
            return false
        }
    }
}
