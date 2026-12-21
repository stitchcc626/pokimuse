import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One release feed. AtomGit is the primary source; Gitee and GitHub are the fallbacks.
struct PokimuseReleaseFeed: Equatable, Sendable {
    let source: PokimuseReleaseSource
    let url: URL
}

enum PokimuseReleaseFetchDefaults {
    static let atomgitReleasesURL = URL(string: "https://api.atomgit.com/api/v5/repos/stitchxin/pokimuse/releases?per_page=100")!
    static let giteeReleasesURL = URL(string: "https://gitee.com/api/v5/repos/stitchxin/pokimuse/releases")!
    static let githubReleasesURL = URL(string: "https://api.github.com/repos/stitchcc626/pokimuse/releases")!

    /// AtomGit first, then Gitee, then GitHub. Every URL is https on a trusted host.
    static let feeds: [PokimuseReleaseFeed] = [
        PokimuseReleaseFeed(source: .atomgit, url: atomgitReleasesURL),
        PokimuseReleaseFeed(source: .gitee, url: giteeReleasesURL),
        PokimuseReleaseFeed(source: .github, url: githubReleasesURL),
    ]
}

/// Why a feed did not produce a release list. Network, HTTP (404 and friends) and parse errors
/// stay distinct in the diagnostics, and every one of them falls through to the next feed.
enum PokimuseFeedOutcome: Equatable, Sendable {
    case succeeded(count: Int)
    case empty
    case httpError(statusCode: Int)
    case networkError(String)
    case parseError(String)
    case blockedURL(String)

    var label: String {
        switch self {
        case .succeeded(let count): return "成功（\(count) 个版本）"
        case .empty: return "返回空列表"
        case .httpError(let code): return code == 404 ? "资源不存在（HTTP 404）" : "HTTP \(code)"
        case .networkError(let message): return "网络错误：\(message)"
        case .parseError(let message): return "解析错误：\(message)"
        case .blockedURL(let host): return "地址被拦截：\(host)"
        }
    }

    /// Anything short of a non-empty release list moves on to the next feed.
    var shouldFallback: Bool {
        switch self {
        case .succeeded: return false
        case .empty, .httpError, .networkError, .parseError, .blockedURL: return true
        }
    }
}

struct PokimuseFeedAttempt: Equatable, Sendable {
    let source: PokimuseReleaseSource
    let url: URL
    let outcome: PokimuseFeedOutcome
}

struct PokimuseReleaseFetchResult: Equatable, Sendable {
    let releases: [PokimuseRelease]
    /// The feed that produced `releases` (for an empty list: the last feed that answered successfully).
    let sourceUsed: PokimuseReleaseSource?
    let attempts: [PokimuseFeedAttempt]

    var latest: PokimuseRelease? { releases.first }
}

enum PokimuseUpdateServiceError: Error, Equatable, LocalizedError {
    case allFeedsFailed([PokimuseFeedAttempt])

    var attempts: [PokimuseFeedAttempt] {
        switch self {
        case .allFeedsFailed(let attempts): return attempts
        }
    }

    var errorDescription: String? {
        let detail = attempts.map { "\($0.source.displayName)：\($0.outcome.label)" }.joined(separator: "；")
        return detail.isEmpty ? "未能获取发布信息" : "AtomGit、Gitee 与 GitHub 均未能获取发布信息（\(detail)）"
    }
}

// MARK: - Fetcher

enum PokimuseFetchError: Error, Equatable, LocalizedError {
    case invalidURL(String)
    case blockedHost(String)
    case invalidResponse
    case httpStatus(Int)
    case transport(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL(let value): return "无效地址：\(value)"
        case .blockedHost(let host): return "不在允许的 HTTPS 域名内：\(host)"
        case .invalidResponse: return "服务器响应格式异常"
        case .httpStatus(let code): return code == 404 ? "资源不存在（HTTP 404）" : "服务器返回 HTTP \(code)"
        case .transport(let message): return "网络错误：\(message)"
        }
    }
}

protocol PokimuseReleaseFetching: Sendable {
    func data(from url: URL) async throws -> (Data, HTTPURLResponse)
}

/// Refuses to follow a redirect that leaves https or the fixed trusted host set.
final class PokimuseRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        guard PokimuseURLPolicy.isAllowed(request.url) else { return nil }
        return request
    }
}

