// MuseModeView.swift — pokimuse
// The Muse sandbox screen: a native top bar (back to Poki automation, relay status) over the
// bundled nanoMuse Web UI. Relay settings live in a native sheet and never pass credentials
// or model configuration into the page.
import SwiftUI

struct MuseModeView: View {
    @Environment(\.modeController) private var modes
    @State private var relaySheet = false
    @State private var reloadToken = 0
    @State private var loaded = false
    @State private var failure: String?

    var body: some View {
        VStack(spacing: 0) {
            topBar
            if modes.relayUsesPlaintextHTTP { plaintextWarning }
            Divider()
            ZStack {
                MuseWebView(configJSON: modes.bridgeConfigJSON, remoteURL: modes.remoteWebURL, reloadToken: reloadToken,
                            onLoaded: { loaded = true; failure = nil },
                            onFailed: { message in failure = message })
                    .opacity(failure == nil ? 1 : 0)
                if let failure {
                    failureView(failure)
                } else if !loaded {
                    ProgressView().controlSize(.large)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.systemBackground))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground).ignoresSafeArea())
        .sheet(isPresented: $relaySheet) {
            RelaySettingsSheet().environment(\.modeController, modes)
        }
        .accessibilityIdentifier("modes.muse.screen")
    }

    private var topBar: some View {
        ZStack {
            VStack(spacing: 1) {
                Text(verbatim: ModeCopy.text(en: "Muse Sandbox", zhHans: "Muse 沙箱", zhHant: "Muse 沙箱"))
                    .font(.allo(.headline, .semibold))
                Text(verbatim: "nanoMuse · 0.1.0-alpha")
                    .font(.allo(.caption2)).foregroundStyle(.secondary)
            }
            HStack {
                Button { modes.hideMuseForNow() } label: {
                    HStack(spacing: 2) {
                        Image(systemName: "chevron.left").font(.system(size: 13, weight: .semibold))
                        Text(verbatim: "Poki").font(.allo(.subheadline, .semibold))
                    }
                    .padding(.vertical, 8).padding(.trailing, 8)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Tint.blueText)
                .accessibilityLabel(Text(verbatim: ModeCopy.text(en: "Back to Poki Automation", zhHans: "返回 Poki 自动化", zhHant: "返回 Poki 自動化")))
                .accessibilityIdentifier("modes.muse.back")
                Spacer(minLength: 8)
                Button { relaySheet = true } label: {
                    HStack(spacing: 6) {
                        Circle().fill(statusColor).frame(width: 8, height: 8)
                        Text(verbatim: modes.relayStatus.shortLabel).font(.allo(.footnote, .semibold)).lineLimit(1)
                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(Capsule().fill(Color(.secondarySystemFill)))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.primary)
                .accessibilityLabel(Text(verbatim: ModeCopy.text(en: "Muse relay settings", zhHans: "Muse Relay 设置", zhHant: "Muse Relay 設定")))
                .accessibilityIdentifier("modes.muse.relay")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color(.systemBackground))
    }

    private var plaintextWarning: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
            Text(verbatim: ModeCopy.text(
                en: "Plaintext http:// is for local/loopback debugging only. Use https:// for a remote relay.",
                zhHans: "明文 http:// 仅限本地/回环调试；远程 Relay 请使用 https://。",
                zhHant: "明文 http:// 僅限本機/回環偵錯；遠端 Relay 請使用 https://。"))
                .font(.allo(.caption))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .background(Tint.amberSoft)
        .foregroundStyle(Tint.amberInk)
        .accessibilityIdentifier("modes.muse.plaintext-warning")
    }

    private func failureView(_ message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 28, weight: .semibold)).foregroundStyle(Tint.amber)
            Text(verbatim: ModeCopy.text(en: "The Muse preview could not be loaded.", zhHans: "Muse 预览加载失败。", zhHant: "Muse 預覽載入失敗。"))
                .font(.allo(.headline, .semibold))
            Text(verbatim: message)
                .font(.allo(.footnote)).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button {
                failure = nil
                loaded = false
                reloadToken += 1
            } label: {
                Text(verbatim: ModeCopy.text(en: "Reload", zhHans: "重新加载", zhHant: "重新載入"))
                    .font(.allo(.subheadline, .semibold))
                    .padding(.horizontal, 18).padding(.vertical, 9)
                    .background(Capsule().fill(Tint.blue))
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("modes.muse.reload")
        }
        .padding(24)
    }

    private var statusColor: Color {
        switch modes.relayStatus {
        case .reachable: Tint.green
        case .checking: Tint.amber
        case .unreachable: Tint.red
        case .notConfigured, .unknown: Color(.systemGray3)
        }
    }
}

/// Native relay configuration. The address is saved only after validation (https by default,
/// plaintext http only for local/loopback hosts) and then checked against `/api/health`.
struct RelaySettingsSheet: View {
    @Environment(\.modeController) private var modes
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var loaded = false
    @FocusState private var editing: Bool

