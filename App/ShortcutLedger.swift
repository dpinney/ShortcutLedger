import SwiftUI
import Combine
import UniformTypeIdentifiers

@main
struct ShortcutLedger: App {
    var body: some Scene { WindowGroup { LogView() } }
}

private struct Export: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data
    init(_ entries: [Entry]) throws { data = try Entry.export(entries) }
    init(configuration: ReadConfiguration) throws {
        guard let bytes = configuration.file.regularFileContents else { throw LedgerError.corrupt }
        data = bytes
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

private extension Level {
    var color: Color {
        switch self { case .error: .red; case .warning: .orange; case .note: .teal }
    }
    var symbol: String {
        switch self { case .error: "xmark.octagon.fill"; case .warning: "exclamationmark.triangle.fill"; case .note: "text.alignleft" }
    }
}

private extension Entry {
    var symbol: String {
        if overdue { return "clock.badge.exclamationmark" }
        switch kind { case .begin: return "play.fill"; case .finish: return "flag.checkered"; case .message: return level.symbol }
    }
    var accent: Color { overdue ? .orange : kind != .message ? .secondary : level.color }
    var descriptionText: String {
        "\(time.ISO8601Format())  \(shortcut)  [\(level.rawValue.uppercased())]  \(message)"
    }
}

@MainActor
private final class Console: ObservableObject {
    @Published var timeline = Timeline()
    @Published var selected: Level?
    @Published var name: String?
    @Published var query = ""
    @Published var runsOnly = false
    @Published var missing = false
    @Published var problem: String?
    @Published var clear = false
    @Published var help = false
    @Published var sample = false
    @Published var loaded = false
    @Published var export: Export?
    @Published var saving = false
    @Published var deleting: Entry?
    @Published var focused: Entry?
    @Published var paused = false
    private var revision = 0
    private var activeRefresh: Int?

    func refresh(force: Bool = true) async {
        // A background poll must never invalidate the explicit read after a deletion.
        guard !sample, force || (!paused && activeRefresh == nil) else { return }
        revision += 1
        let ticket = revision
        activeRefresh = ticket
        defer { if activeRefresh == ticket { activeRefresh = nil } }
        do {
            let snapshot = try await LocalLog.shared.snapshot(force: force)
            guard !Task.isCancelled, ticket == revision, !sample else { return }
            if let snapshot {
                timeline = snapshot
                if timeline.entries.isEmpty { paused = false }
                if let name, !timeline.names.contains(name) { self.name = nil }
            }
            loaded = true
            if force { problem = nil }
        } catch {
            if ticket == revision { problem = error.localizedDescription }
        }
    }

    func reset() { selected = nil; name = nil; query = ""; missing = false }

    func showSample(_ show: Bool) {
        revision += 1
        reset()
        paused = false
        focused = nil
        runsOnly = false
        sample = show
        timeline = show ? .sample(at: Date()) : Timeline()
        if !show { Task { await refresh() } }
    }

    func erase(_ item: Entry?) {
        guard !sample else { return }
        Task {
            do {
                if let item { try await LocalLog.shared.remove(item) }
                else { try await LocalLog.shared.clear(); reset(); runsOnly = false }
                await refresh()
            } catch { problem = error.localizedDescription }
        }
    }
}

private struct EventLine: View {
    let item: Entry
    var detail = false
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: item.symbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(item.accent)
                .frame(width: 32, height: 32)
                .background(item.accent.opacity(0.12), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(detail ? item.level.rawValue.capitalized : item.shortcut).font(.subheadline.weight(.semibold))
                    Spacer(minLength: 6)
                    Text(item.time, format: .dateTime.hour().minute().second())
                        .monospacedDigit().font(.caption).foregroundStyle(.secondary).layoutPriority(1)
                }
                Text(item.message).font(.body).lineLimit(detail ? nil : 3)
                if item.overdue { Text("Missing finish").font(.caption.bold()).foregroundStyle(.orange) }
                else if !detail && item.run == nil { Text("Single entry").font(.caption).foregroundStyle(.secondary) }
            }
        }
        .padding(.vertical, 5).contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.shortcut), \(item.level.rawValue), \(item.message), \(item.time.formatted()), \(item.overdue ? "Missing finish" : "")")
    }
}

