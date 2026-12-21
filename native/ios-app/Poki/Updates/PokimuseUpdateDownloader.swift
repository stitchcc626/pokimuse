import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum PokimuseDownloadPhase: Equatable, Sendable {
    case idle
    case downloading
    case paused
    case completed(fileURL: URL)
    case failed(message: String)
}

/// Everything the update centre shows about the current transfer.
struct PokimuseDownloadSnapshot: Equatable, Sendable {
    var phase: PokimuseDownloadPhase = .idle
    var assetURL: URL?
    var suggestedFileName: String?
    var bytesReceived: Int64 = 0
    var totalBytes: Int64?
    var bytesPerSecond: Double = 0
    var resumeDataSaved: Bool = false
    /// Short status such as "正在校验断点…" or "服务器文件已变化，已重新开始下载".
    var statusNote: String?
    var errorMessage: String?

    var fractionCompleted: Double? {
        guard let totalBytes, totalBytes > 0 else { return nil }
        return min(1, max(0, Double(bytesReceived) / Double(totalBytes)))
    }

    var remainingSeconds: TimeInterval? {
        guard let totalBytes, totalBytes > bytesReceived, bytesPerSecond > 1 else { return nil }
        return Double(totalBytes - bytesReceived) / bytesPerSecond
    }

    var isActive: Bool {
        if case .downloading = phase { return true }
        return false
    }
}

enum PokimuseDownloadError: Error, Equatable, LocalizedError {
    case blockedURL(String)
    case invalidResponse
    case httpStatus(Int)
    case blockedRedirect(String)

    var errorDescription: String? {
        switch self {
        case .blockedURL(let host): return "下载地址不在允许的 HTTPS 域名内：\(host)"
        case .invalidResponse: return "下载服务器响应格式异常"
        case .httpStatus(let code): return code == 404 ? "安装包不存在（HTTP 404）" : "下载服务器返回 HTTP \(code)"
        case .blockedRedirect(let host): return "下载被重定向到不受信任的地址：\(host)"
        }
    }
}

