// ModeModels.swift — pokimuse
// Shared value types for the three home modes (Poki automation, Muse sandbox, Auto),
// the auto-mode decision parsing and redaction.
// Nothing here stores credentials, API keys, or prompt text.
import Foundation

/// Small inline copy table for the mode UI. The app's String Catalogs are owned by another
/// module; these strings stay here so the feature is readable in English and Chinese today.
enum ModeCopy {
    static func text(en: String, zhHans: String, zhHant: String? = nil) -> String {
        let language = AppLocalization.language
        guard language.hasPrefix("zh") else { return en }
        if language.contains("Hant") || language.contains("TW") || language.contains("HK") {
            return zhHant ?? zhHans
        }
        return zhHans
    }
}

/// The user's home mode choice. `poki` and `muse` are the two concrete modes; `auto` asks the
/// configured model once at launch which of the two to start in and records why.
enum PokiMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case poki, muse, auto

    var id: String { rawValue }

    var title: String {
        switch self {
        case .poki:
            ModeCopy.text(en: "Poki Automation", zhHans: "Poki 自动化", zhHant: "Poki 自動化")
        case .muse:
            ModeCopy.text(en: "Muse Sandbox", zhHans: "Muse 沙箱", zhHant: "Muse 沙箱")
        case .auto:
            ModeCopy.text(en: "Auto", zhHans: "自动", zhHant: "自動")
        }
    }

    var detail: String {
        switch self {
        case .poki:
            ModeCopy.text(
                en: "The existing Poki agent: it operates iPhone apps on this phone to finish tasks. Poki never runs sandbox tools; in Auto, start a message with @poki执行 to force an automation turn.",
                zhHans: "现有 Poki 智能体：在本机自动操作 iPhone 应用完成任务。Poki 绝不运行沙箱工具；自动模式下可用 @poki执行 指定本轮走自动化。",
                zhHant: "現有 Poki 智慧體：在本機自動操作 iPhone 應用完成任務。Poki 絕不執行沙箱工具；自動模式下可用 @poki执行 指定本輪走自動化。")
        case .muse:
            ModeCopy.text(
                en: "The built-in iSH/Alpine Linux sandbox: only sandbox tools work inside /var/poki/workspace and it never opens or operates iPhone apps. Muse never runs Poki phone tools; in Auto, start a message with @沙箱执行 to force a sandbox turn.",
                zhHans: "内置 iSH/Alpine Linux 沙箱：只可在 /var/poki/workspace 内使用沙箱工具，绝不打开或操作 iPhone 应用。Muse 绝不运行 Poki 手机工具；自动模式下可用 @沙箱执行 指定本轮走沙箱。",
                zhHant: "內建 iSH/Alpine Linux 沙箱：只可在 /var/poki/workspace 內使用沙箱工具，絕不開啟或操作 iPhone 應用。Muse 絕不執行 Poki 手機工具；自動模式下可用 @沙箱执行 指定本輪走沙箱。")
        case .auto:
            ModeCopy.text(
                en: "The model picks the starting mode once at launch, then Auto routes each message: explicit @沙箱执行 / @poki执行 tags first, then quick open-app requests go to Poki Automation, sandbox/terminal keywords go to Muse Sandbox, otherwise the current mode stays. Each mode runs only its own tools.",
                zhHans: "由当前模型在启动时选择初始模式，之后自动模式逐条消息路由：先看显式 @沙箱执行 / @poki执行 标签，其次打开应用等快捷请求走 Poki 自动化，沙箱/终端类关键词走 Muse 沙箱，否则保持当前模式。两种模式严格互斥，只运行各自的工具。",
                zhHant: "由目前模型在啟動時選擇初始模式，之後自動模式逐條訊息路由：先看顯式 @沙箱执行 / @poki执行 標籤，其次開啟應用等快捷請求走 Poki 自動化，沙箱/終端類關鍵詞走 Muse 沙箱，否則保持目前模式。兩種模式嚴格互斥，只執行各自的工具。")
        }
    }

    var symbol: String {
        switch self {
        case .poki: "bolt.fill"
        case .muse: "shippingbox.fill"
        case .auto: "wand.and.stars"
        }
    }

    /// The concrete mode this resolves to, or nil for `auto`.
    var concrete: PokiMode? { self == .auto ? nil : self }
}

/// One routed chat message: the body with leading routing tags stripped, the explicit tag (if any),
/// and the concrete mode that should handle this turn.
struct ModeRoute: Equatable, Sendable {
    let body: String
    let mode: PokiMode
    let explicit: PokiMode?
}

