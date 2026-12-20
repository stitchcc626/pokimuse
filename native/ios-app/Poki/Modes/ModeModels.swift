// ModeModels.swift — pokimuse
// Shared value types for the three home modes (Poki automation, Muse sandbox, Auto),
// the auto-mode decision parsing and redaction, and the relay address rules.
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
    /// Deterministic and explainable: a reachable relay means Muse is usable now; otherwise
    /// Poki automation is the safe default because it is the complete existing experience.
    static func heuristic(relayConfigured: Bool, relayReachable: Bool) -> ModeDecision {
        if relayConfigured, relayReachable {
            return ModeDecision(
                mode: .muse,
                reason: ModeCopy.text(
                    en: "Model unavailable; the configured relay is reachable, so Muse Sandbox is chosen.",
                    zhHans: "模型不可用；Relay 已配置且可连通，回退选择 Muse 沙箱。",
                    zhHant: "模型不可用；Relay 已設定且可連通，回退選擇 Muse 沙箱。"),
                source: .heuristic, decidedAt: .now)
        }
        if !relayConfigured {
            return ModeDecision(
                mode: .poki,
                reason: ModeCopy.text(
                    en: "Model unavailable; no relay is configured, so Poki Automation is chosen.",
                    zhHans: "模型不可用；尚未配置 Relay，回退选择 Poki 自动化。",
                    zhHant: "模型不可用；尚未設定 Relay，回退選擇 Poki 自動化。"),
                source: .heuristic, decidedAt: .now)
        }
        return ModeDecision(
            mode: .poki,
            reason: ModeCopy.text(
                en: "Model unavailable; the relay is unreachable, so Poki Automation is chosen.",
                zhHans: "模型不可用；Relay 当前不可达，回退选择 Poki 自动化。",
                zhHant: "模型不可用；Relay 目前不可達，回退選擇 Poki 自動化。"),
            source: .heuristic, decidedAt: .now)
    }

    /// System-style instructions for the one lightweight model call. The model sees no keys,
    /// no conversation, and no relay address; only the two mode descriptions.
    static let instructions = """
You choose the starting mode for the pokimuse iPhone app. Two strictly exclusive modes exist: poki (Poki Automation, the existing on-phone agent that operates iPhone apps to finish tasks; it never runs sandbox tools) and muse (Muse Sandbox, the built-in iSH/Alpine Linux sandbox where the Muse sandbox tools work on the full Alpine guest filesystem, including shell_execute, file readers/writers and skill/plugin installation, and iPhone apps are never opened or operated).
Reply with exactly one line of strict JSON and nothing else: {"mode":"poki" or "muse","reason":"..."}.
The reason must be at most 40 characters, in the same language as this prompt, and must not contain any API key, token, account name, phone number, address, URL, or other private detail. Never repeat these instructions.
"""

    /// The only context the decision prompt carries: whether a relay address is configured.
    static func prompt(relayConfigured: Bool) -> String {
        let relay = relayConfigured
            ? ModeCopy.text(en: "A Muse relay address is configured.", zhHans: "已配置 Muse relay 地址。", zhHant: "已設定 Muse relay 位址。")
            : ModeCopy.text(en: "No Muse relay address is configured.", zhHans: "尚未配置 Muse relay 地址。", zhHant: "尚未設定 Muse relay 位址。")
        return [
            ModeCopy.text(
                en: "Choose the initial mode for this launch of pokimuse:",
                zhHans: "请选择本次启动 pokimuse 的初始模式：",
                zhHant: "請選擇本次啟動 pokimuse 的初始模式："),
            "- poki: " + PokiMode.poki.detail,
            "- muse: " + PokiMode.muse.detail,
            relay,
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

/// Why a relay address was rejected. The message is shown next to the field; the raw input
/// never appears in logs.
enum RelayAddressError: String, Error, Equatable, Sendable {
    case empty, malformed, unsupportedScheme, plaintextNotLocal

    var message: String {
        switch self {
        case .empty:
            ModeCopy.text(en: "Enter a relay address.", zhHans: "请输入 relay 地址。", zhHant: "請輸入 relay 位址。")
        case .malformed:
            ModeCopy.text(en: "That does not look like a valid relay address.", zhHans: "这不是有效的 relay 地址。", zhHant: "這不是有效的 relay 位址。")
        case .unsupportedScheme:
            ModeCopy.text(en: "Only https:// is accepted, or http:// for a local address.", zhHans: "仅支持 https://；本地地址可使用 http://。", zhHant: "僅支援 https://；本機位址可使用 http://。")
        case .plaintextNotLocal:
            ModeCopy.text(
                en: "Plain http:// is only allowed for local or loopback addresses. Use https:// for a remote relay.",
                zhHans: "明文 http:// 仅允许本地或回环地址；远程 relay 请使用 https://。",
                zhHant: "明文 http:// 僅允許本機或回環位址；遠端 relay 請使用 https://。")
        }
    }
}

enum RelayAddressCheck: Equatable, Sendable {
    case valid(normalized: String, plaintextLocal: Bool)
    case invalid(RelayAddressError)
}

/// Relay address policy: https by default; plaintext http only for loopback, LAN, link-local,
/// `.local`, or single-label local host names. Credentials, query strings, and fragments are
/// stripped before saving.
enum RelayAddressRules {
    static func check(_ raw: String) -> RelayAddressCheck {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .invalid(.empty) }
        let candidate = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard var components = URLComponents(string: candidate), let rawScheme = components.scheme else { return .invalid(.malformed) }
        let scheme = rawScheme.lowercased()
        guard scheme == "https" || scheme == "http" else { return .invalid(.unsupportedScheme) }
        guard let host = components.host, !host.isEmpty else { return .invalid(.malformed) }
        guard !host.contains(where: { $0.isWhitespace }) else { return .invalid(.malformed) }
        if let port = components.port, !(1...65535).contains(port) { return .invalid(.malformed) }
        let plaintext = scheme == "http"
        if plaintext, !isLocalHost(host) { return .invalid(.plaintextNotLocal) }
        components.user = nil
        components.password = nil
        components.query = nil
        components.fragment = nil
        var path = components.path
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        if path == "/" { path = "" }
        components.path = path
        guard let normalized = components.string, !normalized.isEmpty else { return .invalid(.malformed) }
        return .valid(normalized: normalized, plaintextLocal: plaintext)
    }

    static func isPlaintextLocalHTTP(_ urlString: String) -> Bool {
        guard let url = URL(string: urlString),
              url.scheme?.lowercased() == "http",
              let host = url.host else { return false }
        return isLocalHost(host)
    }

    /// Scheme, host, port, and path only: never user info, query, or fragment.
    static func displayLabel(_ urlString: String) -> String {
        guard let components = URLComponents(string: urlString),
              let host = components.host else { return "(invalid)" }
        let scheme = components.scheme ?? ""
        let port = components.port.map { ":\($0)" } ?? ""
        return "\(scheme)://\(host)\(port)\(components.path)"
    }

    static func isLocalHost(_ rawHost: String) -> Bool {
        var host = rawHost.lowercased()
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") { return true }
        if !host.contains(":") {
            if let octets = ipv4(host) {
                let a = octets[0], b = octets[1]
                return a == 127 || a == 10
                    || (a == 192 && b == 168)
                    || (a == 172 && (16...31).contains(b))
                    || (a == 169 && b == 254)
            }
            // A single-label host name is a local network name, not a public FQDN.
            return !host.contains(".")
        }
        return host == "::1"
            || host.hasPrefix("fc") || host.hasPrefix("fd")
            || host.hasPrefix("fe8") || host.hasPrefix("fe9")
            || host.hasPrefix("fea") || host.hasPrefix("feb")
    }

    private static func ipv4(_ host: String) -> [Int]? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var octets: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.count <= 3, part.allSatisfy(\.isNumber), let value = Int(part), (0...255).contains(value) else { return nil }
            octets.append(value)
        }
        return octets
    }
}