final class PokimuseURLSessionFetcher: PokimuseReleaseFetching, @unchecked Sendable {
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func data(from url: URL) async throws -> (Data, HTTPURLResponse) {
        guard PokimuseURLPolicy.isAllowed(url) else {
            throw PokimuseFetchError.blockedHost(url.host ?? url.absoluteString)
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("PokiMuse-Updates/0.3.7-alpha (iOS)", forHTTPHeaderField: "User-Agent")
        let guardDelegate = PokimuseRedirectGuard()
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request, delegate: guardDelegate)
        } catch let error as URLError {
            throw PokimuseFetchError.transport(error.localizedDescription)
        } catch {
            throw PokimuseFetchError.transport(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else { throw PokimuseFetchError.invalidResponse }
        if (300..<400).contains(http.statusCode) {
            throw PokimuseFetchError.blockedHost(http.url?.host ?? "重定向被拦截")
        }
        guard (200..<300).contains(http.statusCode) else { throw PokimuseFetchError.httpStatus(http.statusCode) }
        return (data, http)
    }
}

// MARK: - Service

/// Fetches the release list: AtomGit first, then Gitee, then GitHub; on an empty list, a network
/// error, an HTTP error (including 404) or a parse error, falls back to the next feed. Releases
/// keep the identity of the feed they came from, so download URLs and verification data never mix across sources.
final class PokimuseUpdateService: Sendable {
    let feeds: [PokimuseReleaseFeed]
    let fetcher: any PokimuseReleaseFetching

    init(
        feeds: [PokimuseReleaseFeed] = PokimuseReleaseFetchDefaults.feeds,
        fetcher: any PokimuseReleaseFetching = PokimuseURLSessionFetcher()
    ) {
        self.feeds = feeds
        self.fetcher = fetcher
    }

    func fetchReleases() async throws -> PokimuseReleaseFetchResult {
        var attempts: [PokimuseFeedAttempt] = []
        var emptySuccess: (source: PokimuseReleaseSource, url: URL)?

        for feed in feeds {
            guard PokimuseURLPolicy.isAllowed(feed.url) else {
                attempts.append(PokimuseFeedAttempt(source: feed.source, url: feed.url,
                                                   outcome: .blockedURL(feed.url.host ?? feed.url.absoluteString)))
                continue
            }
            do {
                let (data, _) = try await fetcher.data(from: feed.url)
                do {
                    let releases = try PokimuseReleaseParser.parse(data, source: feed.source)
                    guard !releases.isEmpty else {
                        attempts.append(PokimuseFeedAttempt(source: feed.source, url: feed.url, outcome: .empty))
                        emptySuccess = (feed.source, feed.url)
                        continue
                    }
                    attempts.append(PokimuseFeedAttempt(source: feed.source, url: feed.url, outcome: .succeeded(count: releases.count)))
                    return PokimuseReleaseFetchResult(releases: releases, sourceUsed: feed.source, attempts: attempts)
                } catch {
                    let message = (error as? PokimuseReleaseParseError)?.errorDescription ?? "发布信息解析失败"
                    attempts.append(PokimuseFeedAttempt(source: feed.source, url: feed.url, outcome: .parseError(message)))
                }
            } catch {
                attempts.append(PokimuseFeedAttempt(source: feed.source, url: feed.url, outcome: Self.outcome(for: error)))
            }
        }

        if let emptySuccess {
            return PokimuseReleaseFetchResult(releases: [], sourceUsed: emptySuccess.source, attempts: attempts)
        }
        throw PokimuseUpdateServiceError.allFeedsFailed(attempts)
    }

    static func outcome(for error: Error) -> PokimuseFeedOutcome {
        if let fetch = error as? PokimuseFetchError {
            switch fetch {
            case .httpStatus(let code): return .httpError(statusCode: code)
            case .blockedHost(let host): return .blockedURL(host)
            case .transport(let message): return .networkError(message)
            case .invalidResponse, .invalidURL: return .networkError(fetch.errorDescription ?? "响应异常")
            }
        }
        if let urlError = error as? URLError { return .networkError(urlError.localizedDescription) }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain { return .networkError(ns.localizedDescription) }
        return .networkError(error.localizedDescription)
    }
}
