// MuseGoals.swift — pokimuse
// A compact port of nanoMuse's goals idea into the Poki app: the owner keeps a few active
// goals, and the chat prompt is told about them as background priorities without creating tasks.
import Foundation
import SwiftUI

struct MuseGoal: Codable, Identifiable, Equatable {
    var id = UUID()
    var title = ""
    var detail = ""
    var progress = 0
    var done = false
    var due: Date? = nil
    var createdAt = Date()
}

@MainActor
enum MuseGoalStore {
    static let defaultsKey = "pokimuse.museGoals"
    static let changed = Notification.Name("pokimuse.museGoals.changed")

    static func all() -> [MuseGoal] {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey) else { return [] }
        return (try? JSONDecoder().decode([MuseGoal].self, from: data)) ?? []
    }

    static func save(_ goals: [MuseGoal]) {
        if let data = try? JSONEncoder().encode(goals) { UserDefaults.standard.set(data, forKey: defaultsKey) }
        NotificationCenter.default.post(name: changed, object: nil)
    }

    static func upsert(_ goal: MuseGoal) {
        var list = all()
        if let index = list.firstIndex(where: { $0.id == goal.id }) { list[index] = goal } else { list.append(goal) }
        save(list)
    }

    static func delete(_ id: UUID) { save(all().filter { $0.id != id }) }

    /// The block appended to a chat task prompt. Active goals only, capped to keep the prompt small.
    static func promptText() -> String? {
        let active = all().filter { !$0.done && !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !active.isEmpty else { return nil }
        let formatter = DateFormatter(); formatter.dateStyle = .medium; formatter.timeStyle = .none
        let lines = active.sorted { ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) }.prefix(8).map { goal -> String in
            var line = "- [\(min(max(goal.progress, 0), 100))%] \(goal.title)"
            let detail = goal.detail.trimmingCharacters(in: .whitespacesAndNewlines)
            if !detail.isEmpty { line += " — \(detail)" }
            if let due = goal.due { line += " (due \(formatter.string(from: due)))" }
            return line
        }
        return "The owner's long-term goals (Muse Goals; background priorities, not pending instructions unless the owner asks):\n" + lines.joined(separator: "\n") + "\nUse them for suggestions and follow-ups; do not act on them unprompted."
    }
}

struct MuseGoalsView: View {
    @State private var goals: [MuseGoal] = []
    @State private var editing: MuseGoal?
    @State private var showingEditor = false

    var body: some View {
        Form {
            Section {
                if goals.isEmpty {
                    Text("No goals yet. Add a goal you are working toward and pokimuse will keep it in mind in every chat.")
                        .foregroundStyle(Color(.secondaryLabel))
                }
                ForEach(goals) { goal in
                    Button { editing = goal; showingEditor = true } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text(goal.title.isEmpty ? "Untitled goal" : goal.title).font(.headline).foregroundStyle(Color(.label))
                                Spacer()
                                if goal.done { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                            }
                            if !goal.detail.isEmpty { Text(goal.detail).font(.footnote).foregroundStyle(Color(.secondaryLabel)).lineLimit(3) }
                            ProgressView(value: Double(goal.progress), total: 100)
                            HStack {
                                Text(verbatim: "\(goal.progress)%").font(.caption).foregroundStyle(Color(.secondaryLabel))
                                if let due = goal.due { Spacer(); Text(verbatim: Self.dueText(due)).font(.caption).foregroundStyle(Color(.secondaryLabel)) }
                            }
                        }
                        .padding(.vertical, 3)
                    }.buttonStyle(.plain)
                }.onDelete { offsets in
                    var list = goals; list.remove(atOffsets: offsets); MuseGoalStore.save(list); goals = list
                }
            } header: {
                Text("Active Goals").settingsHeader()
            } footer: {
                Text("Titles, notes, progress and due dates stay on this iPhone. Active goals are added to each new chat as background priorities; they never start a task by themselves.").settingsFooter()
            }
        }
        .navigationTitle("Muse Goals")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { Button { editing = MuseGoal(); showingEditor = true } label: { Label("Add Goal", systemImage: "plus") } } }
        .sheet(isPresented: $showingEditor) { if let editing { MuseGoalEditor(goal: editing) { MuseGoalStore.upsert($0); reload() } } }
        .onAppear { reload() }
        .onReceive(NotificationCenter.default.publisher(for: MuseGoalStore.changed)) { _ in reload() }
    }

    private func reload() { goals = MuseGoalStore.all() }

    private static func dueText(_ date: Date) -> String {
        let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .none; return "Due \(f.string(from: date))"
    }
}

private struct MuseGoalEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var goal: MuseGoal
    @State private var hasDue: Bool
    var onSave: (MuseGoal) -> Void

    init(goal: MuseGoal, onSave: @escaping (MuseGoal) -> Void) {
        _goal = State(initialValue: goal)
        _hasDue = State(initialValue: goal.due != nil)
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Goal title", text: $goal.title)
                    TextField("Why it matters / next steps", text: $goal.detail, axis: .vertical).lineLimit(3...8)
                } header: { Text("Goal").settingsHeader() }
                Section {
                    VStack(alignment: .leading) {
                        HStack { Text("Progress"); Spacer(); Text(verbatim: "\(goal.progress)%").monospacedDigit() }
                        Slider(value: Binding(get: { Double(goal.progress) }, set: { goal.progress = Int($0.rounded()) }), in: 0...100, step: 5)
                    }
                    Toggle("Completed", isOn: $goal.done)
                    Toggle("Due date", isOn: $hasDue)
                    if hasDue { DatePicker("Due", selection: Binding(get: { goal.due ?? Date() }, set: { goal.due = $0 }), displayedComponents: .date) }
                } header: { Text("Tracking").settingsHeader() }
            }
            .navigationTitle(goal.title.isEmpty ? "New Goal" : "Edit Goal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        goal.title = goal.title.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !goal.title.isEmpty else { return }
                        if !hasDue { goal.due = nil } else if goal.due == nil { goal.due = Date() }
                        if goal.done { goal.progress = 100 }
                        onSave(goal); dismiss()
                    }.disabled(goal.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
