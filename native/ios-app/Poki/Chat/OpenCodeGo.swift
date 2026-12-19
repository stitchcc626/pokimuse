// OpenCodeGo.swift — pokimuse
// First-class OpenCode Go support: a one-tap custom-provider preset, the allowance card, and the
// single place where Go requests are pinned to https://opencode.ai without following redirects.
//
// The Go gateway is https://opencode.ai/inference/go. Its model list names, for every model, the
// API it speaks (chat-completions, responses, messages, gemini) and that API's base URL:
// https://opencode.ai/inference/go/v1/models. OpenCodeGoModels reads that list and
// OpenCodeGoRouting turns each model into the pi model for the API it speaks.
import Foundation
import SwiftUI

enum OpenCodeGoPreset { case go }

enum OpenCodeGo {
    /// OpenCode's gateway origin. Every Go request is pinned to this host over HTTPS.
    static let host = "opencode.ai"
    static let origin = "https://opencode.ai"
    static let goRoot = "https://opencode.ai/inference/go"
    static let baseURL = "https://opencode.ai/inference/go/openai/v1"
    static let modelsURL = URL(string: "https://opencode.ai/inference/go/v1/models")!
    static let usageURL = URL(string: "https://opencode.ai/inference/go/v1/usage")!
    /// Go's non-chat model endpoints: System One decisions and OpenAI-compatible embeddings.
    static let systemOneURL = URL(string: "https://opencode.ai/inference/go/systemone/v1/systemone")!
    static let decisionsURL = URL(string: "https://opencode.ai/inference/go/openai/v1/decisions")!
    static let embeddingsURL = URL(string: "https://opencode.ai/inference/go/openai/v1/embeddings")!
    static let defaultModel = "deepseek-v4.1-flash"
    /// The chat models the preset offers before the list is read. Every one is a chat-type model.
    static let suggestedModels = [
        "deepseek-v4.1-flash", "deepseek-v4-pro", "glm-5.3", "kimi-k3", "minimax-m3",
        "gpt-6-luna", "claude-haiku-5-5", "gemini-4-argon",
    ]

    /// The one-tap provider used by Add Provider → OpenCode Go.
    static func provider() -> CustomProvider {
        var provider = CustomProvider()
        provider.name = "OpenCode Go"
        provider.model = defaultModel
        // The preset's first address is the OpenAI-compatible surface: the model list is read from
        // <address>/models and a model pi's catalog does not know has a usable default to fall back on.
        // Each Go model is sent to its own API and address by OpenCodeGoRouting.piModel.
        provider.endpoints = [CustomEndpoint(url: baseURL, api: .chatCompletions, found: .chatCompletions)]
        provider.added = suggestedModels
        return provider
    }

    /// True when the provider is the Go preset: an https address on opencode.ai under /inference/go.
    static func isGo(_ provider: CustomProvider) -> Bool {
        provider.endpoints.contains { endpoint in
            guard let url = URL(string: endpoint.normalized), isTrustedBaseURL(url) else { return false }
            return url.path.contains("/inference/go")
        }
    }

    // MARK: Requests without redirects or leaked credentials

