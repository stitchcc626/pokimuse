// MuseLinuxSandboxView.swift — pokimuse
// The real built-in Linux sandbox for Muse: nanoMuse's iSH-ARM64 kernel and Alpine rootfs,
// running on this iPhone. The terminal renders the shared MuseSandboxRuntime transcript live,
// so output streamed by running chat tools and manual commands appears here as it arrives.
import SwiftUI

struct MuseLinuxSandboxView: View {
    var sessionID: String = MuseSandboxTools.workspaceSession

    @State private var command = ""
    @State private var manualRunning = false
    @State private var booted = false
    @State private var showingReset = false
    @State private var showingRawOutput = false
    @FocusState private var fieldFocused: Bool

    private var runtime: MuseSandboxRuntime { MuseSandboxRuntime.shared }
    private let runningAnchor = "muse.terminal.running"

    var body: some View {
        VStack(spacing: 0) {
            statusStrip
            Divider()
            timelineView
            Divider()
            rawOutputToggle
            if showingRawOutput {
                Divider()
                terminalScroll
                    .frame(maxHeight: 190)
            }
            Divider()
            inputBar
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
            Button("重置并清除用户数据", role: .destructive) {
                Task { await resetRootfs() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(verbatim: "将删除已解压的 Alpine rootfs 和 /root 用户数据。iSH 内核已启动时，需要重新打开 App 才能再次使用 Linux。")
        }
        .accessibilityIdentifier("modes.muse.linux")
    }

    // MARK: - Timeline (primary process view)

    /// Grouped execution chain with full detail: one collapsed row per model run, expandable to
    /// single-line detail rows whose tap reveals the complete monospaced, selectable content.
    /// Uses the same component (and per-session expansion memory) as the chat inline panel.
    private var timelineView: some View {
        MuseSandboxExecutionChainView(
            items: runtime.timeline,
            sessionID: sessionID,
            style: .full,
            maxHeight: nil,
            autoScroll: true,
            emptyText: runtime.lines.isEmpty && runtime.activity == nil && !manualRunning
                ? "沙箱命令输出会实时显示在这里…"
                : "思考与命令过程会显示在这里…",
            showsBulkActions: true,
            scalesMessageText: false
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var rawOutputToggle: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.15)) { showingRawOutput.toggle() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "terminal")
                    .foregroundStyle(Tint.green)
                Text(verbatim: "原始输出")
                Text(verbatim: "(\(runtime.lines.count))")
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
                Spacer(minLength: 4)
                Image(systemName: showingRawOutput ? "chevron.up" : "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
            }
            .font(.allo(.footnote, .semibold))
            .foregroundStyle(Color(.secondaryLabel))
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: "原始终端输出"))
        .accessibilityValue(Text(verbatim: showingRawOutput ? "展开" : "收起"))
        .accessibilityIdentifier("muse.terminal.rawToggle")
    }

    // MARK: - Terminal

    private var terminalScroll: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(runtime.lines) { line in
                            Text(verbatim: line.text)
                                .font(.system(.footnote, design: .monospaced))
                                .foregroundStyle(color(for: line.kind))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(line.id)
                        }
                    }
                    if runtime.lines.isEmpty && runtime.activity == nil && !manualRunning {
                        Text(verbatim: "沙箱命令输出会实时显示在这里…")
                            .font(.system(.footnote, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if runtime.activity != nil || manualRunning {
                        runningIndicator
                            .id(runningAnchor)
                    }
                }
                .padding(14)
            }
            .background(Color(.secondarySystemBackground))
            .scrollDismissesKeyboard(.interactively)
            .simultaneousGesture(TapGesture().onEnded { fieldFocused = false })
            .onAppear { scrollToBottom(proxy, animated: false) }
            .onChange(of: runtime.lines.last?.id) { _, _ in
                scrollToBottom(proxy, animated: true)
            }
            .onChange(of: runtime.activity?.token) { _, _ in
                scrollToBottom(proxy, animated: true)
            }
            .accessibilityIdentifier("muse.terminal.output")
        }
    }

    @ViewBuilder
    private var runningIndicator: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let activity = runtime.activity {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(verbatim: activity.title)
                        .font(.system(.footnote, design: .monospaced))
                        .foregroundStyle(Color(.label))
                        .lineLimit(2)
                    TimelineView(.periodic(from: activity.startedAt, by: 1)) { context in
                        Text(verbatim: "\(elapsedSeconds(since: activity.startedAt, now: context.date))s")
                            .font(.system(.footnote, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if manualRunning {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(verbatim: "正在运行…")
                        .font(.system(.footnote, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func color(for kind: MuseSandboxTerminalLine.Kind) -> Color {
        switch kind {
        case .command: return Tint.blueText
        case .output: return Color(.label)
        case .info: return Color(.secondaryLabel)
        case .success: return Tint.green
        case .error: return Tint.red
        }
    }

    private func elapsedSeconds(since start: Date, now: Date) -> Int {
        max(0, Int(now.timeIntervalSince(start)))
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy, animated: Bool) {
        let target: AnyHashable? = (runtime.activity != nil || manualRunning) ? AnyHashable(runningAnchor) : runtime.lines.last.map { AnyHashable($0.id) }
        guard let target else { return }
        if animated {
            withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(target, anchor: .bottom) }
        } else {
            proxy.scrollTo(target, anchor: .bottom)
        }
    }

    // MARK: - Status strip

    private var statusStrip: some View {
        HStack(spacing: 8) {
            Image(systemName: "terminal.fill").foregroundStyle(Tint.blueText)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: "内置 Linux · iSH ARM64")
                    .font(.allo(.footnote, .semibold))
                Text(verbatim: statusSubtitle)
                    .font(.allo(.caption2))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .truncationMode(.tail)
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
            Button { runtime.clearTerminal(includingTimeline: true) } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: "清空终端与时间线"))
            .accessibilityIdentifier("muse.linux.clear")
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

    private var statusSubtitle: String {
        if let activity = runtime.activity {
            return "正在执行：\(activity.title)"
        }
        if manualRunning {
            return "正在运行手动命令"
        }
        switch runtime.readiness {
        case .ready:
            return "Alpine Linux 已就绪 · \(MuseSandboxRuntime.workspacePath)"
        case .rootfsInstalled:
            return "Alpine rootfs 已安装 · 正在准备 · \(MuseSandboxRuntime.workspacePath)"
        case .notInstalled:
            return "首次启动会解压 Alpine rootfs · \(MuseSandboxRuntime.workspacePath)"
        }
    }

    // MARK: - Input bar

    private var inputBar: some View {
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
                .onSubmit { runManual() }
            Button { runManual() } label: {
                Image(systemName: "arrow.up.circle.fill").font(.title2)
            }
            .disabled(manualRunning || command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityLabel(Text(verbatim: "运行命令"))
        }
        .padding(12)
    }

    // MARK: - Actions

    @MainActor
    private func boot() async {
        guard !booted else { return }
        booted = true
        do {
            try await LinuxSandbox.shared.prepare()
        } catch {
            MuseSandboxRuntime.shared.appendError("Linux 沙箱启动失败：\(error.localizedDescription)")
        }
        await MuseSandboxRuntime.shared.refreshReadiness()
    }

    @MainActor
    private func runManual() {
        let line = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty, !manualRunning else { return }
        command = ""
        let start = Date()
        let token = runtime.startManualCommand(command: line, at: start)
        manualRunning = true
        runtime.appendCommand(token: token, command: line, at: start)
        Task { @MainActor in
            let result = await LinuxSandbox.shared.run(
                session: sessionID,
                command: line,
                timeout: 180,
                owner: LinuxSandbox.terminalOwner,
                onLine: { output in
                    if Thread.isMainThread {
                        MainActor.assumeIsolated {
                            MuseSandboxRuntime.shared.appendOutput(token: token, line: output)
                        }
                    } else {
                        Task { @MainActor in
                            MuseSandboxRuntime.shared.appendOutput(token: token, line: output)
                        }
                    }
                }
            )
            let end = Date()
            runtime.appendExit(token: token, exitCode: result.exitCode, timedOut: result.timedOut, duration: end.timeIntervalSince(start), at: end)
            runtime.finishCommand(token: token, failed: result.exitCode != 0 || result.timedOut, at: end)
            manualRunning = false
            await runtime.refreshReadiness()
        }
    }

    @MainActor
    private func resetRootfs() async {
        do {
            // Through the sandbox actor: it cancels and awaits in-flight commands
            // before the rootfs tree they run against is deleted.
            try await LinuxSandbox.shared.resetRootfs(keepUserData: false)
            runtime.clearTerminal(includingTimeline: true)
            if LinuxRootfsManager.shared.didResetWhileBooted {
                runtime.appendInfo("已重置 Alpine rootfs。请重新打开 App 后再次进入 Muse 沙箱。")
            } else {
                runtime.appendInfo("已重置 Alpine rootfs，下次进入 Muse 沙箱时会重新解压。")
            }
            await runtime.refreshReadiness()
        } catch {
            runtime.appendError("重置失败：\(error.localizedDescription)")
        }
    }
}