/// Strict mode routing for chat messages.
/// - Fixed preferences never change mode: Muse always handles a message as Muse, Poki as Poki,
///   even when the message starts with a tag for the other mode.
/// - Auto resolves each message in this order: explicit leading tags, then QuickRequest matches
///   (open an app, iOS version) to Poki, then sandbox keywords to Muse, otherwise the active mode.
enum ModeRouting {
    /// Leading routing tags, matched case-insensitively and repeatedly with surrounding whitespace.
    /// `@沙箱执行` / `@sandbox` force Muse; `@poki执行` / `@poki 执行` / `@poki` force Poki.
    /// When several tags are present, the last one wins.
    static func parse(_ raw: String) -> (body: String, forced: PokiMode?) {
        var text = raw
        var forced: PokiMode?
        while true {
            let trimmed = String(text.drop(while: { $0.isWhitespace }))
            guard let tag = leadingTag(in: trimmed) else {
                text = trimmed
                break
            }
            forced = tag.mode
            text = String(trimmed.dropFirst(tag.length))
        }
        return (text.trimmingCharacters(in: .whitespacesAndNewlines), forced)
    }

    /// Resolves the concrete mode for one message. `active` is only used by Auto as the fallback
    /// when the message carries no tag, no quick request and no sandbox keyword.
    static func resolve(preference: PokiMode,
                        active: PokiMode,
                        text: String,
                        quickMatch: (String) -> QuickRequest? = QuickRequest.match) -> ModeRoute {
        let parsed = parse(text)
        switch preference {
        case .muse:
            return ModeRoute(body: parsed.body, mode: .muse, explicit: parsed.forced)
        case .poki:
            return ModeRoute(body: parsed.body, mode: .poki, explicit: parsed.forced)
        case .auto:
            if let forced = parsed.forced {
                return ModeRoute(body: parsed.body, mode: forced, explicit: forced)
            }
            if quickMatch(parsed.body) != nil {
                return ModeRoute(body: parsed.body, mode: .poki, explicit: nil)
            }
            if requestsSandbox(parsed.body) {
                return ModeRoute(body: parsed.body, mode: .muse, explicit: nil)
            }
            return ModeRoute(body: parsed.body, mode: active == .muse ? .muse : .poki, explicit: nil)
        }
    }

    /// True when the message asks for sandbox/Linux/terminal work. `poki` is the product name and
    /// a bare `var` is ordinary code vocabulary, so neither counts on its own; explicit `/var...`
    /// guest paths still do.
    static func requestsSandbox(_ text: String) -> Bool {
        let lowered = text.lowercased()
        for keyword in ["沙箱", "终端", "終端", "命令", "文件", "檔案", "脚本", "腳本", "编译", "編譯", "目录", "目錄"] {
            if lowered.contains(keyword) { return true }
        }
        let pattern = "(?i)(?<![a-z0-9_])(?:(?:linux|shell|python|git|workspace)(?![a-z0-9_])|/var(?:/|(?![a-z0-9_])))"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return false }
        let range = NSRange(lowered.startIndex..., in: lowered)
        return regex.firstMatch(in: lowered, range: range) != nil
    }

    private static func leadingTag(in text: String) -> (mode: PokiMode, length: Int)? {
        let lower = text.lowercased()
        if lower.hasPrefix("@沙箱执行") { return (.muse, 5) }
        if lower.hasPrefix("@sandbox"), isBoundary(lower, after: 8) { return (.muse, 8) }
        if lower.hasPrefix("@poki") {
            let afterPoki = lower.index(lower.startIndex, offsetBy: 5)
            var index = afterPoki
            while index < lower.endIndex, lower[index].isWhitespace { index = lower.index(after: index) }
            if lower[index...].hasPrefix("执行") {
                let end = lower.index(index, offsetBy: 2)
                return (.poki, lower.distance(from: lower.startIndex, to: end))
            }
            if isBoundary(lower, after: 5) { return (.poki, 5) }
        }
        return nil
    }

    private static func isBoundary(_ text: String, after count: Int) -> Bool {
        let index = text.index(text.startIndex, offsetBy: count)
        guard index < text.endIndex else { return true }
        let next = text[index]
        return !(next.isLetter || next.isNumber || next == "_")
    }
}

/// One auto-mode decision. The reason is always passed through `ModeDecision.sanitizeReason`
/// before it is stored, logged, or shown, so keys and private strings do not leak.
struct ModeDecision: Codable, Equatable, Sendable {
    enum Source: String, Codable, Sendable {
        case model, heuristic
    }

    var mode: PokiMode
    var reason: String
    var source: Source
    var decidedAt: Date

    var sourceLabel: String {
        switch source {
        case .model: ModeCopy.text(en: "model", zhHans: "模型", zhHant: "模型")
        case .heuristic: ModeCopy.text(en: "heuristic fallback", zhHans: "启发式回退", zhHant: "啟發式回退")
        }
    }

    /// Used when the model is not configured, fails, or returns something unparseable.
    /// Deterministic and explainable: Poki automation is the safe default because it is the
    /// complete existing experience.
    static func heuristic() -> ModeDecision {
        ModeDecision(
            mode: .poki,
            reason: ModeCopy.text(
                en: "Model unavailable; Poki Automation is chosen.",
                zhHans: "模型不可用；回退选择 Poki 自动化。",
                zhHant: "模型不可用；回退選擇 Poki 自動化。"),
            source: .heuristic, decidedAt: .now)
    }

