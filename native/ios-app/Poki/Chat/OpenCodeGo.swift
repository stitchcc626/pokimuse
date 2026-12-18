// OpenCodeGo.swift — pokimuse
// First-class OpenCode Go support for the base URL and usage API added in 0.0.1-beta.
// Poki's custom-provider stack already sends x-opencode-session to opencode.ai; this file makes
// the Go plan a one-tap preset and shows the rolling / weekly / monthly allowance on the provider page.
import Foundation
import SwiftUI

enum OpenCodeGoPreset { case go }

enum OpenCodeGo {
    static let baseURL = "https://opencode.ai/inference/go/openai/v1"
    static let usageURL = URL(string: "https://opencode.ai/inference/go/v1/usage")!
    static let defaultModel = "deepseek-v4.1-flash"
    static let suggestedModels = ["deepseek-v4.1-flash", "glm-5.3", "kimi-k3", "minimax-m3", "gpt-6-luna"]

    /// The one-tap provider used by Add Provider → OpenCode Go.
    static func provider() -> CustomProvider {
        var provider = CustomProvider()
        provider.name = "OpenCode Go"
        provider.model = defaultModel
        provider.endpoints = [CustomEndpoint(url: baseURL, api: .chatCompletions, found: .chatCompletions)]
        provider.added = suggestedModels
        return provider
    }

    /// True when any configured address is the Go inference gateway.
    static func isGo(_ provider: CustomProvider) -> Bool {
        provider.endpoints.contains { endpoint in
            guard let url = URLComponents(string: endpoint.normalized),
                  let host = url.host?.lowercased() else { return false }
            return (host == "opencode.ai" || host.hasSuffix(".opencode.ai")) && url.path.contains("/inference/go")
        }
    }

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

    enum Failure: LocalizedError {
        case noKey, unauthorized, server(Int), badPayload
        var errorDescription: String? {
            switch self {
            case .noKey: return "Save an OpenCode Go API key first."
            case .unauthorized: return "OpenCode rejected this key (HTTP 401). Check that it belongs to a Go workspace."
            case .server(let code): return "OpenCode usage API answered HTTP \(code)."
            case .badPayload: return "OpenCode returned an unexpected usage response."
            }
        }
    }

    /// GET https://opencode.ai/inference/go/v1/usage with the provider's own Keychain key.
    static func fetchUsage(providerID: UUID) async throws -> Usage {
        guard let key = CustomProviders.key(providerID), !key.isEmpty else { throw Failure.noKey }
        var request = URLRequest(url: usageURL)
        request.httpMethod = "GET"
        request.timeoutInterval = 30
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw Failure.badPayload }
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
