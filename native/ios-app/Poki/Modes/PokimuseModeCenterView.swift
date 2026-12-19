// PokimuseModeCenterView.swift — pokimuse
// The Mode tab: hosts the existing three-way HomeModePicker, shows the mode in effect and
// the relay status, explains Auto, and offers a button into the Muse sandbox tab.
import SwiftUI

struct PokimuseModeCenterView: View {
    @Environment(\.modeController) private var modes
    /// Switches to the Sandbox tab (the Muse Linux sandbox). RootView supplies this.
    var openMuseSandbox: () -> Void = {}

    var body: some View {
        Form {
            Section {
                HomeModePicker()
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            } header: {
                header(ModeCopy.text(en: "Starting mode", zhHans: "启动模式", zhHant: "啟動模式"))
            } footer: {
                Text(verbatim: ModeCopy.text(
                    en: "The choice is saved and applies at the next launch. Auto asks the configured model once at launch.",
                    zhHans: "选择会保存，并在下次启动时生效。自动模式会在启动时请求当前模型决策一次。",
                    zhHant: "選擇會儲存，並在下次啟動時生效。自動模式會在啟動時請求目前模型決策一次。"))
                    .settingsFooter()
            }

            Section {
                statusRow(ModeCopy.text(en: "Current mode", zhHans: "当前模式", zhHant: "目前模式"),
                          value: modes.active.title,
                          identifier: "modes.center.active")
                statusRow(ModeCopy.text(en: "Saved choice", zhHans: "已保存选择", zhHant: "已儲存選擇"),
                          value: modes.preference.title,
                          identifier: "modes.center.preference")
            } header: {
                header(ModeCopy.text(en: "Now", zhHans: "当前状态", zhHant: "目前狀態"))
            }

            Section {
                Text(verbatim: PokiMode.auto.detail)
                    .font(.allo(.footnote))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if modes.preference == .auto {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        if modes.isDeciding { ProgressView().controlSize(.mini) }
                        Text(verbatim: modes.autoStatusText)
                            .font(.allo(.footnote))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityIdentifier("modes.center.auto")
                }
            } header: {
                header(ModeCopy.text(en: "Auto mode", zhHans: "自动模式", zhHant: "自動模式"))
            }

            Section {
                Button {
                    openMuseSandbox()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "shippingbox.fill")
                            .font(.system(size: 17, weight: .semibold))
                        Text(verbatim: ModeCopy.text(en: "Open Muse Sandbox", zhHans: "进入 Muse 沙箱", zhHant: "進入 Muse 沙箱"))
                            .font(.allo(.body, .semibold))
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .foregroundStyle(Tint.blueText)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("modes.center.openSandbox")
            }
        }
        .settingsPage()
        .navigationTitle(Text(verbatim: ModeCopy.text(en: "Mode", zhHans: "模式", zhHant: "模式")))
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("modes.center")
    }

    private func statusRow(_ title: String, value: String, identifier: String) -> some View {
        LabeledContent {
            Text(verbatim: value)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
        } label: {
            Text(verbatim: title)
        }
        .accessibilityIdentifier(identifier)
    }

    private func header(_ title: String) -> some View {
        Text(verbatim: title)
            .textCase(nil)
            .settingsHeader()
    }
}
