import Observation

@MainActor @Observable
final class ActivityLogger {
    private(set) var entries: [ActivityEntry] = []
    let store: RuntimeStore?
    init(store: RuntimeStore? = nil) {
        self.store = store
        if let store { entries = (try? store.load(ActivityEntry.self, category: "activity"))?.sorted { $0.timestamp > $1.timestamp } ?? [] }
    }
    func record(_ entry: ActivityEntry) {
        entries.insert(entry, at: 0)
        // Store keeps a visible failure state. Runtime checks health before all mutations.
        try? store?.save(entry, key: "activity-\(entry.id)", category: "activity")
    }
}
