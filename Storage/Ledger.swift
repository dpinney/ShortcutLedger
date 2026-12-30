import Foundation
import SQLite3

enum Level: String, Codable, CaseIterable, Sendable { case note, warning, error }
enum Kind: String, Codable, Sendable { case begin, message, finish }

struct Entry: Codable, Identifiable, Sendable {
    let id: Int64
    let time: Date
    let shortcut: String
    let level: Level
    let message: String
    let run: String?
    let kind: Kind
    var overdue = false

    func matches(_ query: String, level wanted: Level?, overdueOnly: Bool) -> Bool {
        if let wanted, level != wanted { return false }
        if overdueOnly && !overdue { return false }
        if query.isEmpty { return true }
        return [shortcut, level.rawValue, message, run ?? "", kind.rawValue,
                time.ISO8601Format()].contains { $0.localizedCaseInsensitiveContains(query) }
    }

    static func export(_ rows: [Entry]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(rows)
    }
}

enum LedgerError: LocalizedError {
    case database(Int32), invalid, unknownRun, closed, corrupt
    var errorDescription: String? {
        switch self {
        case .database(let code): return "Log unavailable (SQLite \(code))."
        case .invalid: return "Use a short label and a nonempty, nonsensitive message."
        case .unknownRun: return "Run missing or expired. Use the output of Begin Run."
        case .closed: return "This run has already finished."
        case .corrupt: return "Unreadable log entry."
        }
    }
}

// A new connection per operation. No shared statement, process-wide current run or file append.
struct Ledger: Sendable {
    let url: URL
    var waitMS: Int32 = 2500
    static let lifetime: TimeInterval = 14 * 86400
    static let grace: TimeInterval = 15 * 60
    private static let prefix = "run:"

    private func transaction<T>(_ date: Date?, _ work: (DB, Date) throws -> T) throws -> T {
        let db = try DB(url, waitMS)
        try db.exec("PRAGMA synchronous=EXTRA; PRAGMA secure_delete=ON; PRAGMA temp_store=MEMORY;")
        try db.exec("BEGIN IMMEDIATE")
        do {
            let now = date ?? Date()
            try db.exec("""
                CREATE TABLE IF NOT EXISTS events(
                  id INTEGER PRIMARY KEY AUTOINCREMENT, stamp REAL NOT NULL,
                  shortcut TEXT NOT NULL, level TEXT NOT NULL, message TEXT NOT NULL,
                  run TEXT, kind TEXT NOT NULL CHECK(kind IN ('begin','message','finish')),
                  CHECK(kind='message' OR run IS NOT NULL));
                CREATE INDEX IF NOT EXISTS bytime ON events(stamp,id);
                CREATE INDEX IF NOT EXISTS byrun ON events(run) WHERE run IS NOT NULL;
                CREATE UNIQUE INDEX IF NOT EXISTS markers ON events(run,kind) WHERE kind!='message';
                """)
            try db.execute("DELETE FROM events WHERE stamp < ?", [.number(now.timeIntervalSince1970 - Self.lifetime)])
            let value = try work(db, now)
            try db.exec("COMMIT")
            return value
        } catch {
            try? db.exec("ROLLBACK")
            throw error
        }
    }

    private func clean(_ input: String, maxBytes: Int) throws -> String {
        let s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, s.utf8.count <= maxBytes, !s.utf8.contains(0) else { throw LedgerError.invalid }
        return s
    }

    // Guardrail only. Do not pass personal content or raw responses.
    private func sensitive(_ text: String) -> Bool {
        text.range(of: #"(?i)(https?://|bearer\s+|(?:authorization|api[_-]?key|password|passwd|secret|cookie|(?:refresh[_-]?|access[_-]?)?token)\s*[:=])"#,
                   options: .regularExpression) != nil
    }

    func begin(_ shortcut: String, at date: Date? = nil) throws -> String {
        let name = try clean(shortcut, maxBytes: 160)
        guard !name.hasPrefix(Self.prefix), !sensitive(name) else { throw LedgerError.invalid }
        let run = Self.prefix + UUID().uuidString
        try transaction(date) { db, now in
            try db.insert(now, name, .note, "Began", run, .begin)
        }
        return run
    }

    func log(_ level: Level, _ message: String, for source: String, at date: Date? = nil) throws {
        let label = try clean(source, maxBytes: 160)
        let text = try clean(message, maxBytes: 1024)
        guard !sensitive(label) else { throw LedgerError.invalid }
        let safe = sensitive(text) ? "[sensitive message omitted]" : text
        try transaction(date) { db, now in
            let run = label.hasPrefix(Self.prefix) ? label : nil
            let name = try run.map { try db.activeName($0) } ?? label
            try db.insert(now, name, level, safe, run, .message)
        }
    }

