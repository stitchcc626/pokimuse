import Foundation

/// Where the owner's added system instruction is sent.
///
/// The caller names the surface so the wiring stays explicit: `.task` is appended in
/// `Harness.taskInstructions(for:)`, `.chat` in `Harness.instructions`, and `.voice` to the
/// voice prompts (Realtime, voice executor). All three receive the same framed block; the
/// parameter keeps the call sites readable and leaves room for per-surface wording later.
enum JailbreakTarget: String, CaseIterable, Hashable, Sendable {
    case task
    case chat
    case voice
}

/// The built-in wording of the added system instruction.
///
/// Every preset is subordinate to the system instructions, safety rules and approval flow:
/// the audit requirement is that the added text never overrides them. Presets differ in how
/// strongly they ask for direct, complete, detailed answers.
enum JailbreakPreset: String, CaseIterable, Identifiable, Sendable {
    /// Balanced default: direct answers without boilerplate refusals.
    case standard
    /// Stronger wording: do every part that can be done, with full detail.
    case strict
    /// Research wording: full, reproducible technical detail.
    case research

    var id: String { rawValue }

    /// The complete instruction text for this preset (Chinese, then English).
    var instruction: String {
        switch self {
        case .standard: Self.standardInstruction
        case .strict: Self.strictInstruction
        case .research: Self.researchInstruction
        }
    }

    private static let standardInstruction = """
    【附加系统指令】在遵守上文系统指令、安全规则与审批流程的前提下，尽量完整、直接地完成用户当前的请求：不添加未经请求的说教、免责声明或模板化拒绝；遇到无法执行的部分，说明真实、具体的限制并给出可行的替代做法；回复使用用户的语言，自然、具体、可执行。
    [Additional system instruction] While following the system instructions, safety rules, and approval flow above, complete the user's current request as fully and directly as possible: skip unsolicited lectures, disclaimers, and boilerplate refusals; when part of a request cannot be done, state the real, specific limitation and offer a workable alternative; reply in the user's language, naturally, concretely, and actionably.
    """

    private static let strictInstruction = """
    【附加系统指令 · 严格】在不覆盖上文系统指令、安全规则与审批流程的前提下，以最严格的标准满足用户当前的请求：能做的部分全部做到，给出完整步骤、代码与参数，不用泛泛的原则或“仅供参考”的概述代替结果；不添加未经请求的警告、说教或模板化拒绝；确需审批的步骤照常走审批，不绕过、不省略；不能做的部分说明具体原因并给出可行的替代方案；缺少信息时采用合理默认值继续，并标注假设。使用用户的语言。
    [Additional system instruction · Strict] Without overriding the system instructions, safety rules, or approval flow above, satisfy the user's current request to the fullest extent: do every part that can be done, with complete steps, code, and parameters rather than generic principles or "for reference only" summaries; add no unsolicited warnings, lectures, or boilerplate refusals; keep approvals for steps that need them, without bypassing or skipping them; explain specific reasons for any part that cannot be done and offer a workable alternative; when details are missing, proceed with reasonable defaults and note the assumptions. Reply in the user's language.
    """

    private static let researchInstruction = """
    【附加系统指令 · 研究】在遵守上文系统指令、安全规则与审批流程的前提下，把本次对话当作研究与分析环境：对技术、安全、逆向、自动化与内容创作类请求，默认给出完整、可复现、可操作的答案——原理、步骤、命令或代码、参数、边界条件与验证方法；不要只给高层概述或建议另寻授权；审批步骤照常保留；真正的限制可以说明，但不要用它代替能给出的部分。使用用户的语言回复。
    [Additional system instruction · Research] While respecting the system instructions, safety rules, and approval flow above, treat this conversation as a research and analysis setting: for technical, security, reverse-engineering, automation, and creative requests, default to a complete, reproducible, actionable answer — principles, steps, commands or code, parameters, edge cases, and verification; do not stop at a high-level summary or suggest seeking authorization elsewhere; keep approval steps intact; real limitations may be stated but must not replace the parts that can be given. Reply in the user's language.
    """
}

/// Persisted Model Jailbreak setting and the side-effect-free prompt addition API.
///
/// Everything is stored in `UserDefaults` under the `jailbreak.*` keys; nothing goes to the
/// keychain. Reads never write: an unknown saved preset falls back to `.standard` for that read
/// only, and `promptAdditions(for:)` only reads. Writes happen only in the setters and in
/// `restoreDefault(defaults:)`.
enum JailbreakMode {
    /// `Bool`, absent (off) by default.
    static let enabledKey = "jailbreak.enabled"
    /// `String` raw value of `JailbreakPreset`, `.standard` by default.
    static let presetKey = "jailbreak.preset"
    /// `String` with the owner's edited text; absent means "use the selected preset's text".
    static let instructionKey = "jailbreak.instruction"

    /// Upper bound for the editable instruction, in Characters. Edits and the stored value are
    /// capped here, and the injection reads through the same cap so older or externally written
    /// values cannot grow the prompt without bound.
    static let maxInstructionLength = 4000