    private var plaintextWarningText: String {
        ModeCopy.text(
            en: "This address uses plaintext http://. It is allowed only because it is local or loopback; use https:// on any other network.",
            zhHans: "当前地址使用明文 http://。仅因它是本地或回环地址才被允许；其他网络请使用 https://。",
            zhHant: "目前位址使用明文 http://。僅因它是本機或回環位址才被允許；其他網路請使用 https://。")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(ModeCopy.text(en: "Relay or hub address", zhHans: "Relay / Hub 地址", zhHant: "Relay / Hub 位址"), text: $address)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .focused($editing)
                        .accessibilityIdentifier("modes.relay.field")
                    if let problem = modes.relayInputProblem {
                        Label { Text(verbatim: problem.message) } icon: { Image(systemName: "exclamationmark.triangle.fill") }
                            .font(.allo(.footnote)).foregroundStyle(Tint.red)
                            .accessibilityIdentifier("modes.relay.error")
                    }
                    Button {
                        editing = false
                        if modes.setRelayURL(address) { address = modes.relayURL }
                    } label: {
                        Label {
                            Text(verbatim: ModeCopy.text(en: "Save and test", zhHans: "保存并测试", zhHant: "儲存並測試"))
                        } icon: { Image(systemName: "antenna.radiowaves.left.and.right") }
                    }
                    .accessibilityIdentifier("modes.relay.save")
                    if !modes.relayURL.isEmpty {
                        Button(role: .destructive) {
                            modes.setRelayURL("")
                            address = ""
                        } label: {
                            Text(verbatim: ModeCopy.text(en: "Clear address", zhHans: "清除地址", zhHant: "清除位址"))
                        }
                        .accessibilityIdentifier("modes.relay.clear")
                    }
                } header: {
                    Text(verbatim: ModeCopy.text(en: "Relay / Hub", zhHans: "Relay / Hub 地址", zhHant: "Relay / Hub 位址"))
                } footer: {
                    Text(verbatim: ModeCopy.text(
                        en: "https:// is the default. Plain http:// is accepted only for local or loopback addresses and is shown as a warning. The app checks <address>/api/health and sends nothing else.",
                        zhHans: "默认使用 https://；明文 http:// 仅允许本地或回环地址，并会显示警告。应用只请求 <地址>/api/health 检查连通性，不发送其他内容。",
                        zhHant: "預設使用 https://；明文 http:// 僅允許本機或回環位址，並會顯示警告。應用只請求 <位址>/api/health 檢查連通性，不傳送其他內容。"))
                }
                Section {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Circle().fill(statusColor).frame(width: 9, height: 9)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: modes.relayStatus.shortLabel).font(.allo(.body, .semibold))
                            Text(verbatim: modes.relayStatus.detailText).font(.allo(.footnote)).foregroundStyle(.secondary)
                            if !modes.relayURL.isEmpty {
                                Text(verbatim: RelayAddressRules.displayLabel(modes.relayURL))
                                    .font(.allo(.caption).monospaced()).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .accessibilityIdentifier("modes.relay.status")
                    if modes.relayUsesPlaintextHTTP {
                        Label { Text(verbatim: plaintextWarningText) } icon: { Image(systemName: "exclamationmark.triangle.fill") }
                            .font(.allo(.footnote)).foregroundStyle(Tint.amberInk)
                    }
                    Button { modes.probeRelay() } label: {
                        Text(verbatim: ModeCopy.text(en: "Check again", zhHans: "重新检测", zhHant: "重新偵測"))
                    }
                    .disabled(modes.relayURL.isEmpty || modes.relayStatus == .checking)
                    .accessibilityIdentifier("modes.relay.recheck")
                } header: {
                    Text(verbatim: ModeCopy.text(en: "Connection", zhHans: "连接状态", zhHant: "連線狀態"))
                }
                Section {
                    Text(verbatim: ModeCopy.text(
                        en: "When the relay is reachable, Muse loads that relay's own same-origin Web UI. Without a reachable relay it falls back to the bundled nanoMuse static preview. No API key, token, or system prompt is injected into the page. The full native Muse/iSH sandbox and mid-task switching arrive in a later stage.",
                        zhHans: "Relay 可达时，Muse 直接加载该 relay 的同源 Web UI；没有可达 relay 时回退到随包内置的 nanoMuse 静态预览。不会向页面注入任何 API Key、token 或系统提示词。完整原生 Muse/iSH 沙箱与执行中切换在下一阶段加入。",
                        zhHant: "Relay 可達時，Muse 直接載入該 relay 的同源 Web UI；沒有可達 relay 時回退到隨包內建的 nanoMuse 靜態預覽。不會向頁面注入任何 API Key、token 或系統提示詞。完整原生 Muse/iSH 沙箱與執行中切換在下一階段加入。"))
                        .font(.allo(.footnote)).foregroundStyle(.secondary)
                }
            }
            .navigationTitle(Text(verbatim: ModeCopy.text(en: "Muse Relay", zhHans: "Muse Relay", zhHant: "Muse Relay")))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button { dismiss() } label: { Text(verbatim: ModeCopy.text(en: "Done", zhHans: "完成", zhHant: "完成")) }
                }
            }
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            address = modes.relayURL
        }
    }

    private var statusColor: Color {
        switch modes.relayStatus {
        case .reachable: Tint.green
        case .checking: Tint.amber
        case .unreachable: Tint.red
        case .notConfigured, .unknown: Color(.systemGray3)
        }
    }
}