private struct LogView: View {
    @Environment(\.scenePhase) private var phase
    @StateObject private var model = Console()

    var body: some View {
        let timeline = model.timeline
        let matches = timeline.filter(query: model.query, name: model.name, level: model.selected, missingOnly: model.missing)
        let runs = timeline.grouped(matches)
        let exportable = model.runsOnly ? runs.flatMap(\.events).sorted { $0.id > $1.id } : matches
        NavigationStack {
            List {
                if model.sample {
                    Section {
                        HStack {
                            Label("Sample log", systemImage: "flask.fill").font(.headline)
                            Spacer()
                            Button("Exit sample") { model.showSample(false) }.buttonStyle(.borderless)
                        }
                    } footer: { Text("These events live only in this preview.") }
                }
                if let problem = model.problem {
                    Section { Label(problem, systemImage: "exclamationmark.circle").foregroundStyle(.red)
                        Button("Try again") { Task { await model.refresh() } }
                    }
                }
                if !model.loaded && model.problem == nil {
                    ProgressView("Loading events")
                } else if timeline.entries.isEmpty && model.problem == nil {
                    welcome
                } else if !timeline.entries.isEmpty {
                    controls
                    if model.runsOnly {
                        if runs.isEmpty { emptyResults }
                        else {
                            Section("Runs · \(runs.count)") {
                                ForEach(runs) { run in
                                    if let last = run.events.last {
                                        Button { model.focused = last } label: { RunLine(run: run, last: last) }
                                            .buttonStyle(.plain)
                                            .swipeActions { eraseButton(last) }
                                    }
                                }
                            }
                        }
                    } else if matches.isEmpty { emptyResults }
                    else {
                        ForEach(days(matches), id: \.self) { day in
                            Section(day.formatted(.dateTime.weekday(.wide).month().day())) {
                                ForEach(matches.filter { Calendar.current.isDate($0.time, inSameDayAs: day) }) { item in
                                    Button { model.focused = item } label: { EventLine(item: item) }
                                        .buttonStyle(.plain).swipeActions { eraseButton(item) }
                                        .contextMenu {
                                            Button("Copy event", systemImage: "doc.on.doc") {
                                                UIPasteboard.general.setItems([[UTType.plainText.identifier: item.descriptionText]],
                                                    options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
                                            }
                                            Button("Filter to this shortcut", systemImage: "line.3.horizontal.decrease.circle") { model.name = item.shortcut }
                                        }
                                }
                            }
                        }
                    }
                }
            }
            .listSectionSpacing(.compact)
            .refreshable { await model.refresh() }
            .searchable(text: $model.query, prompt: "Shortcut, message, date or run ID")
            .navigationTitle("Shortcut Ledger")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Getting started", systemImage: "questionmark.circle") { model.help = true }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !model.sample && !timeline.entries.isEmpty {
                        Button(model.paused ? "Resume live log" : "Pause live log", systemImage: model.paused ? "play.fill" : "pause") {
                            model.paused.toggle()
                            if !model.paused { Task { await model.refresh() } }
                        }
                    }
                    Menu {
                        Button("Refresh", systemImage: "arrow.clockwise") { Task { await model.refresh() } }.disabled(model.sample)
                        Button("Export \(exportable.count) events as JSON", systemImage: "square.and.arrow.up") {
                            do { model.export = try Export(exportable); model.saving = true }
                            catch { model.problem = error.localizedDescription }
                        }.disabled(exportable.isEmpty || model.sample)
                        Button("Clear log", systemImage: "trash", role: .destructive) { model.clear = true }
                            .disabled(timeline.entries.isEmpty || model.sample)
                    } label: { Label("Log options", systemImage: "ellipsis.circle") }
                }
            }
            .sheet(isPresented: $model.help) { Instructions() }
            .sheet(item: $model.focused) { item in
                let run = item.run.flatMap { model.timeline.runs[$0] }
                Detail(item: item, run: run)
            }
            .confirmationDialog("Delete the entire local log, including hidden results?", isPresented: $model.clear, titleVisibility: .visible) {
                Button("Delete everything", role: .destructive) { model.erase(nil) }
            }
            .alert("Delete history?", isPresented: Binding(get: { model.deleting != nil },
                   set: { if !$0 { model.deleting = nil } }), presenting: model.deleting) { item in
                Button("Delete", role: .destructive) { model.erase(item) }
                Button("Cancel", role: .cancel) {}
            } message: { item in
                Text(item.run == nil ? "This removes the selected entry." :
                    "This removes the entire run, including hidden entries. Further actions using this run ID will fail.")
            }
            .fileExporter(isPresented: $model.saving, document: model.export, contentType: .json, defaultFilename: "ShortcutLog") {
                if case .failure(let error) = $0 { model.problem = error.localizedDescription }
                model.export = nil
            }
            .task(id: phase) {
                guard phase == .active else { return }
                await model.refresh()
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                    await model.refresh(force: false)
                }
            }
        }
        .tint(.indigo)
        .privacySensitive()
        .overlay { if phase != .active { Color(uiColor: .systemGroupedBackground).ignoresSafeArea() } }
    }

    private func days(_ rows: [Entry]) -> [Date] {
        let calendar = Calendar.current
        return Set(rows.map { calendar.startOfDay(for: $0.time) }).sorted(by: >)
    }

    @ViewBuilder private func eraseButton(_ item: Entry) -> some View {
        if !model.sample {
            Button(item.run == nil ? "Delete" : "Delete run", systemImage: "trash", role: .destructive) { model.deleting = item }
        }
    }

    private var controls: some View {
        Section {
            Picker("View", selection: $model.runsOnly) {
                Text("Events").tag(false)
                Text("Runs").tag(true)
            }.pickerStyle(.segmented)
            Picker("Severity", selection: $model.selected) {
                Text("All").tag(nil as Level?)
                ForEach(Level.allCases, id: \.self) { level in
                    Text(level.rawValue.capitalized).tag(Optional(level))
                }
            }.pickerStyle(.segmented)
            Picker("Shortcut", selection: $model.name) {
                Text("All shortcuts").tag(nil as String?)
                ForEach(model.timeline.names, id: \.self) { Text($0).tag(Optional($0)) }
            }
            if model.timeline.overdue > 0 || model.missing {
                Toggle(isOn: $model.missing) {
                    Label("Missing finish · \(model.timeline.overdue)", systemImage: "clock.badge.exclamationmark")
                        .foregroundStyle(.orange)
                }
            }
        } footer: {
            if !model.sample {
                Text(model.paused ? "Display paused. New events are still recorded." : "Live · Stored on this iPhone for 14 days")
            }
        }
    }

    private var welcome: some View {
        Section {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    ForEach(Level.allCases, id: \.self) { level in
                        Image(systemName: level.symbol).foregroundStyle(level.color).font(.title3.bold())
                            .frame(width: 42, height: 42).background(level.color.opacity(0.12), in: Circle())
                    }
                }.accessibilityHidden(true)
                Text("Log your first event").font(.title2.bold())
                Text("In Shortcuts, add Log Note, Log Warning or Log Error. Enter a message and your shortcut’s name, then run it.").foregroundStyle(.secondary)
                Button { model.showSample(true) } label: {
                    Label("Explore a sample run", systemImage: "play.fill").frame(maxWidth: .infinity)
                }.buttonStyle(.borderedProminent).controlSize(.large)
            }.padding(.vertical, 12)
            Button("How to track a full run", systemImage: "point.3.connected.trianglepath.dotted") { model.help = true }
                .buttonStyle(.borderless)
        } footer: { Text("Only actions you add will write here. Entries stay on this iPhone for 14 days.") }
    }
    private var emptyResults: some View {
        Section {
            ContentUnavailableView {
                Label(model.runsOnly ? "No matching runs" : "No matching events", systemImage: "magnifyingglass")
            } description: {
                Text(model.runsOnly ? "Use Begin Run to group events." : "Try a different shortcut, level or search.")
            } actions: {
                Button("Show all events") { model.reset(); model.runsOnly = false }
            }
        }
    }
}

