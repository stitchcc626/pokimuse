import Foundation

public enum ContextRole: String, Codable, Equatable, Sendable {
    case system, user, assistant, tool
}

/// Provider-neutral view of one transcript message, used for estimation, summarising and archive.
public struct ContextMessage: Codable, Equatable, Sendable {
    public var role: ContextRole
    public var text: String
    public var toolName: String?
    public var isError: Bool?
    public var timestamp: Int64?

    public init(role: ContextRole, text: String, toolName: String? = nil, isError: Bool? = nil, timestamp: Int64? = nil) {
        self.role = role
        self.text = text
        self.toolName = toolName
        self.isError = isError
        self.timestamp = timestamp
    }
}

public struct ArchivedContextMessage: Codable, Equatable, Sendable {
    public var role: ContextRole
    public var text: String
    public var toolName: String?
    public var isError: Bool?
    public var timestamp: Int64?

    public init(role: ContextRole, text: String, toolName: String? = nil, isError: Bool? = nil, timestamp: Int64? = nil) {
        self.role = role
        self.text = text
        self.toolName = toolName
        self.isError = isError
        self.timestamp = timestamp
    }

    public init(_ message: ContextMessage) {
        self.init(role: message.role, text: message.text, toolName: message.toolName, isError: message.isError, timestamp: message.timestamp)
    }

    public var asContextMessage: ContextMessage {
        ContextMessage(role: role, text: text, toolName: toolName, isError: isError, timestamp: timestamp)
    }
}

/// Complete pre-compaction transcript kept in the app's private Application Support directory.
public struct ContextArchive: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var createdAt: Date
    public var model: String
    public var summary: String
    public var messages: [ArchivedContextMessage]
    public var replacedMessageCount: Int
    public var keptMessageCount: Int

    public init(id: String = UUID().uuidString.lowercased(), createdAt: Date = Date(), model: String = "", summary: String = "", messages: [ArchivedContextMessage] = [], replacedMessageCount: Int = 0, keptMessageCount: Int = 0) {
        self.id = id
        self.createdAt = createdAt
        self.model = model
        self.summary = summary
        self.messages = messages
        self.replacedMessageCount = replacedMessageCount
        self.keptMessageCount = keptMessageCount
    }

    public var info: ContextArchiveInfo {
        ContextArchiveInfo(id: id, createdAt: createdAt, model: model, summary: summary,
                           messageCount: messages.count, replacedMessageCount: replacedMessageCount,
                           keptMessageCount: keptMessageCount,
                           characterCount: messages.reduce(0) { $0 + $1.text.count },
                           estimatedTokens: messages.reduce(0) { $0 + TokenEstimator.tokens(role: $1.role, text: $1.text) })
    }
}

/// Lightweight archive metadata stored in the session record; the transcript itself lives in a file.
public struct ContextArchiveInfo: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var createdAt: Date
    public var model: String
    public var summary: String
    public var messageCount: Int
    public var replacedMessageCount: Int
    public var keptMessageCount: Int
    public var characterCount: Int
    public var estimatedTokens: Int

    public init(id: String, createdAt: Date, model: String = "", summary: String = "", messageCount: Int = 0, replacedMessageCount: Int = 0, keptMessageCount: Int = 0, characterCount: Int = 0, estimatedTokens: Int = 0) {
        self.id = id
        self.createdAt = createdAt
        self.model = model
        self.summary = summary
        self.messageCount = messageCount
        self.replacedMessageCount = replacedMessageCount
        self.keptMessageCount = keptMessageCount
        self.characterCount = characterCount
        self.estimatedTokens = estimatedTokens
    }
}

/// The compaction that is active for the conversation: old messages are represented to the model by
/// `summary` while entries newer than `compactedAt` stay in view after a restore.
public struct ContextCompactionState: Codable, Equatable, Sendable {
    public var summary: String
    public var compactedAt: Date
    public var archiveID: String
    public var model: String
    public var replacedMessageCount: Int
    public var keptMessageCount: Int

    public init(summary: String, compactedAt: Date = Date(), archiveID: String, model: String = "", replacedMessageCount: Int = 0, keptMessageCount: Int = 0) {
        self.summary = summary
        self.compactedAt = compactedAt
        self.archiveID = archiveID
        self.model = model
        self.replacedMessageCount = replacedMessageCount
        self.keptMessageCount = keptMessageCount
    }
}

public struct CompactionPlan: Equatable, Sendable {
    public var keptIndices: [Int]
    public var droppedIndices: [Int]