    func finish(_ run: String, at date: Date? = nil) throws {
        let token = try clean(run, maxBytes: 160)
        try transaction(date) { db, now in
            let name = try db.activeName(token)
            try db.insert(now, name, .note, "Finished", token, .finish)
        }
    }

    func entries(at date: Date? = nil) throws -> [Entry] {
        let (rows, now) = try transaction(date) { db, now in (try db.read(), now) }
        let finished = Set(rows.filter { $0.kind == .finish }.compactMap(\.run))
        // Annotate only the Begin row. A late Finish clears the flag on the next read.
        return rows.map { row in
            var e = row
            if row.kind == .begin, let run = row.run, !finished.contains(run) {
                e.overdue = now.timeIntervalSince(row.time) >= Self.grace
            }
            return e
        }
    }

    // Never delete a single lifecycle marker. Delete the run as a unit.
    func remove(_ item: Entry) throws {
        try transaction(nil) { db, _ in
            if let run = item.run {
                try db.execute("DELETE FROM events WHERE run=?", [.text(run)])
            } else {
                try db.execute("DELETE FROM events WHERE run IS NULL AND id=CAST(? AS INTEGER)", [.text(String(item.id))])
            }
        }
    }

    func clear() throws {
        try transaction(nil) { db, _ in try db.exec("DELETE FROM events") }
    }
}

private enum Value { case text(String?), number(Double) }
private final class DB {
    let handle: OpaquePointer
    init(_ url: URL, _ waitMS: Int32) throws {
        var connection: OpaquePointer?
        let rc = sqlite3_open_v2(url.path, &connection, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        guard rc == SQLITE_OK, let connection else {
            sqlite3_close(connection)
            throw LedgerError.database(rc)
        }
        handle = connection
        try check(sqlite3_busy_timeout(handle, waitMS))
    }
    deinit { sqlite3_close(handle) }

    private func check(_ code: Int32) throws {
        if code != SQLITE_OK { throw LedgerError.database(code) }
    }
    func exec(_ sql: String) throws {
        try check(sqlite3_exec(handle, sql, nil, nil, nil))
    }
    func execute(_ sql: String, _ values: [Value] = [],
                 row: (OpaquePointer) throws -> Void = { _ in }) throws {
        var stmt: OpaquePointer?
        try check(sqlite3_prepare_v2(handle, sql, -1, &stmt, nil))
        guard let stmt else { throw LedgerError.corrupt }
        defer { sqlite3_finalize(stmt) }
        for (i, value) in values.enumerated() {
            let n = Int32(i + 1)
            switch value {
            case .text(let s?):
                let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
                try check(sqlite3_bind_text(stmt, n, s, -1, copy))
            case .text(nil): try check(sqlite3_bind_null(stmt, n))
            case .number(let x): try check(sqlite3_bind_double(stmt, n, x))
            }
        }
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { return }
            guard rc == SQLITE_ROW else { throw LedgerError.database(rc) }
            try row(stmt)
        }
    }

    func insert(_ time: Date, _ name: String, _ level: Level, _ message: String,
                _ run: String?, _ kind: Kind) throws {
        try execute("INSERT INTO events(stamp,shortcut,level,message,run,kind) VALUES(?,?,?,?,?,?)",
                    [.number(time.timeIntervalSince1970), .text(name), .text(level.rawValue),
                     .text(message), .text(run), .text(kind.rawValue)])
    }

    func activeName(_ token: String) throws -> String {
        var name: String?
        try execute("SELECT shortcut,kind FROM events WHERE run=? AND kind!='message'", [.text(token)]) { s in
            if string(s, 1) == "finish" { throw LedgerError.closed }
            name = string(s, 0)
        }
        guard let name else { throw LedgerError.unknownRun }
        return name
    }

    private func string(_ stmt: OpaquePointer, _ i: Int32) -> String? {
        sqlite3_column_text(stmt, i).map { String(cString: $0) }
    }
    func read() throws -> [Entry] {
        var rows = [Entry]()
        try execute("SELECT id,stamp,shortcut,level,message,run,kind FROM events ORDER BY stamp DESC,id DESC") { s in
            guard let name = string(s, 2), let level = Level(rawValue: string(s, 3) ?? ""),
                  let message = string(s, 4), let kind = Kind(rawValue: string(s, 6) ?? "") else {
                throw LedgerError.corrupt
            }
            rows.append(Entry(id: sqlite3_column_int64(s, 0),
                              time: Date(timeIntervalSince1970: sqlite3_column_double(s, 1)),
                              shortcut: name, level: level, message: message, run: string(s, 5), kind: kind))
        }
        return rows
    }
}

