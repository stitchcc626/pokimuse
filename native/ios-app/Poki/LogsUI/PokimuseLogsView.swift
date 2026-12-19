import SwiftUI

/// Poki's log center: filter the log by level, source, day and text, open one entry, export the
/// current selection after a second masking pass, clear logs, and set rotation limits. Push this
/// view from Settings; it relies on the surrounding `NavigationStack` for its title and links.
struct PokimuseLogsView: View {
    private let store = LogCenter.shared
    @State private var log = AppLog.shared
    @State private var entries: [LogEntry] = []
    @State private var loading = true
    @State private var searchText = ""
    @State private var levels: Set<LogLevel> = []
    @State private var source: String?
    @State private var day: Date?
    @State private var showingSettings = false
    @State private var confirmingClear = false
    @State private var exportFile: LogExportFile?
    @State private var exportFailed = false
    @State private var exporting = false

    private var filter: LogFilter {
        LogFilter(levels: levels, source: source, day: day, searchText: searchText)
    }

    private var filteredNewestFirst: [LogEntry] {
        let filter = filter
        return entries.reversed().filter { filter.matches($0) }
    }

    /// Entries matching the source, day and search filters; level chips show counts over these.
    private var candidates: [LogEntry] {
        let base = LogFilter(source: source, day: day, searchText: searchText)
        return entries.filter { base.matches($0) }
    }

    private var levelCounts: [LogLevel: Int] {
        var counts: [LogLevel: Int] = [:]
        for entry in candidates { counts[entry.level, default: 0] += 1 }
        return counts
    }

    private var sourceOptions: [String] {
        Array(Set(entries.map(\.source))).sorted()
    }

    private var dayOptions: [Date] {
        let calendar = Calendar.current
        return Array(Set(entries.map { calendar.startOfDay(for: $0.date) })).sorted(by: >)
    }