    public init(keptIndices: [Int], droppedIndices: [Int]) {
        self.keptIndices = keptIndices
        self.droppedIndices = droppedIndices
    }
}

public struct CompactedContext: Equatable, Sendable {
    public var summary: String
    public var plan: CompactionPlan
    public var keptMessages: [ContextMessage]
    public var archive: ContextArchive

    public init(summary: String, plan: CompactionPlan, keptMessages: [ContextMessage], archive: ContextArchive) {
        self.summary = summary
        self.plan = plan
        self.keptMessages = keptMessages
        self.archive = archive
    }
}

public enum CompactionResult: Equatable, Sendable {
    case skipped(reason: String)
    case compacted(CompactedContext)
    /// Summary generation failed. The complete original transcript is still captured in `archive`;
    /// the caller must keep the original messages active and must not replace them with a summary.
    case failed(archive: ContextArchive, reason: String)
}

public enum ContextCompactionOutcome: Equatable, Sendable {
    case compacted(summary: String, replacedMessages: Int, keptMessages: Int, archiveID: String)
    case skipped(String)
    case failed(String)
}

/// Pure compaction logic: choose what to keep, capture the full original transcript for restoration,
/// and build a bounded deterministic summary when the model is not asked to write one.
public enum ContextCompactor {
    public typealias Summarizer = ([ContextMessage]) throws -> String

    public static let defaultSummaryCharacterLimit = 4_000

    public enum SummaryError: Error, LocalizedError, Equatable {
        case empty
        case rejected(String)

        public var errorDescription: String? {
            switch self {
            case .empty: return "The summarizer returned an empty summary."
            case .rejected(let reason): return reason
            }
        }
    }

    /// Keeps every system message and at least the newest `keepRecent` conversational messages.
    /// The window is grown backwards while it would begin with a tool result so a tool result never
    /// outlives the assistant call that produced it.
    public static func plan(messages: [ContextMessage], keepRecent: Int) -> CompactionPlan {
        guard !messages.isEmpty else { return CompactionPlan(keptIndices: [], droppedIndices: []) }
        var systemIndices: [Int] = []
        var conversational: [Int] = []
        for (index, message) in messages.enumerated() {
            if message.role == .system { systemIndices.append(index) }
            else { conversational.append(index) }
        }
        guard !conversational.isEmpty else {
            return CompactionPlan(keptIndices: systemIndices, droppedIndices: [])
        }
        let requested = max(1, keepRecent)
        var start = max(0, conversational.count - requested)
        while start > 0, messages[conversational[start]].role == .tool {
            start -= 1
        }
        let keptConversation = Array(conversational[start...])
        let dropped = Array(conversational[..<start])
        let keptSet = Set(systemIndices).union(keptConversation)
        let kept = messages.indices.filter { keptSet.contains($0) }
        return CompactionPlan(keptIndices: kept, droppedIndices: dropped)
    }

    public static func archiveMessages(from messages: [ContextMessage]) -> [ArchivedContextMessage] {
        messages.map(ArchivedContextMessage.init)
    }

    public static func messagesAfterCompaction(summary: String, kept: [ContextMessage]) -> [ContextMessage] {
        let nonSystem = kept.filter { $0.role != .system }
        return [ContextMessage(role: .user, text: summary)] + nonSystem
    }

    /// Original transcript rebuilt from an archive. Role order and text are preserved; tool results
    /// become plain context messages because their tool-call pairing is no longer available.
    public static func restoredMessages(from archive: ContextArchive) -> [ContextMessage] {
        archive.messages.map { $0.asContextMessage }
    }

