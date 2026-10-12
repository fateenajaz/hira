import Foundation

enum BoundedConcurrency {
    /// Preserves input order, never schedules more than `limit` child tasks, and stops replenishing on cancellation.
    static func map<Input: Sendable, Output: Sendable>(
        _ inputs: [Input], limit: Int,
        limitProvider: (@Sendable () async -> Int)? = nil,
        progress: @escaping @Sendable (Int, Int) async throws -> Void = { _, _ in },
        operation: @escaping @Sendable (Input) async throws -> Output
    ) async throws -> [Output] {
        guard !inputs.isEmpty else { return [] }
        let workerLimit = max(1, min(limit, inputs.count))
        return try await withThrowingTaskGroup(of: (Int, Output).self) { group in
            var next = 0
            var completed = 0
            var values = Array<Output?>(repeating: nil, count: inputs.count)
            for _ in 0..<workerLimit {
                let index = next
                next += 1
                group.addTask { try Task.checkCancellation(); return (index, try await operation(inputs[index])) }
            }
            while let (index, value) = try await group.next() {
                values[index] = value
                completed += 1
                try await progress(completed, inputs.count)
                try Task.checkCancellation()
                let updatedLimit = max(1, min(await limitProvider?() ?? workerLimit, inputs.count))
                let active = next - completed
                if next < inputs.count, active < updatedLimit {
                    let index = next
                    next += 1
                    group.addTask { try Task.checkCancellation(); return (index, try await operation(inputs[index])) }
                }
            }
            return values.compactMap { $0 }
        }
    }
}

struct BoundedCache<Key: Hashable, Value> {
    private struct Entry { var value: Value; var access: UInt64 }
    private let capacity: Int
    private var clock: UInt64 = 0
    private var values: [Key: Entry] = [:]

    init(capacity: Int) { self.capacity = max(0, capacity) }
    var count: Int { values.count }

    mutating func value(for key: Key) -> Value? {
        guard var entry = values[key] else { return nil }
        clock &+= 1
        entry.access = clock
        values[key] = entry
        return entry.value
    }

    mutating func insert(_ value: Value, for key: Key) {
        guard capacity > 0 else { return }
        clock &+= 1
        values[key] = Entry(value: value, access: clock)
        if values.count > capacity, let oldest = values.min(by: { $0.value.access < $1.value.access })?.key {
            values[oldest] = nil
        }
    }

    mutating func removeAll() { values.removeAll(keepingCapacity: false) }
}

struct ProgressThrottler {
    let minimumInterval: TimeInterval
    private(set) var emissionCount = 0
    private var lastEmission: Date?

    init(maximumUpdatesPerSecond: Double = 8) {
        minimumInterval = 1 / max(1, maximumUpdatesPerSecond)
    }

    mutating func shouldPublish(completed: Int, total: Int, now: Date = Date()) -> Bool {
        let publish = completed == 0 || completed >= total || lastEmission == nil
            || now.timeIntervalSince(lastEmission!) >= minimumInterval
        if publish { lastEmission = now; emissionCount += 1 }
        return publish
    }
}