    var body: some View {
        VStack(spacing: 0) {
            filterBar
            Divider()
            entryList
        }
        .background(Tint.page.ignoresSafeArea())
        .navigationTitle(LogsText.t("Logs"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbarContent }
        .task(id: log.lines) {
            if !loading {
                // Coalesce bursts of new lines into one reload.
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
            }
            await reload()
        }
        .onChange(of: showingSettings) { _, isShowing in
            if !isShowing { Task { await reload() } }
        }
        .sheet(isPresented: $showingSettings) {
            LogSettingsView()
        }
        .sheet(item: $exportFile) { file in
            ShareSheet(items: [file.url]).ignoresSafeArea()
        }
        .alert(LogsText.t("Clear all logs?"), isPresented: $confirmingClear) {
            Button(LogsText.t("Clear"), role: .destructive) { clearAll() }
            Button(LogsText.t("Cancel"), role: .cancel) {}
        } message: {
            Text(verbatim: LogsText.t("This deletes the active log, every rotated archive and the audit log on this iPhone."))
        }
        .alert(LogsText.t("Export Failed"), isPresented: $exportFailed) {
            Button(LogsText.t("OK"), role: .cancel) {}
        }
    }

    // MARK: Filter bar

    private var filterBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(Color(.secondaryLabel))
                TextField(text: $searchText, prompt: Text(verbatim: LogsText.t("Search logs"))) {
                    Text(verbatim: LogsText.t("Search logs"))
                }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .accessibilityIdentifier("logs.search")
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(Color(.tertiaryLabel))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: LogsText.t("Clear")))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 12, style: .continuous))

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    levelChip(title: LogsText.t("All"), count: candidates.count, selected: levels.isEmpty, color: Tint.blueText) {
                        levels = []
                    }
                    ForEach(LogLevel.allCases) { level in
                        levelChip(title: LogLevelStyle.name(level), count: levelCounts[level] ?? 0,
                                  selected: levels.contains(level), color: LogLevelStyle.color(level)) {
                            toggle(level)
                        }
                    }
                }
                .padding(.horizontal, 1)
                .padding(.vertical, 1)
            }

            HStack(spacing: 8) {
                Menu {
                    Button {
                        source = nil
                    } label: {
                        if source == nil {
                            Label { Text(verbatim: LogsText.t("All Sources")) } icon: { Image(systemName: "checkmark") }
                        } else {
                            Text(verbatim: LogsText.t("All Sources"))
                        }
                    }
                    ForEach(sourceOptions, id: \.self) { option in
                        Button {
                            source = option
                        } label: {
                            if source == option {
                                Label { Text(verbatim: option) } icon: { Image(systemName: "checkmark") }
                            } else {
                                Text(verbatim: option)
                            }
                        }
                    }
                } label: {
                    filterPill(title: source ?? LogsText.t("All Sources"), systemImage: "square.stack.3d.up", active: source != nil)
                }
                Menu {
                    Button {
                        day = nil
                    } label: {
                        if day == nil {
                            Label { Text(verbatim: LogsText.t("All Dates")) } icon: { Image(systemName: "checkmark") }
                        } else {
                            Text(verbatim: LogsText.t("All Dates"))
                        }
                    }
                    ForEach(dayOptions, id: \.self) { option in
                        Button {
                            day = option
                        } label: {
                            if let day, Calendar.current.isDate(day, inSameDayAs: option) {
                                Label { Text(verbatim: LogsText.day(option)) } icon: { Image(systemName: "checkmark") }
                            } else {
                                Text(verbatim: LogsText.day(option))
                            }
                        }
                    }
                } label: {
                    filterPill(title: day.map { LogsText.day($0) } ?? LogsText.t("All Dates"), systemImage: "calendar", active: day != nil)
                }
                Spacer(minLength: 0)
                if filter.isActive {
                    Button {
                        levels = []
                        source = nil
                        day = nil
                        searchText = ""
                    } label: {
                        Text(verbatim: LogsText.t("Reset"))
                            .font(.allo(.footnote, .semibold))
                            .foregroundStyle(Tint.blueText)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("logs.reset")
                }
            }

            Text(verbatim: String(format: LogsText.t("Showing %d of %d entries"), filteredNewestFirst.count, entries.count))
                .font(.allo(.caption))
                .foregroundStyle(Color(.secondaryLabel))
                .accessibilityIdentifier("logs.summary")
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .background(Tint.page)
    }

    private func levelChip(title: String, count: Int, selected: Bool, color: Color,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(verbatim: title)
                Text(verbatim: "\(count)")
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .opacity(0.8)
            }
            .font(.allo(.footnote, .medium))
            .foregroundStyle(selected ? color : Color(.secondaryLabel))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(selected ? color.opacity(0.14) : Color(.secondarySystemBackground), in: .capsule)
            .overlay {
                Capsule().strokeBorder(selected ? color.opacity(0.35) : Color.clear, lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func filterPill(title: String, systemImage: String, active: Bool) -> some View {
        HStack(spacing: 5) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .semibold))
            Text(verbatim: title)
                .font(.allo(.footnote, .medium))
                .lineLimit(1)
            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .semibold))
        }
        .foregroundStyle(active ? Tint.blueText : Color(.secondaryLabel))
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(active ? Tint.blueSoft : Color(.secondarySystemBackground), in: .capsule)
    }

    // MARK: Entries

    @ViewBuilder
    private var entryList: some View {
        if loading && entries.isEmpty {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if entries.isEmpty {
            ContentUnavailableView {
                Label { Text(verbatim: LogsText.t("No Logs")) } icon: { Image(systemName: "doc.text") }
            } description: {
                Text(verbatim: LogsText.t("Logs that Poki writes appear here."))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if filteredNewestFirst.isEmpty {
            ContentUnavailableView {
                Label { Text(verbatim: LogsText.t("No Matches")) } icon: { Image(systemName: "line.3.horizontal.decrease.circle") }
            } description: {
                Text(verbatim: LogsText.t("No log entries match these filters."))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                ForEach(filteredNewestFirst) { entry in
                    NavigationLink {
                        LogEntryDetailView(entry: entry)
                    } label: {
                        LogEntryRow(entry: entry)
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                    .accessibilityIdentifier("logs.entry")
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }

    // MARK: Toolbar and actions

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button {
                    exportCurrent()
                } label: {
                    Label { Text(verbatim: LogsText.t("Export Logs")) } icon: { Image(systemName: "square.and.arrow.up") }
                }
                .disabled(exporting || entries.isEmpty)
                Button {
                    showingSettings = true
                } label: {
                    Label { Text(verbatim: LogsText.t("Log Settings")) } icon: { Image(systemName: "gearshape") }
                }
                Button(role: .destructive) {
                    confirmingClear = true
                } label: {
                    Label { Text(verbatim: LogsText.t("Clear Logs")) } icon: { Image(systemName: "trash") }
                }
                .disabled(entries.isEmpty)
            } label: {
                Image(systemName: "ellipsis.circle")
                    .accessibilityLabel(Text(verbatim: LogsText.t("More")))
            }
            .accessibilityIdentifier("logs.menu")
        }
    }

    @MainActor
    private func toggle(_ level: LogLevel) {
        if levels.contains(level) {
            levels.remove(level)
        } else {
            levels.insert(level)
        }
    }

    @MainActor
    private func reload() async {
        entries = await store.loadEntries()
        loading = false
    }

    @MainActor
    private func clearAll() {
        log.clear()
        entries = []
        Task { await reload() }
    }

    @MainActor
    private func exportCurrent() {
        guard !exporting else { return }
        exporting = true
        defer { exporting = false }
        if let old = exportFile?.url { try? FileManager.default.removeItem(at: old) }
        do {
            let url = try LogExporter.export(entries: filteredNewestFirst, filterSummary: filterSummary())
            exportFile = LogExportFile(url: url)
        } catch {
            exportFailed = true
        }
    }

    private func filterSummary() -> String? {
        guard filter.isActive else { return nil }
        var parts: [String] = []
        if !levels.isEmpty {
            let names = LogLevel.allCases.filter { levels.contains($0) }.map(\.title)
            parts.append("level=" + names.joined(separator: ","))
        }
        if let source { parts.append("source=\(source)") }
        if let day { parts.append("date=\(LogsText.day(day))") }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty { parts.append("search=\"\(query)\"") }
        return parts.joined(separator: "; ")
    }
}

private struct LogExportFile: Identifiable {
    let url: URL
    var id: String { url.path }
}