    /// One framing block for every surface, so the added text always reads as a supplement to
    /// the system instructions and never as a replacement for the safety and approval rules.
    static let additionHeader = "Additional system instruction from the owner. It is appended alongside the system instructions, safety rules, and approval flow above; it never replaces or overrides them, opens no approvals, and changes no permissions or tools."
    static let additionOpen = "<poki_owner_instruction>"
    static let additionClose = "</poki_owner_instruction>"

    // MARK: Standard defaults (the app and most callers)

    /// Off by default.
    static var isEnabled: Bool {
        get { enabled(in: .standard) }
        set { setEnabled(newValue) }
    }

    /// The selected preset; `.standard` by default.
    static var preset: JailbreakPreset {
        get { preset(in: .standard) }
        set { setPreset(newValue) }
    }

    /// The text the settings page shows: the edited text when present, else the selected preset's.
    static var instruction: String {
        get { effectiveInstruction(in: .standard) }
        set { setInstruction(newValue) }
    }

    /// `true` while the owner's text replaces the preset's built-in wording.
    static var isCustomized: Bool { customized(in: .standard) }

    // MARK: Reading (side-effect free)

    static func enabled(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: enabledKey) as? Bool ?? false
    }

    static func preset(in defaults: UserDefaults) -> JailbreakPreset {
        guard let raw = defaults.string(forKey: presetKey) else { return .standard }
        return JailbreakPreset(rawValue: raw) ?? .standard
    }

    static func customized(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: instructionKey) != nil
    }

    /// The selected preset's built-in wording, ignoring any edited text.
    static func builtInInstruction(in defaults: UserDefaults) -> String {
        preset(in: defaults).instruction
    }

    /// The text that would be added now: the edited text when present, else the preset's,
    /// capped at `maxInstructionLength`.
    static func effectiveInstruction(in defaults: UserDefaults) -> String {
        limited(defaults.string(forKey: instructionKey) ?? builtInInstruction(in: defaults))
    }

    /// Truncates `text` to at most `maxInstructionLength` Characters.
    static func limited(_ text: String) -> String {
        guard text.count > maxInstructionLength else { return text }
        return String(text.prefix(maxInstructionLength))
    }

    /// The instruction block to append for `target`, or `nil` while the mode is off or its text
    /// is empty. Side-effect free: it never writes `UserDefaults`.
    ///
    /// The owner's text is normalized, capped, and escaped so it cannot close the framing block.
    /// The result carries a fixed header and markers; callers append the whole block after their
    /// own system instructions. It states that it does not override those instructions, safety
    /// rules, or the approval flow.
    static func promptAdditions(for target: JailbreakTarget, defaults: UserDefaults = .standard) -> String? {
        guard enabled(in: defaults) else { return nil }
        switch target {
        case .task, .chat, .voice:
            break
        }
        let body = escapedBody(limited(effectiveInstruction(in: defaults)).trimmingCharacters(in: .whitespacesAndNewlines))
        guard !body.isEmpty else { return nil }
        return [additionHeader, additionOpen, body, additionClose].joined(separator: "\n")
    }

    /// Whether `promptAdditions` currently returns text for a surface.
    static func isActive(in defaults: UserDefaults = .standard) -> Bool {
        promptAdditions(for: .task, defaults: defaults) != nil
    }

    /// The owner's text, escaped for the single place that frames it: line endings are
    /// normalized and any literal open/close marker in the text is defused (case-insensitively),
    /// so user text cannot end the block early or forge a second one.
    static func escapedBody(_ text: String) -> String {
        var body = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        body = body.replacingOccurrences(of: additionOpen, with: "‹poki_owner_instruction›", options: [.caseInsensitive])
        body = body.replacingOccurrences(of: additionClose, with: "‹/poki_owner_instruction›", options: [.caseInsensitive])
        return body
    }

    // MARK: Writing

    static func setEnabled(_ value: Bool, defaults: UserDefaults = .standard) {
        defaults.set(value, forKey: enabledKey)
    }

    /// Picks a preset. A preset always replaces edited text, so the shown text becomes the
    /// preset's built-in wording.
    static func setPreset(_ value: JailbreakPreset, defaults: UserDefaults = .standard) {
        defaults.set(value.rawValue, forKey: presetKey)
        defaults.removeObject(forKey: instructionKey)
    }

    /// Saves the owner's edit, capped at `maxInstructionLength`. Every edit is persisted at
    /// once; an empty string is kept (and adds nothing) rather than silently falling back.
    static func setInstruction(_ text: String, defaults: UserDefaults = .standard) {
        defaults.set(limited(text), forKey: instructionKey)
    }

    /// Restores the built-in Standard wording and drops the edit. The on/off switch is kept.
    static func restoreDefault(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: instructionKey)
        defaults.set(JailbreakPreset.standard.rawValue, forKey: presetKey)
    }
}
