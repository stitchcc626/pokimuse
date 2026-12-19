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
                    en: "The choice is saved. Muse only runs sandbox tools and never opens iPhone apps; Poki only operates iPhone apps and never runs sandbox tools. Auto asks the configured model once at launch, then routes each message (tags first, then quick open-app requests to Poki, then sandbox keywords to Muse, else the current mode).",
                    zhHans: "选择会保存。Muse 只运行沙箱工具，绝不打开 iPhone 应用；Poki 只操作 iPhone 应用，绝不运行沙箱工具。自动模式在启动时请求当前模型决策一次，之后逐条消息路由（先看标签，其次打开应用等快捷请求走 Poki，沙箱关键词走 Muse，否则保持当前模式）。",
                    zhHant: "選擇會儲存。Muse 只執行沙箱工具，絕不開啟 iPhone 應用；Poki 只操作 iPhone 應用，絕不執行沙箱工具。自動模式在啟動時請求目前模型決策一次，之後逐條訊息路由（先看標籤，其次開啟應用等快捷請求走 Poki，沙箱關鍵詞走 Muse，否則保持目前模式）。"))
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
                    Text(verbatim: ModeCopy.text(
                        en: "Force one turn with @沙箱执行 (Muse Sandbox) or @poki执行 (Poki Automation).",
                        zhHans: "用 @沙箱执行（Muse 沙箱）或 @poki执行（Poki 自动化）指定单轮模式。",
                        zhHant: "用 @沙箱执行（Muse 沙箱）或 @poki执行（Poki 自動化）指定單輪模式。"))
                        .font(.allo(.footnote))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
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
