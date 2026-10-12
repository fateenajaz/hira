import Foundation
import os

enum PerformanceCategory: String, CaseIterable, Sendable {
    case model, filesystem, photos, vision, eventkit, persistence, runtime, automation, control
}

struct PerformanceMetric: Sendable, Equatable {
    let category: PerformanceCategory
    let operation: String
    let duration: TimeInterval
    let items: Int?
    let bytes: Int64?
    let outcome: String
}

/// Native signposts plus a small in-memory ring of recent aggregate timings.
final class PerformanceMonitor: @unchecked Sendable {
    static let shared = PerformanceMonitor()
    private let lock = NSLock()
    private let capacity: Int
    private var storage: [PerformanceMetric] = []
    private let logs: [PerformanceCategory: OSLog]

    init(capacity: Int = 100) {
        self.capacity = max(1, capacity)
        logs = Dictionary(uniqueKeysWithValues: PerformanceCategory.allCases.map {
            ($0, OSLog(subsystem: "com.fateen.Hira", category: $0.rawValue))
        })
    }

    var recent: [PerformanceMetric] { lock.withLock { storage } }

    func measure<T>(_ category: PerformanceCategory, operation: String, items: Int? = nil,
                    bytes: Int64? = nil, work: () throws -> T) rethrows -> T {
        let started = ContinuousClock.now
        let log = logs[category]!
        let signpost = OSSignpostID(log: log)
        os_signpost(.begin, log: log, name: "Hira Operation", signpostID: signpost, "%{public}s", operation)
        do {
            let value = try work()
            finish(category, operation, started, items, bytes, "succeeded", log, signpost)
            return value
        } catch {
            finish(category, operation, started, items, bytes, error is CancellationError ? "cancelled" : "failed", log, signpost)
            throw error
        }
    }

    func measure<T>(_ category: PerformanceCategory, operation: String, items: Int? = nil,
                    bytes: Int64? = nil, work: () async throws -> T) async rethrows -> T {
        let started = ContinuousClock.now
        let log = logs[category]!
        let signpost = OSSignpostID(log: log)
        os_signpost(.begin, log: log, name: "Hira Operation", signpostID: signpost, "%{public}s", operation)
        do {
            let value = try await work()
            finish(category, operation, started, items, bytes, "succeeded", log, signpost)
            return value
        } catch {
            finish(category, operation, started, items, bytes, error is CancellationError ? "cancelled" : "failed", log, signpost)
            throw error
        }
    }

    /// A point-in-time signpost (e.g. "first_generated_text"). With `since`, the elapsed time from that
    /// instant is also kept in the recent-timings ring, so a support report shows the breakdown.
    func event(_ category: PerformanceCategory, _ name: String, since start: ContinuousClock.Instant? = nil) {
        let log = logs[category]!
        os_signpost(.event, log: log, name: "Hira Event", "%{public}s", name)
        guard let start else { return }
        let elapsed = start.duration(to: .now).components
        let metric = PerformanceMetric(category: category, operation: name,
            duration: max(0, Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18),
            items: nil, bytes: nil, outcome: "event")
        lock.withLock {
            storage.append(metric)
            if storage.count > capacity { storage.removeFirst(storage.count - capacity) }
        }
    }

    private func finish(_ category: PerformanceCategory, _ operation: String, _ started: ContinuousClock.Instant,
                        _ items: Int?, _ bytes: Int64?, _ outcome: String, _ log: OSLog, _ signpost: OSSignpostID) {
        let elapsed = started.duration(to: .now).components
        let duration = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
        os_signpost(.end, log: log, name: "Hira Operation", signpostID: signpost,
                    "%{public}s %{public}s", operation, outcome)
        let metric = PerformanceMetric(category: category, operation: operation,
            duration: max(0, duration), items: items, bytes: bytes, outcome: outcome)
        lock.withLock {
            storage.append(metric)
            if storage.count > capacity { storage.removeFirst(storage.count - capacity) }
        }
    }
}