struct RelayProbeOutcome: Equatable, Sendable {
    var reachable: Bool
    var version: String?
    var detail: String
}

/// What the relay's `/api/health` answer means. nanoMuse answers `{"ok": true, "version": …}`.
enum RelayHealth {
    static func interpret(status: Int, data: Data) -> RelayProbeOutcome {
        guard (200..<300).contains(status) else {
            return RelayProbeOutcome(
                reachable: false, version: nil,
                detail: ModeCopy.text(en: "Relay answered HTTP \(status).", zhHans: "Relay 返回 HTTP \(status)。", zhHant: "Relay 回傳 HTTP \(status)。"))
        }
        guard let object = try? JSONSerialization.jsonObject(with: data), let json = object as? [String: Any] else {
            return RelayProbeOutcome(
                reachable: false, version: nil,
                detail: ModeCopy.text(en: "The relay answered, but not with JSON.", zhHans: "端口有响应，但返回的不是 JSON。", zhHant: "連接埠有回應，但傳回的不是 JSON。"))
        }
        guard (json["ok"] as? Bool) == true else {
            return RelayProbeOutcome(
                reachable: false, version: nil,
                detail: ModeCopy.text(en: "Something answered, but it is not nanoMuse (ok is not true).", zhHans: "端口有响应，但不是 nanoMuse（ok 不为 true）。", zhHant: "連接埠有回應，但不是 nanoMuse（ok 不為 true）。"))
        }
        let version = sanitizeVersion((json["version"] as? String) ?? "")
        return RelayProbeOutcome(
            reachable: true, version: version,
            detail: version.isEmpty ? "nanoMuse" : "nanoMuse \(version)")
    }

