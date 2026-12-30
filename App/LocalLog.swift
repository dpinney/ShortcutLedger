import Foundation

// App and App Intents share the same app target. No extension or app group.
actor LocalLog {
    static let shared = LocalLog()
    private var cached: Ledger?

    private func store() throws -> Ledger {
        if let cached { return cached }
        let fm = FileManager.default
        var dir = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask,
                             appropriateFor: nil, create: true)
            .appendingPathComponent("ShortcutLedger", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        #if os(iOS)
        let attributes: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        try fm.setAttributes(attributes, ofItemAtPath: dir.path)
        #endif
        var settings = URLResourceValues()
        settings.isExcludedFromBackup = true
        try dir.setResourceValues(settings)
        let file = dir.appendingPathComponent("events.sqlite")
        #if os(iOS)
        // Create once without truncation, even if another instance races us.
        if !fm.fileExists(atPath: file.path) {
            do {
                try Data().write(to: file, options: [.withoutOverwriting, .completeFileProtectionUntilFirstUserAuthentication])
            } catch {
                if !fm.fileExists(atPath: file.path) { throw error }
            }
        }
        try fm.setAttributes(attributes, ofItemAtPath: file.path)
        #endif
        let ledger = Ledger(url: file)
        cached = ledger
        return ledger
    }

    func write(_ level: Level, _ message: String, _ source: String) throws {
        try store().log(level, message, for: source)
    }
    func begin(_ name: String) throws -> String { try store().begin(name) }
    func finish(_ run: String) throws { try store().finish(run) }
    private var monitor: ChangeMonitor?
    private var nextUpdate = Date.distantPast

    func snapshot(force: Bool) throws -> Timeline? {
        let ledger = try store()
        if monitor == nil { monitor = try ChangeMonitor(url: ledger.url) }
        let changed = try monitor?.changed() ?? true
        let now = Date()
        if !force && !changed && now < nextUpdate { return nil }
        nextUpdate = .distantPast
        let timeline = Timeline(try ledger.entries())
        let nextDue = timeline.runs.values.compactMap { run in
            run.finish == nil && !run.overdue ? run.start?.addingTimeInterval(Ledger.grace) : nil
        }.min()
        let prune = timeline.entries.last?.time.addingTimeInterval(Ledger.lifetime + 1)
        nextUpdate = [nextDue, prune, now.addingTimeInterval(300)].compactMap { $0 }.min() ?? .distantPast
        return timeline
    }

    func remove(_ item: Entry) throws { try store().remove(item) }
    func clear() throws { try store().clear() }
}