private struct RunLine: View {
    let run: RunSummary
    let last: Entry
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(last.shortcut).font(.headline)
                Spacer()
                Text(last.time, format: .dateTime.month().day().hour().minute()).font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Text(run.status).foregroundStyle(run.overdue ? Color.orange : .secondary)
                if let seconds = run.duration { Text(String(format: "· %.1f s", seconds)).monospacedDigit() }
                Spacer()
                if run.warnings > 0 { Label("\(run.warnings)", systemImage: Level.warning.symbol).foregroundStyle(.orange) }
                if run.errors > 0 { Label("\(run.errors)", systemImage: Level.error.symbol).foregroundStyle(.red) }
            }.font(.subheadline)
            if let significant = run.events.last(where: { $0.kind == .message }) {
                Text(significant.message).lineLimit(2).font(.callout).foregroundStyle(.secondary)
            }
        }.padding(.vertical, 5).contentShape(Rectangle())
    }
}

private struct Detail: View {
    @Environment(\.dismiss) private var dismiss
    let item: Entry
    let run: RunSummary?
    var body: some View {
        let rows = run?.events ?? [item]
        NavigationStack {
            List {
                Section {
                    Text(item.shortcut).font(.title2.bold()).textSelection(.enabled)
                    if let run {
                        LabeledContent("Status", value: run.status)
                        if let duration = run.duration {
                            LabeledContent("Duration", value: String(format: "%.2f seconds", duration))
                        }
                        LabeledContent("Warnings", value: "\(run.warnings)")
                        LabeledContent("Errors", value: "\(run.errors)")
                        Text(run.id).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                } footer: {
                    if run?.overdue == true { Text("No Finish Run after 15 minutes. The shortcut may still be waiting.") }
                    else if run?.start == nil && run != nil { Text("The beginning is no longer in the retained history.") }
                }
                Section("\(rows[0].time.formatted(date: .long, time: .omitted))") {
                    ForEach(rows) { row in
                        EventLine(item: row, detail: true).textSelection(.enabled)
                            .listRowBackground(row.id == item.id && rows.count > 1 ? Color.indigo.opacity(0.09) : Color(uiColor: .secondarySystemGroupedBackground))
                    }
                }
            }
            .navigationTitle(run == nil ? "Event" : "Run details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    ShareLink(item: rows.map(\.descriptionText).joined(separator: "\n"))
                }
            }
        }
    }
}

private struct Instructions: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                Section("One action") {
                    Text("Add Log Note, Log Warning or Log Error in Shortcuts. Supply a message and type a fixed shortcut name in the second field.")
                    Label("Log Error “Upload failed” for “File receipt”", systemImage: Level.error.symbol).foregroundStyle(.red)
                }
                Section("Track a complete run") {
                    Label("Begin Run takes the shortcut name and returns a unique token.", systemImage: "1.circle.fill")
                    Label("For each log action, select the Begin Run result as the source instead of typing a name.", systemImage: "2.circle.fill")
                    Label("Add Finish Run with the same result at each normal exit.", systemImage: "3.circle.fill")
                    Text("A missing finish after 15 minutes is a clue. Cancellations, long waits and errors can all cause it. You must add the actions yourself.")
                }
                Section("Privacy") {
                    Text("Entries are kept on this device and pruned after 14 days on the next use. Avoid passwords, tokens, URLs and personal content. Filtering is limited.")
                    Text("Export writes plain JSON. Events exports only the matching rows. Runs includes all events in matching runs. Shared copies have their own lifetime.")
                }
            }
            .navigationTitle("Using the ledger")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}
