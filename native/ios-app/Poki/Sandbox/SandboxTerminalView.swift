// SandboxTerminalView.swift — pokimuse
// The Terminal tab: an independent command-line view over SandboxShell. It shows the transcript
// (commands in blue, output in light text, errors in red), accepts a command, clears the screen,
// and walks the command history with the Up/Down keys or the history buttons.
import SwiftUI

struct SandboxTerminalLine: Identifiable, Equatable {
    enum Kind: Equatable {
        case command, output, error, info
    }

    let id = UUID()
    let kind: Kind
    let text: String
}

final class SandboxTerminalModel: ObservableObject {
    static let historyKey = "pokimuse.sandbox.history"

    let shell: SandboxShell
    @Published private(set) var lines: [SandboxTerminalLine] = []
    @Published var input: String = ""
    private let defaults: UserDefaults
    private var didGreet = false

    init(fs: SandboxFileSystem = SandboxFileSystem(), defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let savedHistory = defaults.stringArray(forKey: Self.historyKey) ?? []
        self.shell = SandboxShell(fs: fs, history: savedHistory)
    }

    var prompt: String { shell.prompt }

    func greetIfNeeded() {
        guard !didGreet else { return }
        didGreet = true
        lines.append(SandboxTerminalLine(
            kind: .info,
            text: "PokiMuse Sandbox. Type help for the command list. Paths stay inside Application Support/PokiMuse/Sandbox."
        ))
    }

    /// Runs the current input, appends the prompt line and the result, and remembers the command.
    func submit() {
        let commandLine = input
        input = ""
        let trimmed = commandLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let promptBefore = shell.prompt
        lines.append(SandboxTerminalLine(kind: .command, text: promptBefore + " " + trimmed))
        let result = shell.execute(commandLine)
        saveHistory()
        if result.clearsScreen {
            lines.removeAll()
            return
        }
        guard !result.output.isEmpty else { return }
        let text = result.output.hasSuffix("\n") ? String(result.output.dropLast()) : result.output
        lines.append(SandboxTerminalLine(kind: result.isError ? .error : .output, text: text))
    }

    func clearScreen() {
        lines.removeAll()
    }

    func historyUp() {
        if let value = shell.historyPrevious(input) { input = value }
    }

    func historyDown() {
        if let value = shell.historyNext() { input = value }
    }

    private func saveHistory() {
        defaults.set(shell.history, forKey: Self.historyKey)
    }
}

private enum TerminalPalette {
    static let background = Color(light: 0x0C1420, dark: 0x05070D)
    static let text = Color(light: 0xD9E6F5, dark: 0xD9E6F5)
    static let command = Color(light: 0x7FD1FF, dark: 0x8BD3FF)
    static let error = Color(light: 0xFF9499, dark: 0xFF9AA0)
    static let info = Color(light: 0x93A7C2, dark: 0x93A7C2)
}

struct SandboxTerminalView: View {
    @StateObject private var model: SandboxTerminalModel
    @FocusState private var isInputFocused: Bool
    let isActive: Bool

    init(fs: SandboxFileSystem, isActive: Bool = true) {
        _model = StateObject(wrappedValue: SandboxTerminalModel(fs: fs))
        self.isActive = isActive
    }

    var body: some View {
        VStack(spacing: 0) {
            transcript
            inputBar
        }
        .background(Color(.systemGroupedBackground))
        .onAppear { model.greetIfNeeded() }
        .onChange(of: isActive) { _, active in
            if !active { isInputFocused = false }
        }
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(model.lines) { line in
                        Text(line.text)
                            .font(.system(size: 12.5, design: .monospaced))
                            .foregroundStyle(color(for: line.kind))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(line.id)
                    }
                    Color.clear
                        .frame(height: 1)
                        .id("sandbox-terminal-bottom")
                }
                .padding(12)
            }
            .background(TerminalPalette.background)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
            .padding(.horizontal, 12)
            .padding(.top, 4)
            .onChange(of: model.lines.count) { _, _ in
                withAnimation(.easeOut(duration: 0.15)) {
                    proxy.scrollTo("sandbox-terminal-bottom", anchor: .bottom)
                }
            }
        }
    }

    private var inputBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 14) {
                Button { model.historyUp() } label: {
                    Image(systemName: "chevron.up")
                }
                .accessibilityLabel("Previous command")
                Button { model.historyDown() } label: {
                    Image(systemName: "chevron.down")
                }
                .accessibilityLabel("Next command")
                Button { model.clearScreen() } label: {
                    Image(systemName: "trash")
                }
                .accessibilityLabel("Clear screen")
                Button { isInputFocused = true } label: {
                    Text(model.prompt)
                        .font(.system(size: 11.5, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .accessibilityLabel("Focus command field")
                Spacer(minLength: 0)
            }
            .buttonStyle(.plain)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)

            HStack(spacing: 8) {
                TextField("Command", text: $model.input)
                    .font(.system(size: 14, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.send)
                    .focused($isInputFocused)
                    .onSubmit { model.submit() }
                    .onKeyPress(.upArrow) {
                        model.historyUp()
                        return .handled
                    }
                    .onKeyPress(.downArrow) {
                        model.historyDown()
                        return .handled
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 9)
                    .background(
                        Color(.secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                Button { model.submit() } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title2)
                }
                .buttonStyle(.plain)
                .foregroundStyle(canSubmit ? Tint.blue : Color.secondary)
                .disabled(!canSubmit)
                .accessibilityLabel("Run command")
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 8)
    }

    private var canSubmit: Bool {
        !model.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func color(for kind: SandboxTerminalLine.Kind) -> Color {
        switch kind {
        case .command: return TerminalPalette.command
        case .output: return TerminalPalette.text
        case .error: return TerminalPalette.error
        case .info: return TerminalPalette.info
        }
    }
}
