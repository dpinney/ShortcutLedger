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

@MainActor
private final class LogModel: ObservableObject {
    @Published var entries: [Entry] = []
    @Published var filter: Level?
    @Published var query = ""
    @Published var overdueOnly = false
    @Published var problem: String?
    @Published var confirmClear = false
    @Published var export: Export?
    @Published var saving = false

    func refresh() async {
        do {
            let rows = try await LocalLog.shared.entries()
            guard !Task.isCancelled else { return }
            entries = rows
            problem = nil
        } catch { problem = error.localizedDescription }
    }

}

private struct LogView: View {
    @Environment(\.scenePhase) private var phase
    @StateObject private var model = LogModel()

    var body: some View {
        let rows = model.entries.filter { $0.matches(model.query, level: model.filter, overdueOnly: model.overdueOnly) }
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Severity", selection: $model.filter) {
                    Text("All").tag(nil as Level?)
                    ForEach(Level.allCases, id: \.self) { level in
                        Text(level.rawValue.capitalized).tag(Optional(level))
                    }
                }
                .pickerStyle(.segmented).disabled(model.overdueOnly).padding(.horizontal)
                if let problem = model.problem { Text(problem).foregroundStyle(.red).padding() }
                List {
                    Section {
                        Toggle("Missing Finish ≥ 15 min", isOn: $model.overdueOnly)
                            .onChange(of: model.overdueOnly) { _, on in if on { model.filter = nil } }
                    } footer: {
                        Text("Local · 14 days · \(rows.count) shown. Tap a run ID to see its events.")
                    }
                    ForEach(rows) { e in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(e.shortcut).font(.headline)
                            HStack {
                                Text(e.level.rawValue.uppercased()).bold()
                                    .foregroundStyle(e.level == .error ? Color.red : e.level == .warning ? .orange : .secondary)
                                Spacer()
                                Text(e.time, format: .dateTime.month().day().hour().minute().second())
                            }.font(.caption)
                            Text(e.message).textSelection(.enabled)
                            if e.overdue { Text("Missing Finish").foregroundStyle(.orange).bold() }
                            if let id = e.run {
                                Button(String(id.prefix(12))) {
                                    model.query = id
                                    model.filter = nil
                                    model.overdueOnly = false
                                }.buttonStyle(.borderless).font(.caption.monospaced())
                            }
                        }.padding(.vertical, 3)
                    }
                    if model.entries.isEmpty && model.problem == nil {
                        ContentUnavailableView("Log your first event", systemImage: "list.bullet.rectangle",
                            description: Text("In Shortcuts, add Log Note, Log Warning or Log Error. Enter the shortcut name and a message, then run it."))
                    } else if rows.isEmpty {
                        Text("No matching entries").foregroundStyle(.secondary)
                    }
                }.refreshable { await model.refresh() }
            }
            .navigationTitle("Shortcut log")
            .searchable(text: $model.query, prompt: "Shortcut, message or run ID")
            .toolbar {
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await model.refresh() } }
                Menu {
                    Button("Export shown as JSON") {
                        do { model.export = try Export(rows); model.saving = true }
                        catch { model.problem = error.localizedDescription }
                    }.disabled(rows.isEmpty)
                    Button("Clear entire log", role: .destructive) { model.confirmClear = true }
                } label: { Label("Options", systemImage: "ellipsis.circle") }
            }
            .confirmationDialog("Delete all entries, including hidden runs?", isPresented: $model.confirmClear,
                                titleVisibility: .visible) {
                Button("Delete all entries", role: .destructive) {
                    Task {
                        do { try await LocalLog.shared.clear(); await model.refresh() }
                        catch { model.problem = error.localizedDescription }
                    }
                }
            }
            .fileExporter(isPresented: $model.saving, document: model.export, contentType: .json,
                          defaultFilename: "ShortcutLog") { result in
                if case .failure(let error) = result { model.problem = error.localizedDescription }
                model.export = nil
            }
            .task(id: phase) {
                if phase == .active { await model.refresh() }
                else if phase == .background { model.entries = [] }
            }
        }
    }
}
