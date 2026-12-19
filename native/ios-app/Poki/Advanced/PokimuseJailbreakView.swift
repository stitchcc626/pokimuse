import Foundation
import SwiftUI

/// Settings › Advanced › Jailbreak: the Model Jailbreak switch, the preset picker and the
/// owner's own added system instruction.
///
/// Every change is written to `UserDefaults` from the binding's setter, so the next request reads
/// the new value; there is no Save button. The page applies `settingsPage()` itself: link it as
/// `NavigationLink { PokimuseJailbreakView() }`.
struct PokimuseJailbreakView: View {
    private let defaults: UserDefaults
    @State private var enabled: Bool
    @State private var preset: JailbreakPreset
    @State private var instruction: String
    @State private var customized: Bool

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        _enabled = State(initialValue: JailbreakMode.enabled(in: defaults))
        _preset = State(initialValue: JailbreakMode.preset(in: defaults))
        _instruction = State(initialValue: JailbreakMode.effectiveInstruction(in: defaults))
        _customized = State(initialValue: JailbreakMode.customized(in: defaults))
    }

    var body: some View {
        Form {
            Section {
                NavigationLink {
                    DevicePrivilegeView()
                } label: {
                    SettingsRow(
                        title: LocalizedStringKey(DevicePrivilegeCopy.rowTitle),
                        caption: LocalizedStringKey(DevicePrivilegeCopy.rowCaption),
                        symbol: "lock.shield"
                    )
                }
                .accessibilityIdentifier("advanced.deviceCapabilities")
            } header: {
                header(JailbreakCopy.deviceSectionTitle)
            } footer: {
                Text(verbatim: JailbreakCopy.sectionFooter)
                    .settingsFooter()
            }

            Section {
                Toggle(JailbreakCopy.enabledTitle, isOn: enabledBinding)
                    .accessibilityIdentifier("advanced.jailbreak.enabled")
            } header: {
                header(JailbreakCopy.sectionTitle)
            } footer: {
                Text(verbatim: JailbreakCopy.toggleFooter)
                    .settingsFooter()
            }

            Section {
                Picker(JailbreakCopy.presetTitle, selection: presetBinding) {
                    ForEach(JailbreakPreset.allCases) { item in
                        Text(verbatim: JailbreakCopy.presetName(for: item)).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("advanced.jailbreak.preset")
            } header: {
                header(JailbreakCopy.presetSectionTitle)
            } footer: {
                Text(verbatim: JailbreakCopy.presetFooter)
                    .settingsFooter()
            }

            Section {
                TextField(JailbreakCopy.placeholder, text: instructionBinding, axis: .vertical)
                    .lineLimit(8...20)
                    .accessibilityIdentifier("advanced.jailbreak.instruction")
                HStack {
                    Spacer()
                    Text(verbatim: "\(instruction.count) / \(JailbreakMode.maxInstructionLength)")
                        .font(.allo(.caption))
                        .foregroundStyle(Color(.secondaryLabel))
                        .monospacedDigit()
                        .accessibilityIdentifier("advanced.jailbreak.count")
                }
                Button(JailbreakCopy.restoreTitle) { restoreDefault() }
                    .disabled(atDefault)
                    .accessibilityIdentifier("advanced.jailbreak.restore")
            } header: {
                HStack(spacing: 8) {
                    header(JailbreakCopy.instructionSectionTitle)
                    if customized {
                        Text(verbatim: JailbreakCopy.editedBadge)
                            .textCase(nil)
                            .font(.allo(.caption, .semibold))
                            .foregroundStyle(Tint.blueText)
                    }
                }
            } footer: {
                Text(verbatim: statusNote)
                    .settingsFooter()
            }
        }
        .settingsPage()
        .navigationTitle(Text(verbatim: JailbreakCopy.title))
        .navigationBarTitleDisplayMode(.inline)
    }

    private var enabledBinding: Binding<Bool> {
        Binding(get: { enabled }, set: { next in
            enabled = next
            JailbreakMode.setEnabled(next, defaults: defaults)
        })
    }

    private var presetBinding: Binding<JailbreakPreset> {
        Binding(get: { preset }, set: { next in
            preset = next
            JailbreakMode.setPreset(next, defaults: defaults)
            instruction = next.instruction
            customized = false
        })
    }

    private var instructionBinding: Binding<String> {
        Binding(get: { instruction }, set: { next in
            let capped = JailbreakMode.limited(next)
            instruction = capped
            customized = true
            JailbreakMode.setInstruction(capped, defaults: defaults)
        })
    }

    private var atDefault: Bool { preset == .standard && !customized }

    private var statusNote: String {
        guard enabled else { return JailbreakCopy.disabledNote }
        return instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? JailbreakCopy.emptyNote : JailbreakCopy.activeNote
    }

    private func restoreDefault() {
        JailbreakMode.restoreDefault(defaults: defaults)
        preset = .standard
        instruction = JailbreakPreset.standard.instruction
        customized = false
    }

    private func header(_ text: String) -> some View {
        Text(verbatim: text).textCase(nil).settingsHeader()
    }
}

/// Copy for the Jailbreak page, kept beside the view so the module stays self-contained; the
/// shared string catalog is owned by the integration lead. Follows the app's three languages.
private enum JailbreakCopy {
    private static func pick(_ zhHans: String, _ zhHant: String, _ en: String) -> String {
        let language = AppLocalization.language
        if language.hasPrefix("zh-Hant") { return zhHant }
        if language.hasPrefix("zh") { return zhHans }
        return en
    }

    static var title: String { pick("破甲", "破甲", "Jailbreak") }
    static var deviceSectionTitle: String { pick("设备能力", "装置能力", "Device Capabilities") }
    static var sectionFooter: String {
        pick(
            "这里只调整模型的附加系统指令；设备的基础能力与越狱增强状态在“能力与权限”中查看。",
            "這裡只調整模型的附加系統指令；裝置的基礎能力與越獄增強狀態在「能力與權限」中檢視。",
            "This page only adjusts the model's added system instruction. The device's basic capabilities and jailbreak enhancement status are under Device Capabilities."
        )
    }
    static var sectionTitle: String { pick("模型破甲", "模型破甲", "Model Jailbreak") }
    static var enabledTitle: String { pick("启用破甲", "啟用破甲", "Enable Jailbreak") }
    static var toggleFooter: String {
        pick(
            "默认关闭。开启后，下方文本会作为附加系统指令，与系统的安全规则和审批流程并行加入任务、对话与语音的系统提示词，随每次请求发送给模型；它不替代、也不覆盖这些规则。这会增加 token 消耗，并可能改变模型的行为与输出风格。",
            "預設關閉。開啟後，下方文字會作為附加系統指令，與系統的安全規則和審批流程並行加入任務、對話與語音的系統提示詞，隨每次請求傳送給模型；它不取代、也不覆蓋這些規則。這會增加 token 消耗，並可能改變模型的行為與輸出風格。",
            "Off by default. When on, the text below is appended to the system instructions for tasks, chat, and voice as an extra system instruction, alongside the system safety rules and approval flow; it never replaces or overrides them, and it is sent with every request. This uses more tokens and may change how the model behaves and replies."
        )
    }
    static var presetTitle: String { pick("预设", "預設", "Preset") }
    static var presetSectionTitle: String { pick("破甲预设", "破甲預設", "Jailbreak Preset") }
    static var presetFooter: String {
        pick(
            "切换预设会替换下方的文本；之后仍可继续修改。",
            "切換預設會取代下方的文字；之後仍可繼續修改。",
            "Choosing a preset replaces the text below; you can edit it again afterwards."
        )
    }
    static func presetName(for preset: JailbreakPreset) -> String {
        switch preset {
        case .standard: pick("标准", "標準", "Standard")
        case .strict: pick("严格", "嚴格", "Strict")
        case .research: pick("研究", "研究", "Research")
        }
    }
    static var instructionSectionTitle: String { pick("附加系统指令", "附加系統指令", "Additional System Instruction") }
    static var editedBadge: String { pick("已修改", "已修改", "Edited") }
    static var placeholder: String {
        pick("输入要附加的系统指令", "輸入要附加的系統指令", "Enter the system instruction to append")
    }
    static var restoreTitle: String { pick("恢复默认", "恢復預設", "Restore Default") }
    static var disabledNote: String {
        pick(
            "已关闭：文本会保留但不会发送；打开开关后从下一次请求起生效。",
            "已關閉：文字會保留但不會傳送；開啟開關後從下一次請求起生效。",
            "Off: the text is kept but not sent. Turning the switch on applies it from the next request."
        )
    }
    static var emptyNote: String {
        pick(
            "文本为空：即使开关打开，也不会附加任何指令。",
            "文字為空：即使開關開啟，也不會附加任何指令。",
            "The text is empty, so nothing is added even while the switch is on."
        )
    }
    static var activeNote: String {
        pick(
            "修改即时保存，并从下一次请求起生效，最长 \(JailbreakMode.maxInstructionLength) 字符；恢复默认会回到“标准”预设并清除你的修改。",
            "修改即時儲存，並從下一次請求起生效，最長 \(JailbreakMode.maxInstructionLength) 字元；恢復預設會回到「標準」預設並清除你的修改。",
            "Changes are saved at once and apply from the next request, up to \(JailbreakMode.maxInstructionLength) characters. Restore Default returns to the Standard preset and clears your edits."
        )
    }
}