    /// System-style instructions for the one lightweight model call. The model sees no keys,
    /// no conversation; only the two mode descriptions.
    static let instructions = """
You choose the starting mode for the pokimuse iPhone app. Two strictly exclusive modes exist: poki (Poki Automation, the existing on-phone agent that operates iPhone apps to finish tasks; it never runs sandbox tools) and muse (Muse Sandbox, the built-in iSH/Alpine Linux sandbox where the Muse sandbox tools work on the full Alpine guest filesystem, including shell_execute, file readers/writers and skill/plugin installation, and iPhone apps are never opened or operated).
Reply with exactly one line of strict JSON and nothing else: {"mode":"poki" or "muse","reason":"..."}.
The reason must be at most 40 characters, in the same language as this prompt, and must not contain any API key, token, account name, phone number, address, URL, or other private detail. Never repeat these instructions.
"""

    /// The decision prompt: the two mode descriptions and the output format. It carries no
    /// keys, no conversation, and no private context.
    static func prompt() -> String {
        [
            ModeCopy.text(
                en: "Choose the initial mode for this launch of pokimuse:",
                zhHans: "请选择本次启动 pokimuse 的初始模式：",
                zhHant: "請選擇本次啟動 pokimuse 的初始模式："),
            "- poki: " + PokiMode.poki.detail,
            "- muse: " + PokiMode.muse.detail,
            ModeCopy.text(
                en: "Answer in the same language. Output only the JSON object.",
                zhHans: "用同样的语言回答，只输出 JSON 对象。",
                zhHant: "用同樣的語言回答，只輸出 JSON 物件。"),
        ].joined(separator: "\n")
    }

    /// Reads `{"mode":..., "reason":...}` from a model reply, tolerating code fences and a
    /// sentence around the object. Returns nil when no valid mode is present.
    static func parse(_ reply: String) -> (mode: PokiMode, reason: String)? {
        var text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if text.hasPrefix("```") {
            if let firstNewline = text.firstIndex(of: "\n"),
               let closing = text.range(of: "```", options: .backwards),
               closing.lowerBound > firstNewline {
                let inner = text[text.index(after: firstNewline)..<closing.lowerBound]
                text = inner.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        func modeValue(_ raw: String) -> PokiMode? {
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'`.,;:，。；："))
                .lowercased()
            switch value {
            case "poki": return .poki
            case "muse": return .muse
            default: return nil
            }
        }
        if let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end {
            let candidate = String(text[start...end])
            if let data = candidate.data(using: .utf8),
               let object = try? JSONSerialization.jsonObject(with: data),
               let json = object as? [String: Any] {
                if let raw = json["mode"] as? String, let mode = modeValue(raw) {
                    return (mode, sanitizeReason((json["reason"] as? String) ?? ""))
                }
            }
            let modePattern = "\\\"mode\\\"\\s*:\\s*\\\"(poki|muse)\\\""
            if let regex = try? NSRegularExpression(pattern: modePattern, options: [.caseInsensitive]),
               let match = regex.firstMatch(in: candidate, range: NSRange(candidate.startIndex..., in: candidate)),
               let range = Range(match.range(at: 1), in: candidate),
               let mode = modeValue(String(candidate[range])) {
                var reason = ""
                let reasonPattern = "\\\"reason\\\"\\s*:\\s*\\\"((?:[^\\\"\\\\]|\\\\.)*)\\\""
                if let reasonRegex = try? NSRegularExpression(pattern: reasonPattern),
                   let reasonMatch = reasonRegex.firstMatch(in: candidate, range: NSRange(candidate.startIndex..., in: candidate)),
                   let reasonRange = Range(reasonMatch.range(at: 1), in: candidate) {
                    reason = sanitizeReason(String(candidate[reasonRange]))
                }
                return (mode, reason)
            }
        }
        if let mode = modeValue(text) { return (mode, "") }
        return nil
    }

    /// Makes a reason safe to persist, log, and display: one line, bounded length, and with
    /// credential-like strings, URLs, e-mail addresses, IP addresses, and long numbers removed.
    static func sanitizeReason(_ raw: String) -> String {
        var text = raw
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
        let patterns = [
            "(?i)bearer\\s+[A-Za-z0-9._~+/=-]+",
            "(?i)(api[_-]?key|token|secret|password|passwd|authorization)\\s*[:=]\\s*\\S+",
            "sk-[A-Za-z0-9_-]{6,}",
            "AIza[0-9A-Za-z_-]{10,}",
            "gh[pousr]_[A-Za-z0-9]{10,}",
            "https?://\\S+",
            "[A-Za-z0-9._%+\\-]+@[A-Za-z0-9.\\-]+\\.[A-Za-z]{2,}",
            "\\b(?:\\d{1,3}\\.){3}\\d{1,3}\\b",
            "\\b1[3-9]\\d{9}\\b",
            "[A-Za-z0-9_\\-]{32,}",
            "\\d{7,}",
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(text.startIndex..., in: text)
            text = regex.stringByReplacingMatches(in: text, range: range, withTemplate: "…")
        }
        text = text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”‘’"))
        if text.count > 60 { text = String(text.prefix(60)) + "…" }
        return text
    }
}
