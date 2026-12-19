import Foundation

/// Token counts for one model response or a session total.
/// `input` excludes cached prompt tokens, matching PiSwift's `Usage`; `totalTokens` is the sum.
public struct TokenUsage: Codable, Equatable, Sendable {
    public var input: Int
    public var output: Int
    public var reasoning: Int
    public var cacheRead: Int
    public var cacheWrite: Int

    public init(input: Int = 0, output: Int = 0, reasoning: Int = 0, cacheRead: Int = 0, cacheWrite: Int = 0) {
        self.input = max(0, input)
        self.output = max(0, output)
        self.reasoning = max(0, reasoning)
        self.cacheRead = max(0, cacheRead)
        self.cacheWrite = max(0, cacheWrite)
    }

    public static let zero = TokenUsage()

    /// All billed-style tokens: input + output + cache read + cache write. Reasoning is a subset of output.
    public var totalTokens: Int { input + output + cacheRead + cacheWrite }
    /// Prompt-side tokens: fresh input + cache read + cache write.
    public var promptTokens: Int { input + cacheRead + cacheWrite }
    public var isEmpty: Bool { totalTokens == 0 }

    public static func + (lhs: TokenUsage, rhs: TokenUsage) -> TokenUsage {
        TokenUsage(input: lhs.input + rhs.input,
                   output: lhs.output + rhs.output,
                   reasoning: lhs.reasoning + rhs.reasoning,
                   cacheRead: lhs.cacheRead + rhs.cacheRead,
                   cacheWrite: lhs.cacheWrite + rhs.cacheWrite)
    }

    public static func += (lhs: inout TokenUsage, rhs: TokenUsage) {
        lhs = lhs + rhs
    }
}

/// Where a token figure came from. Estimates are display-only and never billing.
public enum UsageSource: String, Codable, Equatable, Sendable {
    case provider
    case estimated

    public var label: String {
        switch self {
        case .provider: return "服务端用量"
        case .estimated: return "估算"
        }
    }

    public var detail: String {
        switch self {
        case .provider: return "服务端用量"
        case .estimated: return "估算（仅供参考，不是计费数据）"
        }
    }
}

/// One model call's usage report, before it becomes a stored `UsageRecord`.
public struct ModelUsageReport: Equatable, Sendable {
    public var usage: TokenUsage
    public var source: UsageSource
    public var contextTokens: Int
    public var model: String
    public var provider: String
    public var contextWindow: Int?

    public init(usage: TokenUsage, source: UsageSource, contextTokens: Int, model: String = "", provider: String = "", contextWindow: Int? = nil) {
        self.usage = usage
        self.source = source
        self.contextTokens = max(0, contextTokens)
        self.model = model
        self.provider = provider
        self.contextWindow = contextWindow
    }
}

/// Cheap, deterministic token estimate for text and transcripts when a provider gives no usage.
/// ASCII averages about four characters per token; CJK and other non-ASCII characters about 1.5.
public enum TokenEstimator {
    public static func tokens(in text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        var ascii = 0
        var wide = 0
        for scalar in text.unicodeScalars {
            if scalar.isASCII { ascii += 1 } else { wide += 1 }
        }
        let asciiTokens = (ascii + 3) / 4
        let wideTokens = (wide * 2 + 2) / 3
        return max(1, asciiTokens + wideTokens)
    }

    public static func tokens(role: ContextRole, text: String) -> Int {
        4 + tokens(in: text)
    }

    public static func contextTokens(messages: [ContextMessage]) -> Int {
        messages.reduce(0) { $0 + tokens(role: $1.role, text: $1.text) }
    }
}

/// One assistant response's usage record in a conversation.
public struct UsageRecord: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var at: Date
    public var model: String
    public var provider: String
    public var usage: TokenUsage
    public var source: UsageSource
    /// Estimated or reported prompt + completion size at this call (used for the context bar).
    public var contextTokens: Int
    public var contextLimit: Int

    public init(id: String = UUID().uuidString, at: Date = Date(), model: String = "", provider: String = "", usage: TokenUsage, source: UsageSource, contextTokens: Int = 0, contextLimit: Int = 0) {
        self.id = id
        self.at = at
        self.model = model
        self.provider = provider
        self.usage = usage
        self.source = source
        self.contextTokens = max(0, contextTokens)
        self.contextLimit = max(0, contextLimit)
    }
}

/// Per-session usage ledger. Provider-reported and estimated totals stay separate so an estimate is
/// never presented as billed usage.
public struct SessionUsage: Codable, Equatable, Sendable {
    public static let maxRecords = 500

    public var records: [UsageRecord] = []
    public var providerTotal: TokenUsage = .zero
    public var estimatedTotal: TokenUsage = .zero
    public var lastContextTokens: Int = 0
    public var lastContextLimit: Int = 0
    public var peakContextTokens: Int = 0
    /// Where the current context-occupancy figure came from (server usage, or a local estimate
    /// such as the count right after compaction or before the first response).
    public var lastContextSource: UsageSource? = nil

    public init() {}

    public var total: TokenUsage { providerTotal + estimatedTotal }
    public var isEmpty: Bool { records.isEmpty && total.isEmpty }
    public var hasProviderUsage: Bool { !providerTotal.isEmpty }
    public var hasEstimatedUsage: Bool { !estimatedTotal.isEmpty }
    public var isMixedSources: Bool { hasProviderUsage && hasEstimatedUsage }
    public var lastRecord: UsageRecord? { records.last }