// Run summaries never confuse an interrupted run with a logged failure.
struct RunSummary: Identifiable {
    let id: String
    let events: [Entry]   // chronological, independent of the list's search filters
    let start: Date?
    let finish: Date?
    let errors: Int
    let warnings: Int
    let overdue: Bool
    var duration: TimeInterval? {
        guard let start, let finish, finish >= start else { return nil }
        return finish.timeIntervalSince(start)
    }
    var status: String {
        if start == nil { return "Partial history" }
        if finish != nil { return "Finished" }
        return overdue ? "Missing finish" : "In progress"
    }

    init(id: String, rows: [Entry]) {
        self.id = id
        events = rows.reversed()
        start = rows.first(where: { $0.kind == .begin })?.time
        finish = rows.first(where: { $0.kind == .finish })?.time
        errors = rows.filter { $0.level == .error }.count
        warnings = rows.filter { $0.level == .warning }.count
        overdue = rows.contains(where: \.overdue)
    }
}

struct Timeline {
    let entries: [Entry]
    let runs: [String: RunSummary]
    let names: [String]
    let overdue: Int
    private let search: [String]
    init(_ rows: [Entry] = []) {
        entries = rows
        names = Set(rows.map(\.shortcut)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        overdue = rows.filter(\.overdue).count
        var groups: [String: [Entry]] = [:]
        for row in rows {
            if let id = row.run { groups[id, default: []].append(row) }
        }
        runs = Dictionary(uniqueKeysWithValues: groups.map { ($0.key, RunSummary(id: $0.key, rows: $0.value)) })
        search = rows.map { row in
            Self.normalize([row.shortcut, row.message, row.level.rawValue, row.kind.rawValue,
                            row.run ?? "", row.time.ISO8601Format()].joined(separator: " "))
        }
    }
    private static func normalize(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }

    func filter(query: String, name: String?, level: Level?, missingOnly: Bool) -> [Entry] {
        let terms = Self.normalize(query).split(whereSeparator: \.isWhitespace).map(String.init)
        return entries.enumerated().compactMap { index, entry in
            guard name == nil || entry.shortcut == name, level == nil || level == entry.level else { return nil }
            if missingOnly && !(entry.run.flatMap { runs[$0]?.overdue } ?? false) { return nil }
            guard terms.allSatisfy({ search[index].contains($0) }) else { return nil }
            return entry
        }
    }

    // Collapse matching events by first occurrence to preserve last-activity order.
    func grouped(_ rows: [Entry]) -> [RunSummary] {
        var seen = Set<String>()
        return rows.compactMap { entry in
            guard let id = entry.run, seen.insert(id).inserted else { return nil }
            return runs[id]
        }
    }

    static func sample(at now: Date) -> Timeline {
        let a = "run:example-upload", b = "run:example-receipt"
        func row(_ id: Int64, _ age: Double, _ level: Level, _ text: String, _ run: String?,
                 _ kind: Kind = .message, overdue: Bool = false) -> Entry {
            Entry(id: id, time: now.addingTimeInterval(-age),
                  shortcut: run == a ? "Drive upload" : run == b ? "File receipt" : "Morning brief",
                  level: level, message: text, run: run, kind: kind, overdue: overdue)
        }
        return Timeline([
            row(8, 25, .note, "Finished", a, .finish),
            row(7, 25.1, .error, "Retry failed with HTTP 503", a),
            row(6, 30, .warning, "Server unavailable. Retrying in 5 seconds.", a),
            row(5, 31, .note, "Uploading sample.pdf", a),
            row(4, 31.5, .note, "Began", a, .begin),
            row(3, 1150, .note, "Waiting for a folder", b),
            row(2, 1151, .note, "Began", b, .begin, overdue: true),
            row(1, 3600, .note, "Collected 6 events", nil)
        ])
    }
}

// Poll a cheap per-connection change counter only while the console is foregrounded.
// All writes, even in-process App Intent calls, use other connections.
final class ChangeMonitor {
    private let db: DB
    private var version: Int64 = -1
    init(url: URL) throws { db = try DB(url, 150) }
    func changed() throws -> Bool {
        let previous = version
        try db.execute("PRAGMA data_version", []) { version = sqlite3_column_int64($0, 0) }
        return version != previous
    }
}
