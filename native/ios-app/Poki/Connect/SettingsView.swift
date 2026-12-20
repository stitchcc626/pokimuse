import PokiCore
import SwiftUI

/// Settings, the sheet behind Home's gear (ESP-139 board 04): this iPhone, the runner, and setup and
/// diagnostics. White cards on the blue.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var path: [SettingsRoute]
    var openSetup: () -> Void

    init(start: [SettingsRoute] = [], openSetup: @escaping () -> Void) {
        _path = State(initialValue: start)
        self.openSetup = openSetup
    }

    var body: some View {
        NavigationStack(path: $path) {
            SettingsHome(openSetup: openSetup, done: { dismiss() })
                .navigationDestination(for: SettingsRoute.self) { route in
                    SettingsDestination(route: route, push: { path.append($0) }, pop: { if !path.isEmpty { path.removeLast() } })
                }
        }
        .presentationDragIndicator(.visible)
    }
}

enum SettingsRoute: Hashable {
    case diagnostics, log, activityPreview, memory
    /// A page under Memory: About You, an app, Recent Updates.
    case memoryPage(MemoryPage)
}

/// The page for a settings route, in whichever navigation stack pushed it.
struct SettingsDestination: View {
    var route: SettingsRoute
    var push: (SettingsRoute) -> Void
    var pop: () -> Void
    var body: some View {
        switch route {
        // Diagnostics pushes its own pages (Log, Live Activity Preview) and pops itself.
        case .diagnostics: DiagnosticsView(path: Binding(get: { [.diagnostics] }, set: { new in
            if new.count > 1, let last = new.last { push(last) } else if new.isEmpty { pop() }
        }))
        case .log: LogView(back: pop)
        case .memory: MemoryView(back: pop)
        case .memoryPage(let page): MemoryDestination(page: page)
        case .activityPreview: ActivityPreview()
        }
    }
}

/// Settings: this iPhone, the runner and this iPhone's setup.
struct SettingsHome: View {
    @Environment(AppModel.self) private var model
    var openSetup: () -> Void
    var done: (() -> Void)? = nil

    var body: some View {
        @Bindable var model = model
        Form {
            // The in-process path has no Poki Runner to start or stop (ESP-152).
            if model.automationPath == .runner {
                Section {
                    LabeledContent("Runner", value: Health.runner(model).word)
                    Picker("Stop When Idle For", selection: $model.idleStopSeconds) {
                        ForEach(Self.idleChoices, id: \.0) { Text($0.1).tag($0.0) }
                    }
                    if model.runnerPaused {
                        Button("Start Now") { model.wakeRunner() }
                    } else {
                        Button("Stop Runner", role: .destructive) { model.pauseRunner() }.disabled(!model.approvals.isEmpty)
                    }
                } header: {
                    Group {
                        Text("Runner")
                    }
                    .settingsHeader()
                } footer: {
                    Group {
                        Text("iOS shows the automation banner only while the runner is active. Poki starts it when needed and stops it when idle. Don’t close Poki Runner while an agent is working.")
                    }
                    .settingsFooter()
                }
            }

            Section {
                let done = SetupStep.shown.filter(model.isDone).count
                let total = SetupStep.shown.count
                Button(action: openSetup) {
                    LabeledContent("Setup") {
                        Text("\(done) of \(total)").foregroundStyle(done == total ? Color.green : Color.secondary)
                    }
                }
                .foregroundStyle(Color(.label))
            } header: {
                Group {
                    Text("This iPhone")
                }
                .settingsHeader()
            } footer: {
                Group {
                    Text(model.automationPath == .inProcess
                         ? "iOS shows the automation banner only while Poki’s automation session is open. Poki opens it when an agent asks and closes it when idle. Memory stores skills and notes shared across agents."
                         : "Memory stores skills and notes shared across agents. Diagnostics: logs, checks, background hold, addresses, and Live Activity preview.")
                }
                .settingsFooter()
            }
        }
        .navigationTitle(AppLocalization.text("Settings"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let done { ToolbarItem(placement: .confirmationAction) { Button("Done", action: done) } }
        }
    }

    static let idleChoices: [(Int, LocalizedStringKey)] = [
        (30, "30 seconds"), (60, "1 minute"), (120, "2 minutes"), (300, "5 minutes"), (0, "Never"),
    ]
}