    /// Label for the cumulative total, naming every source that contributed to it.
    public var sourceSummary: String {
        switch (hasProviderUsage, hasEstimatedUsage) {
        case (true, true): return "服务端用量 + 估算"
        case (true, false): return "服务端用量"
        case (false, true): return "估算（仅供参考，不是计费数据）"
        default: return "—"
        }
    }

    public mutating func record(_ record: UsageRecord, maxRecords: Int = SessionUsage.maxRecords) {
        records.append(record)
        let limit = max(1, maxRecords)
        if records.count > limit { records.removeFirst(records.count - limit) }
        switch record.source {
        case .provider: providerTotal += record.usage
        case .estimated: estimatedTotal += record.usage
        }
        if record.contextTokens > 0 {
            lastContextTokens = record.contextTokens
            lastContextSource = record.source
        }
        if record.contextLimit > 0 { lastContextLimit = record.contextLimit }
        peakContextTokens = max(peakContextTokens, record.contextTokens)
    }

    /// Label for the context-occupancy figure, never implying an estimate is billed usage.
    public var contextSourceLabel: String {
        (lastContextSource ?? .estimated).label
    }

    /// Updates the context occupancy without inventing a token-usage record (for example after compaction).
    public mutating func updateContext(tokens: Int, limit: Int = 0) {
        lastContextTokens = max(0, tokens)
        lastContextSource = .estimated
        if limit > 0 { lastContextLimit = limit }
        peakContextTokens = max(peakContextTokens, lastContextTokens)
    }
}

public enum ContextPressure: String, Codable, Equatable, Sendable {
    case normal, elevated, high, critical

    public var label: String {
        switch self {
        case .normal: return "正常"
        case .elevated: return "偏高"
        case .high: return "较高"
        case .critical: return "接近上限"
        }
    }

    public var advice: String? {
        switch self {
        case .normal: return nil
        case .elevated: return "上下文开始变长，可手动压缩较早的消息。"
        case .high: return "上下文占用较高，建议压缩较早的消息。"
        case .critical: return "上下文接近模型上限，压缩较早的消息可避免请求被截断。"
        }
    }
}

/// Context window accounting for a model. Unknown or implausible windows fall back to a conservative
/// 32K-token default so warnings and auto-compaction happen early rather than after a failed request.
public struct ContextBudget: Codable, Equatable, Sendable {
    public static let conservativeContextWindow = 32_768
    public static let minimumUsableWindow = 1_024
    public static let elevatedRatio = 0.50
    public static let highRatio = 0.75
    public static let criticalRatio = 0.90

    public var contextWindow: Int
    /// Space kept free for the reply and reasoning tokens.
    public var outputReserve: Int

    public init(contextWindow: Int) {
        let window = contextWindow >= Self.minimumUsableWindow ? contextWindow : Self.conservativeContextWindow
        self.contextWindow = window
        self.outputReserve = min(16_384, max(1_024, window / 4))
    }

    public static func resolved(reportedWindow: Int?) -> ContextBudget {
        if let reportedWindow, reportedWindow >= Self.minimumUsableWindow {
            return ContextBudget(contextWindow: reportedWindow)
        }
        return ContextBudget(contextWindow: Self.conservativeContextWindow)
    }

    public var usableWindow: Int { max(1, contextWindow - outputReserve) }

    public func fraction(used: Int) -> Double {
        Double(max(0, used)) / Double(max(1, contextWindow))
    }

    public func remaining(used: Int) -> Int {
        max(0, contextWindow - max(0, used) - outputReserve)
    }

    public func pressure(used: Int) -> ContextPressure {
        let ratio = fraction(used: used)
        if ratio >= Self.criticalRatio { return .critical }
        if ratio >= Self.highRatio { return .high }
        if ratio >= Self.elevatedRatio { return .elevated }
        return .normal
    }

    public func shouldAutoCompact(used: Int, ratio: Double) -> Bool {
        guard ratio > 0 else { return false }
        return fraction(used: used) >= ratio
    }
}

public enum ContextSettings {
    public static let autoCompactKey = "poki.context.autoCompactRatio"
    public static let keepRecentKey = "poki.context.keepRecentMessages"
    public static let defaultAutoCompactRatio: Double = 0.80
    public static let defaultKeepRecent: Int = 8
    public static let autoCompactChoices: [Double] = [0, 0.60, 0.75, 0.80, 0.90]
    public static let keepRecentChoices: [Int] = [4, 6, 8, 12, 20]

    public static func autoCompactRatio(defaults: UserDefaults = .standard) -> Double {
        guard defaults.object(forKey: autoCompactKey) != nil else { return defaultAutoCompactRatio }
        let value = defaults.double(forKey: autoCompactKey)
        return value.isFinite ? min(max(value, 0), 1) : defaultAutoCompactRatio
    }

    public static func keepRecent(defaults: UserDefaults = .standard) -> Int {
        guard defaults.object(forKey: keepRecentKey) != nil else { return defaultKeepRecent }
        return min(max(defaults.integer(forKey: keepRecentKey), 1), 64)
    }

    public static func autoCompactLabel(_ ratio: Double) -> String {
        if ratio <= 0 { return "关闭" }
        return "\(Int((ratio * 100).rounded()))%"
    }
}

public enum TokenCountFormat {
    public static func short(_ value: Int) -> String {
        let number = max(0, value)
        if number >= 1_000_000 { return String(format: "%.2fM", Double(number) / 1_000_000) }
        if number >= 10_000 { return String(format: "%.0fk", Double(number) / 1_000) }
        if number >= 1_000 { return String(format: "%.1fk", Double(number) / 1_000) }
        return "\(number)"
    }
}