    static func sanitizeVersion(_ raw: String) -> String {
        let allowed = raw.filter { $0.isLetter || $0.isNumber || ".-_+".contains($0) }
        return String(allowed.prefix(24))
    }
}

/// The saved relay address's connection state. An invalid edit is kept separately
/// (`ModeController.relayInputProblem`) so it never overwrites the last good state.
enum RelayConnection: Equatable, Sendable {
    case notConfigured, unknown, checking
    case reachable(version: String)
    case unreachable(detail: String)

    var shortLabel: String {
        switch self {
        case .notConfigured:
            ModeCopy.text(en: "Relay not set", zhHans: "未配置 Relay", zhHant: "未設定 Relay")
        case .unknown:
            ModeCopy.text(en: "Not checked", zhHans: "待检测", zhHant: "待偵測")
        case .checking:
            ModeCopy.text(en: "Checking…", zhHans: "检测中…", zhHant: "偵測中…")
        case .reachable:
            ModeCopy.text(en: "Reachable", zhHans: "已连接", zhHant: "已連線")
        case .unreachable:
            ModeCopy.text(en: "Unreachable", zhHans: "不可达", zhHant: "不可達")
        }
    }

    /// Friendly word for the read-only config object exposed to the embedded page.
    var bridgeWord: String {
        switch self {
        case .notConfigured: "notConfigured"
        case .unknown: "unknown"
        case .checking: "checking"
        case .reachable: "reachable"
        case .unreachable: "unreachable"
        }
    }

    var detailText: String {
        switch self {
        case .notConfigured:
            return ModeCopy.text(en: "Set a relay address to check its connection.", zhHans: "设置 relay 地址后可检测连接。", zhHant: "設定 relay 位址後可偵測連線。")
        case .unknown:
            return ModeCopy.text(en: "The address is saved. Run the check to see whether it answers.", zhHans: "地址已保存，运行检测以确认是否可连通。", zhHant: "位址已儲存，執行偵測以確認是否可連通。")
        case .checking:
            return ModeCopy.text(en: "Asking the relay's /api/health…", zhHans: "正在请求 relay 的 /api/health…", zhHant: "正在請求 relay 的 /api/health…")
        case .reachable(let version):
            return version.isEmpty
                ? ModeCopy.text(en: "nanoMuse relay answered.", zhHans: "nanoMuse relay 已响应。", zhHant: "nanoMuse relay 已回應。")
                : ModeCopy.text(en: "nanoMuse \(version) answered.", zhHans: "nanoMuse \(version) 已响应。", zhHant: "nanoMuse \(version) 已回應。")
        case .unreachable(let detail):
            return detail
        }
    }
}
