import Foundation

// Read only a user-selected JSON snapshot, without touching the live database.
@main struct ReadExport {
    static func main() throws {
        let args = CommandLine.arguments
        guard args.count == 2 || args.count == 3 else {
            print("Usage: read-log ShortcutLog.json [search text]")
            return
        }
        let data = try Data(contentsOf: URL(fileURLWithPath: args[1]))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let entries = try decoder.decode([Entry].self, from: data)
        let query = args.count == 3 ? args[2] : ""
        for e in entries.reversed() where e.matches(query, level: nil, overdueOnly: false) {
            // Quoting arbitrary input also keeps line breaks and terminal escapes inert.
            print(e.time.ISO8601Format(), e.level.rawValue, e.shortcut.debugDescription,
                  e.run ?? "-", e.message.debugDescription, e.overdue ? "[missing Finish at export]" : "")
        }
    }
}