/// Downloads an IPA with `URLSessionDownloadTask`: live progress and speed, pause with resume
/// data, resume only when the server still serves the same bytes (ETag / Last-Modified / total
/// length / Range), automatic restart when it does not, and retry after failures.
/// Files are staged in `Updates/.partial`; the model verifies and moves them into the history.
final class PokimuseIPADownloader: NSObject, URLSessionDownloadDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    private let stateLock = NSLock()
    private let partialDirectory: URL
    private var session: URLSession!

    private var task: URLSessionDownloadTask?
    private var activeTaskIdentifier: Int?
    private var expectedAssetURL: URL?
    private var expectedFileName: String?
    private var currentKey: String?
    private var snapshot = PokimuseDownloadSnapshot()

    private var isPausing = false
    private var isResuming = false
    private var isProbing = false
    private var didAutoRestart = false

    private var completedStagingURL: URL?
    private var stagingFailure: String?

    private var lastSampleTime: TimeInterval = 0
    private var lastSampleBytes: Int64 = 0
    private var smoothedSpeed: Double = 0

    private var observedETag: String?
    private var observedLastModified: String?
    private var observedTotalBytes: Int64?
    private var responseChecked = false

    private var onSnapshotStorage: (@Sendable (PokimuseDownloadSnapshot) -> Void)?

    /// Called on the main queue after every state or progress change.
    var onSnapshot: (@Sendable (PokimuseDownloadSnapshot) -> Void)? {
        get {
            stateLock.lock()
            defer { stateLock.unlock() }
            return onSnapshotStorage
        }
        set {
            stateLock.lock()
            onSnapshotStorage = newValue
            stateLock.unlock()
        }
    }

    init(partialDirectory: URL, session: URLSession? = nil) {
        self.partialDirectory = partialDirectory
        super.init()
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.default
            configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            configuration.timeoutIntervalForRequest = 30
            configuration.timeoutIntervalForResource = 60 * 60 * 2
            configuration.httpMaximumConnectionsPerHost = 3
            let queue = OperationQueue()
            queue.maxConcurrentOperationCount = 1
            queue.name = "pokimuse.updates.download"
            self.session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
        }
    }

    deinit {
        session?.invalidateAndCancel()
    }

    // MARK: Public API

    func currentSnapshot() -> PokimuseDownloadSnapshot {
        stateLock.lock()
        defer { stateLock.unlock() }
        return snapshot
    }

    /// Start a download. A paused transfer saved on disk for this asset is probed and resumed.
    func start(assetURL: URL, suggestedFileName: String?) {
        guard hostAllowed(assetURL) else {
            let message = PokimuseDownloadError.blockedURL(assetURL.host ?? assetURL.absoluteString).errorDescription ?? "下载地址不被允许"
            stateLock.lock()
            expectedAssetURL = nil
            expectedFileName = nil
            currentKey = nil
            snapshot = PokimuseDownloadSnapshot(phase: .failed(message: message), assetURL: assetURL,
                                                suggestedFileName: suggestedFileName, errorMessage: message)
            let snap = snapshot
            stateLock.unlock()
            emit(snap)
            return
        }

        let key = Self.key(for: assetURL)
        let savedRecord = loadRecord(key)
        let hasSavedResume = savedRecord != nil && FileManager.default.fileExists(atPath: resumeDataURL(key).path)
        stateLock.lock()
        if snapshot.phase == .downloading { stateLock.unlock(); return }
        let previous = task
        let previousKey = currentKey
        let previousPhase = snapshot.phase
        let discardPrevious: Bool
        switch previousPhase {
        case .paused, .failed, .completed: discardPrevious = previousKey != nil && previousKey != key
        default: discardPrevious = false
        }
        task = nil
        activeTaskIdentifier = nil
        expectedAssetURL = assetURL
        expectedFileName = suggestedFileName
        currentKey = key
        isPausing = false
        isResuming = false
        didAutoRestart = false
        isProbing = hasSavedResume
        completedStagingURL = nil
        stagingFailure = nil
        observedETag = savedRecord?.etag
        observedLastModified = savedRecord?.lastModified
        observedTotalBytes = savedRecord?.totalBytes
        responseChecked = false
        lastSampleTime = 0
        smoothedSpeed = 0
        let initialBytes = hasSavedResume ? (savedRecord?.bytesReceived ?? 0) : 0
        lastSampleBytes = initialBytes
        snapshot = PokimuseDownloadSnapshot(
            phase: .downloading,
            assetURL: assetURL, suggestedFileName: suggestedFileName,
            bytesReceived: initialBytes, totalBytes: hasSavedResume ? savedRecord?.totalBytes : nil,
            bytesPerSecond: 0, resumeDataSaved: hasSavedResume,
            statusNote: hasSavedResume ? "正在校验断点…" : nil, errorMessage: nil
        )
        let snap = snapshot
        stateLock.unlock()

        previous?.cancel()
        if discardPrevious, let previousKey {
            removeSavedResume(previousKey)
            try? FileManager.default.removeItem(at: stagingFileURL(previousKey))
        }
        emit(snap)
        if hasSavedResume {
            Task { [weak self] in await self?.validateResumeAndStart() }
        } else {
            removeSavedResume(key)
            try? FileManager.default.removeItem(at: stagingFileURL(key))
            startTask(assetURL: assetURL, resumeData: nil)
        }
    }

    /// Pause the running transfer, keeping URLSession resume data on disk for a later resume.
    func pause() {
        stateLock.lock()
        guard snapshot.phase == .downloading else { stateLock.unlock(); return }
        if isProbing {
            isProbing = false
            snapshot.phase = .paused
            snapshot.bytesPerSecond = 0
            snapshot.statusNote = nil
            let snap = snapshot
            stateLock.unlock()
            emit(snap)
            return
        }
        guard let task, !isPausing else { stateLock.unlock(); return }
        isPausing = true
        stateLock.unlock()
        task.cancel(byProducingResumeData: { [weak self] data in
            guard let self, let data else { return }
            self.persistResumeDataFromCancel(data)
        })
    }

    /// Continue a paused or failed transfer after re-checking the server validators.
    func resume() {
        stateLock.lock()
        guard let assetURL = expectedAssetURL else { stateLock.unlock(); return }
        let resumable: Bool
        switch snapshot.phase {
        case .paused, .failed: resumable = true
        default: resumable = false
        }
        guard resumable else { stateLock.unlock(); return }
        if !hostAllowed(assetURL) {
            let message = PokimuseDownloadError.blockedURL(assetURL.host ?? assetURL.absoluteString).errorDescription ?? "下载地址不被允许"
            snapshot.phase = .failed(message: message)
            snapshot.errorMessage = message
            let snap = snapshot
            stateLock.unlock()
            emit(snap)
            return
        }
        isPausing = false
        isResuming = false
        isProbing = true
        didAutoRestart = false
        snapshot.phase = .downloading
        snapshot.errorMessage = nil
        snapshot.statusNote = "正在校验续传信息…"
        snapshot.bytesPerSecond = 0
        let snap = snapshot
        stateLock.unlock()
        emit(snap)
        Task { [weak self] in await self?.validateResumeAndStart() }
    }

    /// Retry after a failure: resume when data was kept, otherwise start from zero.
    func retry() {
        stateLock.lock()
        let hasExpected = expectedAssetURL != nil
        let url = expectedAssetURL
        let name = expectedFileName
        stateLock.unlock()
        if hasExpected {
            resume()
        } else if let url {
            start(assetURL: url, suggestedFileName: name)
        }
    }

    /// Abort the transfer and remove its staging and resume files.
    func cancel() {
        stateLock.lock()
        let running = task
        task = nil
        activeTaskIdentifier = nil
        isPausing = false
        isProbing = false
        isResuming = false
        let key = currentKey
        expectedAssetURL = nil
        expectedFileName = nil
        currentKey = nil
        completedStagingURL = nil
        stagingFailure = nil
        snapshot = PokimuseDownloadSnapshot()
        let snap = snapshot
        stateLock.unlock()
        running?.cancel()
        if let key {
            removeSavedResume(key)
            try? FileManager.default.removeItem(at: stagingFileURL(key))
        }
        emit(snap)
    }

    /// Called by the model after the finished staging file was verified and moved into history.
    func resetAfterCompletion() {
        stateLock.lock()
        let key = currentKey
        expectedAssetURL = nil
        expectedFileName = nil
        currentKey = nil
        task = nil
        activeTaskIdentifier = nil
        completedStagingURL = nil
        stagingFailure = nil
        snapshot = PokimuseDownloadSnapshot()
        let snap = snapshot
        stateLock.unlock()
        if let key {
            removeSavedResume(key)
            try? FileManager.default.removeItem(at: stagingFileURL(key))
        }
        emit(snap)
    }

    /// Brings back a transfer paused before the app was last closed, so the user can resume it.
    func restoreSavedSession() {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: partialDirectory.path) else { return }
        for name in names.sorted() where name.hasSuffix(".json") {
            let key = String(name.dropLast(".json".count))
            guard let record = loadRecord(key), let url = URL(string: record.assetURL), hostAllowed(url) else { continue }
            let resumeExists = fm.fileExists(atPath: resumeDataURL(key).path)
            guard resumeExists || record.bytesReceived > 0 else { continue }
            stateLock.lock()
            guard snapshot.phase == .idle else { stateLock.unlock(); return }
            expectedAssetURL = url
            expectedFileName = record.fileName
            currentKey = key
            observedETag = record.etag
            observedLastModified = record.lastModified
            observedTotalBytes = record.totalBytes
            snapshot = PokimuseDownloadSnapshot(
                phase: .paused, assetURL: url, suggestedFileName: record.fileName,
                bytesReceived: record.bytesReceived, totalBytes: record.totalBytes,
                bytesPerSecond: 0, resumeDataSaved: resumeExists,
                statusNote: resumeExists ? "已恢复上次未完成的下载" : "上次下载中断，可重试", errorMessage: nil
            )
            let snap = snapshot
            stateLock.unlock()
            emit(snap)
            return
        }
    }

    // MARK: Resume validation

    /// Synchronous critical section; async methods never touch NSLock directly.
    private func withState<T>(_ body: () -> T) -> T {
        stateLock.lock()
        defer { stateLock.unlock() }
        return body()
    }

    private func validateResumeAndStart() async {
        guard let context = withState({ () -> (assetURL: URL, key: String)? in
            guard isProbing, let assetURL = expectedAssetURL, let key = currentKey else { return nil }
            return (assetURL, key)
        }) else { return }
        let assetURL = context.assetURL
        let key = context.key

        let saved = loadRecord(key)
        let resumeData = try? Data(contentsOf: resumeDataURL(key))

        guard let saved, let resumeData, !resumeData.isEmpty else {
            let proceed = withState { () -> Bool in
                guard isProbing && currentKey == key && snapshot.phase == .downloading else { return false }
                isProbing = false
                isResuming = false
                snapshot.bytesReceived = 0
                snapshot.resumeDataSaved = false
                snapshot.statusNote = nil
                responseChecked = false
                return true
            }
            guard proceed else { return }
            removeSavedResume(key)
            startTask(assetURL: assetURL, resumeData: nil)
            return
        }

        do {
            let probe = try await probe(assetURL)
            let action = withState { () -> Int in
                guard isProbing && currentKey == key && snapshot.phase == .downloading else { return 0 }
                isProbing = false
                responseChecked = false
                if PokimuseResumePolicy.canResume(saved: saved, probe: probe, resumeDataAvailable: true) {
                    isResuming = true
                    observedETag = probe.etag ?? saved.etag
                    observedLastModified = probe.lastModified ?? saved.lastModified
                    observedTotalBytes = probe.totalBytes ?? saved.totalBytes
                    snapshot.totalBytes = observedTotalBytes
                    snapshot.bytesReceived = max(snapshot.bytesReceived, saved.bytesReceived)
                    snapshot.resumeDataSaved = true
                    snapshot.statusNote = nil
                    return 1
                }
                // Server file changed or Range is no longer supported: throw the partial away.
                isResuming = false
                didAutoRestart = true
                snapshot.bytesReceived = 0
                snapshot.totalBytes = probe.totalBytes
                snapshot.resumeDataSaved = false
                snapshot.statusNote = "服务器文件已变化或不支持续传，已重新开始下载"
                return 2
            }
            if action == 1 {
                emit(withState { snapshot })
                startTask(assetURL: assetURL, resumeData: resumeData)
            } else if action == 2 {
                let snap = withState { snapshot }
                removeSavedResume(key)
                try? FileManager.default.removeItem(at: stagingFileURL(key))
                emit(snap)
                startTask(assetURL: assetURL, resumeData: nil)
            }
        } catch {
            let result = withState { () -> PokimuseDownloadSnapshot? in
                guard isProbing && currentKey == key && snapshot.phase == .downloading else { return nil }
                isProbing = false
                isResuming = false
                let message = Self.message(for: error)
                snapshot.phase = .failed(message: message)
                snapshot.errorMessage = message
                snapshot.bytesPerSecond = 0
                snapshot.statusNote = nil
                snapshot.resumeDataSaved = true
                return snapshot
            }
            if let result { emit(result) }
        }
    }

    /// HEAD request: are the bytes still the same and does the server still take Range?
    private func probe(_ assetURL: URL) async throws -> PokimuseProbeResult {
        var request = URLRequest(url: assetURL)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 20
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue("PokiMuse-Updates/0.3.7-alpha (iOS)", forHTTPHeaderField: "User-Agent")
        let (_, response) = try await session.data(for: request, delegate: self)
        guard let http = response as? HTTPURLResponse else { throw PokimuseDownloadError.invalidResponse }
        if (300..<400).contains(http.statusCode) {
            throw PokimuseDownloadError.blockedRedirect(http.url?.host ?? "重定向")
        }
        guard (200..<300).contains(http.statusCode) else { throw PokimuseDownloadError.httpStatus(http.statusCode) }
        var supportsRange: Bool?
        if let acceptRanges = http.value(forHTTPHeaderField: "Accept-Ranges")?.lowercased() {
            if acceptRanges.contains("bytes") { supportsRange = true }
            else if acceptRanges.contains("none") { supportsRange = false }
        }
        var total: Int64?
        if http.expectedContentLength > 0 { total = http.expectedContentLength }
        if let contentRange = http.value(forHTTPHeaderField: "Content-Range"),
           let parsed = Self.totalLength(fromContentRange: contentRange) { total = parsed }
        return PokimuseProbeResult(
            statusCode: http.statusCode,
            etag: http.value(forHTTPHeaderField: "ETag"),
            lastModified: http.value(forHTTPHeaderField: "Last-Modified"),
            totalBytes: total,
            supportsRange: supportsRange
        )
    }

    private func startTask(assetURL: URL, resumeData: Data?) {
        let newTask: URLSessionDownloadTask
        if let resumeData, !resumeData.isEmpty {
            newTask = session.downloadTask(withResumeData: resumeData)
        } else {
            var request = URLRequest(url: assetURL)
            request.timeoutInterval = 60
            request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            request.setValue("PokiMuse-Updates/0.3.7-alpha (iOS)", forHTTPHeaderField: "User-Agent")
            newTask = session.downloadTask(with: request)
        }
        stateLock.lock()
        task = newTask
        activeTaskIdentifier = newTask.taskIdentifier
        guard snapshot.phase == .downloading else {
            stateLock.unlock()
            newTask.cancel()
            return
        }
        lastSampleTime = 0
        lastSampleBytes = snapshot.bytesReceived
        smoothedSpeed = 0
        let snap = snapshot
        stateLock.unlock()
        newTask.resume()
        emit(snap)
    }

    // MARK: URLSession delegate

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        guard let url = request.url, hostAllowed(url) else { return nil }
        return request
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        stateLock.lock()
        guard downloadTask.taskIdentifier == activeTaskIdentifier else { stateLock.unlock(); return }

        if !responseChecked, let http = downloadTask.response as? HTTPURLResponse {
            responseChecked = true
            let etag = http.value(forHTTPHeaderField: "ETag")
            let lastModified = http.value(forHTTPHeaderField: "Last-Modified")
            let contentRange = http.value(forHTTPHeaderField: "Content-Range")
            let responseTotal = contentRange.flatMap { Self.totalLength(fromContentRange: $0) }
            let contentLength = http.expectedContentLength
            if isResuming {
                let validatorMismatch = Self.validatorChanged(
                    savedETag: observedETag, savedLastModified: observedLastModified,
                    responseETag: etag, responseLastModified: lastModified
                )
                var totalMismatch = false
                if let expected = observedTotalBytes, expected > 0, let got = responseTotal, got != expected {
                    totalMismatch = true
                }
                if validatorMismatch || totalMismatch || http.statusCode != 206 {
                    // The server no longer serves the same bytes: cancel and restart once from zero.
                    let staleTask = downloadTask
                    let restartURL = expectedAssetURL
                    let restartKey = currentKey
                    isResuming = false
                    isPausing = false
                    activeTaskIdentifier = nil
                    task = nil
                    if let restartKey { removeSavedResume(restartKey) }
                    snapshot.bytesReceived = 0
                    snapshot.totalBytes = responseTotal
                    snapshot.resumeDataSaved = false
                    snapshot.bytesPerSecond = 0
                    snapshot.statusNote = "服务器文件已变化，已重新开始下载"
                    responseChecked = false
                    lastSampleTime = 0
                    lastSampleBytes = 0
                    smoothedSpeed = 0
                    observedETag = nil
                    observedLastModified = nil
                    observedTotalBytes = nil
                    let snap = snapshot
                    stateLock.unlock()
                    staleTask.cancel()
                    emit(snap)
                    if let restartURL, let restartKey {
                        try? FileManager.default.removeItem(at: stagingFileURL(restartKey))
                        startTask(assetURL: restartURL, resumeData: nil)
                    }
                    return
                }
                if let responseTotal {
                    observedTotalBytes = responseTotal
                    snapshot.totalBytes = responseTotal
                } else if snapshot.totalBytes == nil, contentLength > 0 {
                    snapshot.totalBytes = snapshot.bytesReceived + contentLength
                }
                if let etag { observedETag = etag }
                if let lastModified { observedLastModified = lastModified }
            } else {
                if let etag { observedETag = etag }
                if let lastModified { observedLastModified = lastModified }
                if http.statusCode == 200 {
                    observedTotalBytes = responseTotal ?? (contentLength > 0 ? contentLength : nil)
                    snapshot.totalBytes = observedTotalBytes
                }
            }
        }

        let now = Date().timeIntervalSinceReferenceDate
        if lastSampleTime == 0 {
            lastSampleTime = now
            lastSampleBytes = totalBytesWritten
            smoothedSpeed = 0
        } else {
            let elapsed = now - lastSampleTime
            if elapsed >= 0.35 {
                let instant = Double(max(0, totalBytesWritten - lastSampleBytes)) / elapsed
                smoothedSpeed = smoothedSpeed == 0 ? instant : smoothedSpeed * 0.65 + instant * 0.35
                lastSampleTime = now
                lastSampleBytes = totalBytesWritten
            }
        }
        snapshot.bytesReceived = totalBytesWritten
        if totalBytesExpectedToWrite > 0, !isResuming || snapshot.totalBytes == nil {
            snapshot.totalBytes = totalBytesExpectedToWrite
        }
        snapshot.bytesPerSecond = smoothedSpeed
        snapshot.phase = .downloading
        snapshot.statusNote = nil
        let snap = snapshot
        stateLock.unlock()
        emit(snap)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        stateLock.lock()
        guard downloadTask.taskIdentifier == activeTaskIdentifier, let key = currentKey else { stateLock.unlock(); return }
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            stagingFailure = (300..<400).contains(http.statusCode)
                ? "下载被重定向到不受信任的地址"
                : "下载服务器返回 HTTP \(http.statusCode)"
            completedStagingURL = nil
            stateLock.unlock()
            return
        }
        let destination = stagingFileURL(key)
        stateLock.unlock()

        let fm = FileManager.default
        do {
            try fm.createDirectory(at: partialDirectory, withIntermediateDirectories: true)
            try? fm.removeItem(at: destination)
            try fm.moveItem(at: location, to: destination)
            stateLock.lock()
            completedStagingURL = destination
            stagingFailure = nil
            stateLock.unlock()
        } catch {
            stateLock.lock()
            completedStagingURL = nil
            stagingFailure = "无法保存临时安装包：\(error.localizedDescription)"
            stateLock.unlock()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        stateLock.lock()
        guard task.taskIdentifier == activeTaskIdentifier else { stateLock.unlock(); return }
        activeTaskIdentifier = nil
        self.task = nil
        let pausing = isPausing
        let resuming = isResuming
        let restarted = didAutoRestart
        let completedFile = completedStagingURL
        let failure = stagingFailure
        let assetURL = expectedAssetURL
        let key = currentKey
        let fileName = expectedFileName
        let bytesReceived = snapshot.bytesReceived
        let totalBytes = snapshot.totalBytes ?? observedTotalBytes
        let etag = observedETag
        let lastModified = observedLastModified
        isPausing = false
        isResuming = false
        stateLock.unlock()

        if let error {
            // Same key as Foundation's NSURLSessionDownloadTaskResumeData constant.
            let resumeData = (error as NSError).userInfo["NSURLSessionDownloadTaskResumeData"] as? Data
            if pausing {
                var saved = false
                if let resumeData, let key { saved = saveResumeData(resumeData, key: key) }
                if let key, saved || FileManager.default.fileExists(atPath: resumeDataURL(key).path) {
                    let record = PokimuseResumeRecord(
                        assetURL: assetURL?.absoluteString ?? "", fileName: fileName, etag: etag,
                        lastModified: lastModified, totalBytes: totalBytes, bytesReceived: bytesReceived, savedAt: Date()
                    )
                    saveRecord(record, key: key)
                }
                let hasSaved = key.map { FileManager.default.fileExists(atPath: resumeDataURL($0).path) } ?? false
                stateLock.lock()
                snapshot.phase = .paused
                snapshot.bytesPerSecond = 0
                snapshot.statusNote = hasSaved ? nil : "已暂停，继续时将从零开始"
                snapshot.errorMessage = nil
                snapshot.resumeDataSaved = hasSaved
                let snap = snapshot
                stateLock.unlock()
                emit(snap)
                return
            }
            if resuming, resumeData == nil, !restarted, let assetURL, let key {
                // URLSession rejected the resume data: start over from zero once.
                removeSavedResume(key)
                try? FileManager.default.removeItem(at: stagingFileURL(key))
                stateLock.lock()
                isResuming = false
                didAutoRestart = true
                responseChecked = false
                observedETag = nil
                observedLastModified = nil
                observedTotalBytes = nil
                snapshot.phase = .downloading
                snapshot.bytesReceived = 0
                snapshot.totalBytes = nil
                snapshot.bytesPerSecond = 0
                snapshot.resumeDataSaved = false
                snapshot.statusNote = "续传校验失败，正在重新下载"
                snapshot.errorMessage = nil
                lastSampleTime = 0
                lastSampleBytes = 0
                smoothedSpeed = 0
                let snap = snapshot
                stateLock.unlock()
                emit(snap)
                startTask(assetURL: assetURL, resumeData: nil)
                return
            }
            // Ordinary failure: keep resume data so Retry continues from where it stopped.
            var saved = false
            if let resumeData, let key { saved = saveResumeData(resumeData, key: key) }
            let hasResume = key.map { FileManager.default.fileExists(atPath: resumeDataURL($0).path) } ?? false
            if let key, hasResume {
                let record = PokimuseResumeRecord(
                    assetURL: assetURL?.absoluteString ?? "", fileName: fileName, etag: etag,
                    lastModified: lastModified, totalBytes: totalBytes, bytesReceived: bytesReceived, savedAt: Date()
                )
                saveRecord(record, key: key)
            }
            let message = Self.message(for: error)
            stateLock.lock()
            snapshot.phase = .failed(message: message)
            snapshot.errorMessage = message
            snapshot.bytesPerSecond = 0
            snapshot.statusNote = nil
            snapshot.resumeDataSaved = hasResume || saved
            let snap = snapshot
            stateLock.unlock()
            emit(snap)
            return
        }

        if let failure {
            stateLock.lock()
            snapshot.phase = .failed(message: failure)
            snapshot.errorMessage = failure
            snapshot.bytesPerSecond = 0
            snapshot.statusNote = nil
            let snap = snapshot
            stateLock.unlock()
            emit(snap)
            return
        }

        guard let completedFile else {
            let message = "下载完成但临时文件丢失"
            stateLock.lock()
            snapshot.phase = .failed(message: message)
            snapshot.errorMessage = message
            snapshot.bytesPerSecond = 0
            snapshot.statusNote = nil
            let snap = snapshot
            stateLock.unlock()
            emit(snap)
            return
        }

        if let key { removeSavedResume(key) }
        stateLock.lock()
        snapshot.phase = .completed(fileURL: completedFile)
        if let totalBytes, totalBytes > 0 {
            snapshot.totalBytes = totalBytes
            snapshot.bytesReceived = totalBytes
        }
        snapshot.bytesPerSecond = 0
        snapshot.statusNote = nil
        snapshot.errorMessage = nil
        snapshot.resumeDataSaved = false
        let snap = snapshot
        stateLock.unlock()
        emit(snap)
    }

    // MARK: Helpers

    private func hostAllowed(_ url: URL) -> Bool {
        // Fixed https allowlist only: AtomGit/Gitee/GitHub and their release-asset hosts.
        PokimuseURLPolicy.isAllowed(url)
    }

    private func emit(_ snapshot: PokimuseDownloadSnapshot) {
        let callback = onSnapshot
        DispatchQueue.main.async { callback?(snapshot) }
    }

    private func persistResumeDataFromCancel(_ data: Data) {
        stateLock.lock()
        let key = currentKey
        stateLock.unlock()
        guard let key else { return }
        let saved = saveResumeData(data, key: key)
        guard saved else { return }
        stateLock.lock()
        if snapshot.phase == .paused, let assetURL = expectedAssetURL {
            let record = PokimuseResumeRecord(
                assetURL: assetURL.absoluteString, fileName: expectedFileName, etag: observedETag,
                lastModified: observedLastModified, totalBytes: observedTotalBytes ?? snapshot.totalBytes,
                bytesReceived: snapshot.bytesReceived, savedAt: Date()
            )
            saveRecord(record, key: key)
            snapshot.resumeDataSaved = true
            snapshot.statusNote = nil
            let snap = snapshot
            stateLock.unlock()
            emit(snap)
            return
        }
        stateLock.unlock()
    }

    private func saveResumeData(_ data: Data, key: String) -> Bool {
        do {
            try FileManager.default.createDirectory(at: partialDirectory, withIntermediateDirectories: true)
            try data.write(to: resumeDataURL(key), options: .atomic)
            return true
        } catch {
            return false
        }
    }

    private func saveRecord(_ record: PokimuseResumeRecord, key: String) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(record) else { return }
        try? FileManager.default.createDirectory(at: partialDirectory, withIntermediateDirectories: true)
        try? data.write(to: recordURL(key), options: .atomic)
    }

    private func loadRecord(_ key: String) -> PokimuseResumeRecord? {
        guard let data = try? Data(contentsOf: recordURL(key)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(PokimuseResumeRecord.self, from: data)
    }

    private func removeSavedResume(_ key: String) {
        let fm = FileManager.default
        try? fm.removeItem(at: resumeDataURL(key))
        try? fm.removeItem(at: recordURL(key))
    }

    private func resumeDataURL(_ key: String) -> URL {
        partialDirectory.appendingPathComponent("\(key).resume", isDirectory: false)
    }

    private func recordURL(_ key: String) -> URL {
        partialDirectory.appendingPathComponent("\(key).json", isDirectory: false)
    }

    private func stagingFileURL(_ key: String) -> URL {
        partialDirectory.appendingPathComponent("\(key).download", isDirectory: false)
    }

    static func key(for assetURL: URL) -> String {
        let name = PokimuseUpdateFileNaming.sanitized(assetURL.lastPathComponent, fallback: "payload")
        return "\(name)-\(fnv1aHex(assetURL.absoluteString))"
    }

    static func fnv1aHex(_ text: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(hash, radix: 16)
    }

    static func totalLength(fromContentRange header: String) -> Int64? {
        guard let slash = header.lastIndex(of: "/") else { return nil }
        let total = header[header.index(after: slash)...].trimmingCharacters(in: .whitespaces)
        if total == "*" { return nil }
        return Int64(total)
    }

    static func validatorChanged(savedETag: String?, savedLastModified: String?, responseETag: String?, responseLastModified: String?) -> Bool {
        if let saved = PokimuseResumePolicy.normalizedValidator(savedETag),
           let current = PokimuseResumePolicy.normalizedValidator(responseETag), saved != current { return true }
        if let saved = savedLastModified?.trimmingCharacters(in: .whitespacesAndNewlines),
           let current = responseLastModified?.trimmingCharacters(in: .whitespacesAndNewlines),
           !saved.isEmpty, !current.isEmpty, saved != current { return true }
        return false
    }

    static func message(for error: Error) -> String {
        if let downloadError = error as? PokimuseDownloadError {
            return downloadError.errorDescription ?? "下载失败"
        }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            switch ns.code {
            case NSURLErrorNotConnectedToInternet: return "网络不可用，请检查连接后重试"
            case NSURLErrorTimedOut: return "网络超时，请稍后重试"
            case NSURLErrorNetworkConnectionLost: return "网络连接中断，可重试续传"
            case NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost: return "无法连接下载服务器，请检查网络或稍后重试"
            case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateUntrusted,
                 NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateNotYetValid,
                 NSURLErrorServerCertificateHasUnknownRoot:
                return "HTTPS 证书校验失败，已停止下载"
            case NSURLErrorCancelled: return "下载已取消"
            default: break
            }
        }
        return "下载失败：\(error.localizedDescription)"
    }
}