    /// Deterministic, bounded extractive summary of the dropped messages.
    public static func summary(for messages: [ContextMessage], maxCharacters: Int = ContextCompactor.defaultSummaryCharacterLimit) -> String {
        let limit = max(240, maxCharacters)
        let userLines = messages.filter { $0.role == .user }.map { oneLine($0.text) }.filter { !$0.isEmpty }
        let assistantLines = messages.filter { $0.role == .assistant }.map { oneLine($0.text) }.filter { !$0.isEmpty }
        let toolMessages = messages.filter { $0.role == .tool }
        var toolCounts: [String: Int] = [:]
        for message in toolMessages {
            let name = message.toolName?.isEmpty == false ? message.toolName! : "tool"
            toolCounts[name, default: 0] += 1
        }
        let toolErrors = toolMessages.filter { $0.isError == true }.count
        let toolLine: String = {
            guard !toolMessages.isEmpty else { return "" }
            let names = toolCounts.sorted { $0.key < $1.key }.map { "\($0.key)×\($0.value)" }.joined(separator: ", ")
            return "Tool activity: \(toolMessages.count) results (\(names)), \(toolErrors) failed"
        }()

        // Reserve room for the header and tool line, then split the remainder between user and assistant notes.
        let header = "[Context summary — earlier conversation, compacted]"
        let counts = "Replaced \(messages.count) messages (\(userLines.count) user, \(assistantLines.count) assistant, \(toolMessages.count) tool results)."
        let fixed = header.utf8.count + counts.utf8.count + toolLine.utf8.count + 24
        let budget = max(120, limit - fixed)
        let userBudget = budget / 2
        let assistantBudget = budget - userBudget
        let pickedUsers = compactLines(userLines, characterBudget: userBudget)
        let pickedAssistants = compactLines(assistantLines, characterBudget: assistantBudget)

        var out: [String] = [header, counts]
        if !pickedUsers.lines.isEmpty {
            out.append("User requests:")
            out.append(contentsOf: pickedUsers.lines.map { "- " + $0 })
            if pickedUsers.omitted > 0 { out.append("(…\(pickedUsers.omitted) earlier user messages omitted)") }
        }
        if !pickedAssistants.lines.isEmpty {
            out.append("Assistant notes:")
            out.append(contentsOf: pickedAssistants.lines.map { "- " + $0 })
            if pickedAssistants.omitted > 0 { out.append("(…\(pickedAssistants.omitted) earlier assistant messages omitted)") }
        }
        if !toolLine.isEmpty { out.append(toolLine) }
        var result = out.joined(separator: "\n")
        if result.count > limit { result = String(result.prefix(limit - 1)) + "…" }
        return result
    }

    /// Compacts `messages` keeping every system message and the recent window. Nothing is mutated;
    /// callers apply the returned plan only when the result is `.compacted`.
    public static func compact(messages: [ContextMessage],
                               keepRecent: Int,
                               model: String = "",
                               archiveID: String = UUID().uuidString.lowercased(),
                               date: Date = Date(),
                               summaryCharacterLimit: Int = ContextCompactor.defaultSummaryCharacterLimit,
                               summarizer: Summarizer? = nil) -> CompactionResult {
        guard !messages.isEmpty else { return .skipped(reason: "The conversation has no messages to compact.") }
        let plan = plan(messages: messages, keepRecent: keepRecent)
        guard !plan.droppedIndices.isEmpty else {
            return .skipped(reason: "There are not enough older messages to compact.")
        }
        let dropped = plan.droppedIndices.map { messages[$0] }
        let kept = plan.keptIndices.map { messages[$0] }
        let archive = ContextArchive(id: archiveID, createdAt: date, model: model, summary: "",
                                     messages: archiveMessages(from: messages),
                                     replacedMessageCount: dropped.count,
                                     keptMessageCount: kept.count)
        let summary: String
        do {
            let produced: String
            if let summarizer {
                produced = try summarizer(dropped)
            } else {
                produced = Self.summary(for: dropped, maxCharacters: summaryCharacterLimit)
            }
            let trimmed = produced.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw SummaryError.empty }
            summary = trimmed.count > summaryCharacterLimit ? String(trimmed.prefix(max(1, summaryCharacterLimit - 1))) + "…" : trimmed
        } catch {
            return .failed(archive: archive, reason: error.localizedDescription)
        }
        var completed = archive
        completed.summary = summary
        return .compacted(CompactedContext(summary: summary, plan: plan, keptMessages: kept, archive: completed))
    }

    private static func oneLine(_ text: String, limit: Int = 240) -> String {
        let collapsed = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard !collapsed.isEmpty else { return "" }
        if collapsed.count <= limit { return collapsed }
        return String(collapsed.prefix(limit - 1)) + "…"
    }

    /// Keeps the newest lines that fit the character budget (oldest dropped first) and reports how many
    /// earlier lines were omitted.
    private static func compactLines(_ lines: [String], characterBudget: Int) -> (lines: [String], omitted: Int) {
        guard characterBudget > 0 else { return ([], lines.count) }
        var picked: [String] = []
        var used = 0
        var index = lines.count - 1
        while index >= 0 {
            let line = lines[index]
            let cost = line.count + 3 // "- " and newline
            if used + cost > characterBudget {
                if picked.isEmpty {
                    let available = max(1, characterBudget - 3)
                    if available > 1 {
                        picked.append(String(line.prefix(available - 1)) + "…")
                        index -= 1
                    }
                }
                break
            }
            picked.append(line)
            used += cost
            index -= 1
        }
        picked.reverse()
        return (picked, index + 1)
    }
}
