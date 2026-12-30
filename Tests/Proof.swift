import Foundation
import SQLite3

private func require(_ condition: @autoclosure () throws -> Bool, _ detail: String) throws {
    guard try condition() else { fatalError(detail) }
}
private func rejects(_ f: () throws -> Void) {
    do { try f(); fatalError("Expected rejection") } catch is LedgerError {} catch { fatalError("Wrong error") }
}

@main struct Proof {
    static func main() throws {
        let args = CommandLine.arguments
        let folder = URL(fileURLWithPath: args[2], isDirectory: true)
        let db = Ledger(url: folder.appendingPathComponent("events.db"))
        let now = Date(timeIntervalSince1970: 1798668000) // synthetic clock
        switch args[1] {
        case "timeline":
            let example = Timeline.sample(at: now)
            let shown = example.filter(query: "dRivé 503", name: nil, level: .error, missingOnly: false)
            try require(shown.count == 1 && example.grouped(shown).first?.events.count == 5, "full context")
            let run = example.grouped(shown)[0]
            try require(run.errors == 1 && run.warnings == 1 && run.duration == 6.5, "counts")
            try require(run.events.map(\.id) == [4,5,6,7,8], "run order")
            try require(example.grouped(example.entries).count == 2 && example.overdue == 1, "summary")
            try require(example.filter(query: "", name: "File receipt", level: nil, missingOnly: true).count == 2, "entire overdue run")
            let monitor = try ChangeMonitor(url: db.url)
            try require(try monitor.changed(), "initial change")
            let token = try db.begin("Synthetic")
            try db.log(.note, "first", for: token)
            try db.finish(token)
            try db.log(.warning, "second", for: "Synthetic")
            try require(try monitor.changed(), "new events")
            try require(try !monitor.changed(), "idle")
            let rows = try db.entries()
            try db.remove(rows[1])
            try require(try db.entries().map(\.message) == ["second"], "delete complete run only")
            try require(try monitor.changed(), "deletion")
            try db.remove(rows[0])
            try require(try db.entries().isEmpty, "delete standalone")
            try require(Timeline.sample(at: now).entries.count == 8, "demo isolation")
            print("PASS live changes, grouped search, duration, overdue run, scoped erasure and demo isolation.")
        case "writer":
            for i in 0..<100 {
                try db.log(.note, "event-\(args[3])-\(i)", for: "Writer", at: now)
            }
        case "check":
            let rows = try db.entries(at: now)
            try require(rows.count == 800 && Set(rows.map(\.message)).count == 800, "lost writes")
            try require(rows.map(\.id) == (1...800).reversed().map(Int64.init), "tie order")
            print("PASS 8 independent processes × 100 writes. 800 unique entries, stable order.")
        case "stop":
            let run = try db.begin("Drive demo", at: now)
            try db.log(.note, "Starting fake upload", for: run, at: now)
            // Signal the harness after commit. It terminates this process before Finish.
            try Data().write(to: folder.appendingPathComponent("ready"))
            Thread.sleep(forTimeInterval: 10)
            try db.finish(run, at: now.addingTimeInterval(10))
        case "reopen":
            let t = now.addingTimeInterval(900)
            try require(try db.entries(at: t.addingTimeInterval(-1)).allSatisfy { !$0.overdue }, "early")
            let overdue = try db.entries(at: t).filter(\.overdue)
            try require(overdue.count == 1 && overdue.first?.kind == .begin, "missed interruption")
            try require(try db.entries(at: t).allSatisfy { $0.level != .error }, "invented error")
            try db.finish(overdue[0].run!, at: t.addingTimeInterval(1))
            try require(try db.entries(at: t.addingTimeInterval(2)).allSatisfy { !$0.overdue }, "stuck flag")
            print("PASS Reopen after forced stop without Finish. Overdue at 900 s, no false error. Late Finish clears flag.")
        case "demo":
            print("Swift storage proof, SQLite \(String(cString: sqlite3_libversion()))")
            let a = try db.begin("Drive demo", at: now)
            try db.log(.note, "Starting fake upload", for: a, at: now.addingTimeInterval(1))
            let simulatedStatus = 503
            if simulatedStatus == 503 {
                try db.log(.warning, "Simulated 503, retrying", for: a, at: now.addingTimeInterval(2))
                try db.log(.error, "Simulated 503, retry failed", for: a, at: now.addingTimeInterval(3))
            }
            try db.finish(a, at: now.addingTimeInterval(4))
            let rows = try db.entries(at: now.addingTimeInterval(1000))
            try require(rows.map(\.level) == [.note,.error,.warning,.note,.note], "severity")
            try require(rows.allSatisfy { $0.run == a && $0.shortcut == "Drive demo" && !$0.overdue }, "link")
            for r in rows.reversed() {
                print(r.time.ISO8601Format(), r.shortcut, "A", r.level.rawValue, r.message)
            }
            try Entry.export(rows).write(to: folder.appendingPathComponent("demo.json"))
            let matches = rows.filter { $0.matches("503", level: .error, overdueOnly: false) }
            try require(matches.count == 1, "filter")
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let result = try decoder.decode([Entry].self, from: Entry.export(matches))
            try require(result.count == 1 && result[0].message == matches[0].message && result[0].run == a, "export")
            print("PASS Handled failure, text + severity filter and filtered JSON round trip.")
            rejects { try db.finish(a, at: now) }
            rejects { try db.log(.note, "late", for: a, at: now) }
            rejects { try db.finish("run:unknown", at: now) }
            let b = try db.begin("Same", at: now)
            let c = try db.begin("Same", at: now)
            try db.log(.note, "second", for: c, at: now)
            try db.finish(b, at: now)
            let stale = try db.entries(at: now.addingTimeInterval(1000)).filter(\.overdue)
            try require(b != c && stale.count == 1 && stale.first?.run == c, "crossed runs")
            print("PASS Overlap, duplicate Finish, unknown run and closed run checks.")
            try db.log(.error, "Bearer fake-value", for: "Demo", at: now)
            try db.log(.note, "https://example.invalid/", for: "Demo", at: now)
            let sample = "café 🔎 '\n); DROP TABLE events; --"
            try db.log(.warning, sample, for: "O'Brien", at: now)
            rejects { try db.log(.note, "x\0y", for: "demo", at: now) }
            rejects { try db.log(.note, String(repeating:"x", count:1025), for:"demo", at:now) }
            let saved = try db.entries(at: now)
            try require(saved.filter { $0.message == "[sensitive message omitted]" && $0.run == nil }.count == 2, "privacy")
            try require(saved.first { $0.shortcut == "O'Brien" }?.message == sample, "binding")
            print("PASS One-action log, two sensitive patterns omitted, input limits and multiline Unicode.")
            var blocker: OpaquePointer?
            try require(sqlite3_open(db.url.path, &blocker) == SQLITE_OK, "open lock")
            try require(sqlite3_exec(blocker, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK, "take lock")
            let quick = Ledger(url: db.url, waitMS: 40)
            do { try quick.log(.note, "blocked", for: "demo", at: now); fatalError("missed lock") }
            catch LedgerError.database(SQLITE_BUSY) {}
            sqlite3_exec(blocker, "ROLLBACK", nil, nil, nil)
            sqlite3_close(blocker)
            try require(try db.entries(at: now).count == saved.count, "partial write")
            print("PASS Held write lock produces SQLITE_BUSY and no partial record.")
            try require(try db.entries(at: now.addingTimeInterval(Ledger.lifetime + 5)).isEmpty, "retention")
            try db.log(.note, "purge", for: "demo")
            try db.clear()
            try require(try db.entries().isEmpty, "clear")
            print("PASS Age pruning and explicit clear.")
        default: fatalError("unknown test")
        }
    }
}