    /// The only origin a Go request may go to: https://opencode.ai (no other host, port, user or
    /// query-embedded credentials), under /inference/go.
    static func isTrusted(_ url: URL) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "https",
              parts.host?.lowercased() == host,
              parts.port == nil || parts.port == 443,
              parts.user == nil, parts.password == nil else { return false }
        return parts.path.hasPrefix("/inference/go")
    }

    static func isTrustedBaseURL(_ url: URL) -> Bool { isTrusted(url) }

    /// A trusted address string with a trailing slash removed, or nil when it is not opencode.ai.
    static func trustedBase(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), isTrusted(url) else { return nil }
        var value = trimmed
        while value.hasSuffix("/") { value.removeLast() }
        return value
    }

    static func isTrustedAddress(_ address: String) -> Bool {
        trustedBase(address) != nil
    }

    /// An Anthropic base address as PiSwift's Messages provider expects it: without a trailing /v1,
    /// which the provider appends itself. Go's model list names it .../anthropic/v1.
    static func anthropicBase(_ raw: String) -> String {
        var value = raw
        while value.hasSuffix("/") { value.removeLast() }
        if value.hasSuffix("/v1") { value.removeLast(3) }
        return value
    }

    /// A Go request: pinned host, Bearer key only for that host, no cookies, no shared cache.
    static func request(_ url: URL, key: String?, method: String = "GET", accept: String = "application/json",
                        timeout: TimeInterval = 30) -> URLRequest? {
        guard isTrusted(url) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.httpShouldHandleCookies = false
        request.setValue(accept, forHTTPHeaderField: "Accept")
        let trimmed = key?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty { request.setValue("Bearer \(trimmed)", forHTTPHeaderField: "Authorization") }
        return request
    }

    /// Refuses every redirect, so a Bearer header can never follow a 3xx to another host.
    final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    /// Sends one pinned Go request. A redirect is an error, not a hop: the key stays where it was sent.
    static func send(_ request: URLRequest, session: URLSession = .shared) async throws -> (Data, HTTPURLResponse) {
        guard isTrusted(request.url ?? URL(string: "about:blank")!) else { throw Failure.untrustedAddress }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request, delegate: NoRedirectDelegate())
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw Failure.network
        }
        guard let http = response as? HTTPURLResponse else { throw Failure.badPayload }
        if (300..<400).contains(http.statusCode) { throw Failure.redirected }
        return (data, http)
    }

    /// Text safe for a log or an error message: never the key, never an Authorization header value.
    static func redacted(_ text: String, key: String?) -> String {
        var value = text
        if let key, key.count >= 6 { value = value.replacingOccurrences(of: key, with: "[redacted]") }
        if let regex = try? NSRegularExpression(pattern: "(?i)(authorization\\s*[:=]\\s*)?bearer\\s+[A-Za-z0-9._~+/=-]+") {
            let range = NSRange(value.startIndex..., in: value)
            value = regex.stringByReplacingMatches(in: value, range: range, withTemplate: "Bearer [redacted]")
        }
        return value
    }

    // MARK: Usage

    struct Meter: Decodable, Equatable {
        var status: String
        var percent: Double
        var resetsAt: String
    }
    struct Meters: Decodable, Equatable {
        var rolling: Meter
        var weekly: Meter
        var monthly: Meter
    }
    struct UsageResponse: Decodable { var usage: Meters }
    struct Usage: Equatable {
        var meters: Meters
        var fetchedAt = Date()
    }

    enum Failure: LocalizedError, Equatable {
        case noKey, untrustedAddress, unauthorized, redirected, notFound, server(Int), badPayload, network
        var errorDescription: String? {
            switch self {
            case .noKey: "Save an OpenCode Go API key first."
            case .untrustedAddress: "Poki only sends an OpenCode key to https://opencode.ai/inference/go."
            case .unauthorized: "OpenCode rejected this key (HTTP 401). Check that it belongs to a Go workspace."
            case .redirected: "OpenCode answered with a redirect. Poki stopped the request instead of forwarding your key."
            case .notFound: "This OpenCode key cannot use that model or path (HTTP 404)."
            case .server(let code): "OpenCode answered HTTP \(code). Try again later."
            case .badPayload: "OpenCode returned an unexpected response."
            case .network: "Could not reach OpenCode. Check the connection and try again."
            }
        }
    }

    /// GET https://opencode.ai/inference/go/v1/usage with the provider's own Keychain key.
    /// The request is pinned to opencode.ai, refuses redirects, and its errors carry no key.
    static func fetchUsage(providerID: UUID) async throws -> Usage {
        guard let key = CustomProviders.key(providerID), !key.isEmpty else { throw Failure.noKey }
        guard let request = request(usageURL, key: key) else { throw Failure.untrustedAddress }
        let data: Data
        let http: HTTPURLResponse
        do { (data, http) = try await send(request) }
        catch let failure as Failure { throw failure }
        catch { throw Failure.network }
        if http.statusCode == 401 || http.statusCode == 403 { throw Failure.unauthorized }
        guard (200..<300).contains(http.statusCode) else { throw Failure.server(http.statusCode) }
        guard let decoded = try? JSONDecoder().decode(UsageResponse.self, from: data) else { throw Failure.badPayload }
        return Usage(meters: decoded.usage)
    }

    static func resetText(_ iso: String) -> String {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        let date = withFraction.date(from: iso) ?? plain.date(from: iso)
        guard let date else { return iso }
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}

/// Shown on the OpenCode Go provider page after a key is saved.
struct OpenCodeGoUsageSection: View {
    let providerID: UUID
    @State private var usage: OpenCodeGo.Usage?
    @State private var failure: String?
    @State private var loading = false

    var body: some View {
        Section {
            if let usage {
                meter("5-hour limit", usage.meters.rolling)
                meter("Weekly limit", usage.meters.weekly)
                meter("Monthly limit", usage.meters.monthly)
                Text("Percentages are the share of the plan allowance used. They are read from OpenCode and are not billed here.")
                    .font(.footnote).foregroundStyle(Color(.secondaryLabel))
            } else if let failure {
                Text(verbatim: failure).font(.footnote).foregroundStyle(Color(.systemRed))
            } else {
                HStack { ProgressView(); Text("Checking your OpenCode Go usage…").foregroundStyle(Color(.secondaryLabel)) }
            }
            Button { Task { await load() } } label: {
                HStack { Text(loading ? "Refreshing…" : "Refresh Usage"); Spacer(); if loading { ProgressView() } }
            }.disabled(loading)
        } header: {
            Text("OpenCode Go Usage").settingsHeader()
        } footer: {
            Text("Go, Go Plus and Go Teams share a 5-hour, weekly and monthly allowance across the models you use. If a limit is reached, OpenCode reports it in the chat reply; switch models or wait for the reset.").settingsFooter()
        }
        .task(id: providerID) { await load() }
    }

    @ViewBuilder private func meter(_ title: String, _ meter: OpenCodeGo.Meter) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack { Text(title); Spacer(); Text(verbatim: "\(Int(meter.percent.rounded()))%").monospacedDigit().foregroundStyle(meter.percent >= 90 ? Color.orange : Color.primary) }
            ProgressView(value: min(max(meter.percent, 0), 100), total: 100)
            Text(verbatim: "Resets \(OpenCodeGo.resetText(meter.resetsAt))") .font(.caption).foregroundStyle(Color(.secondaryLabel))
        }
        .padding(.vertical, 2)
    }

    @MainActor private func load() async {
        guard !loading else { return }
        loading = true
        failure = nil
        do { usage = try await OpenCodeGo.fetchUsage(providerID: providerID) }
        catch { failure = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
        loading = false
    }
}
