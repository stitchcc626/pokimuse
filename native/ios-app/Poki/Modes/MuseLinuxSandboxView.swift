// MuseLinuxSandboxView.swift — pokimuse
// The real built-in Linux sandbox for Muse: nanoMuse's iSH-ARM64 kernel and Alpine rootfs,
// running on this iPhone. The terminal runs commands through LinuxSandbox (the same path the
// agent's shell tool uses); no relay, WebView or network service is required to open it.
import SwiftUI

struct MuseLinuxSandboxView: View {
    var sessionID: String = "muse-sandbox"

    private let sandbox = LinuxSandbox.shared
    @State private var transcript: [TerminalBlock] = []
    @State private var command = ""
    @State private var running = false
    @State private var booted = false
    @State private var showingReset = false
    @FocusState private var fieldFocused: Bool

    struct TerminalBlock: Identifiable {
        let id = UUID()
        var text: String
        var isCommand: Bool
    }

    var body: some View {
        VStack(spacing: 0) {
            statusStrip
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(transcript) { block in
                            Text(verbatim: block.text)
                                .font(.system(.footnote, design: .monospaced))
                                .foregroundStyle(block.isCommand ? Color.accentColor : Color(.label))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(block.id)
                        }
                        if running {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text(verbatim: "正在运行…")
                                    .font(.system(.footnote, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(14)
                }
                .background(Color(.secondarySystemBackground))
                .scrollDismissesKeyboard(.interactively)
                .simultaneousGesture(TapGesture().onEnded { fieldFocused = false })
                .onChange(of: transcript.count) { _, _ in
                    if let last = transcript.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
                }
            }
            Divider()
            HStack(alignment: .top, spacing: 8) {
                Text(verbatim: "$")
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(.secondary)
                TextField("输入 Linux 命令", text: $command, axis: .vertical)
                    .font(.system(.body, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .lineLimit(1...4)
                    .focused($fieldFocused)
                    .onSubmit { run() }
                Button { run() } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.title2)
                }
                .disabled(running || command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityLabel(Text(verbatim: "运行命令"))
            }
            .padding(12)
        }
        .navigationTitle(Text(verbatim: "Muse Linux 沙箱"))
        .navigationBarTitleDisplayMode(.inline)
        .task { await boot() }
        .onDisappear { fieldFocused = false }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { fieldFocused = false }
            }
        }
        .confirmationDialog("重置 Linux 环境？", isPresented: $showingReset, titleVisibility: .visible) {
            Button("重置并清除用户数据", role: .destructive) { resetRootfs() }
            Button("取消", role: .cancel) {}
        } message: {
            Text(verbatim: "将删除已解压的 Alpine rootfs 和 /root 用户数据。iSH 内核已启动时，需要重新打开 App 才能再次使用 Linux。")
        }
        .accessibilityIdentifier("modes.muse.linux")
    }

    private var statusStrip: some View {
        HStack(spacing: 8) {
            Image(systemName: "terminal.fill").foregroundStyle(Tint.blueText)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: "内置 Linux · iSH ARM64")
                    .font(.allo(.footnote, .semibold))
                Text(verbatim: LinuxRootfsManager.shared.isInstalled ? "Alpine rootfs 已就绪" : "首次启动会解压 Alpine rootfs")
                    .font(.allo(.caption2))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if fieldFocused {
                Button { fieldFocused = false } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "keyboard.chevron.compact.down")
                        Text("Done")
                    }
                    .font(.allo(.footnote, .semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Tint.blueText)
                .accessibilityLabel(Text(verbatim: ModeCopy.text(en: "Dismiss Keyboard", zhHans: "收起键盘", zhHant: "收起鍵盤")))
                .accessibilityIdentifier("muse.linux.keyboardDone")
            }
            Button { transcript.removeAll() } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: "清空终端"))
            Button { showingReset = true } label: {
                Image(systemName: "arrow.counterclockwise")
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: "重置 Linux 环境"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(.systemBackground))
    }

    private func boot(force: Bool = false) async {
        guard force || !booted else { return }
        guard !running else { return }
        booted = true
        running = true
        let result = await sandbox.run(
            session: sessionID,
            command: "printf 'PokiMuse Linux (iSH ARM64) \\n'; uname -a; (cat /etc/os-release 2>/dev/null || true) | head -4; pwd; ls -la",
            timeout: 120)
        append(result.output)
        if result.exitCode != 0 && result.output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            append("Linux 沙箱启动失败（exit \(result.exitCode)）")
        }
        running = false
    }

    private func run() {
        let line = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty, !running else { return }
        command = ""
        transcript.append(TerminalBlock(text: "$ " + line, isCommand: true))
        running = true
        Task {
            let result = await sandbox.run(session: sessionID, command: line, timeout: 180)
            append(result.output)
            if result.timedOut { append("命令超时，已终止。") }
            running = false
        }
    }

    private func resetRootfs() {
        do {
            try LinuxRootfsManager.shared.reset(keepUserData: false)
            transcript.removeAll()
            append("已重置 Alpine rootfs。请重新打开 App 后再次进入 Muse 沙箱。")
        } catch {
            append("重置失败：\(error.localizedDescription)")
        }
    }

    private func append(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .newlines)
        guard !trimmed.isEmpty else { return }
        transcript.append(TerminalBlock(text: trimmed, isCommand: false))
    }
}
