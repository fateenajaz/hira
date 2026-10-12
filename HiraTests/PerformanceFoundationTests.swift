import Foundation
import XCTest
@testable import Hira

final class PerformanceFoundationTests: XCTestCase {
    func testNominalPolicyUsesBalancedBoundedConcurrency() {
        let decision = ResourcePolicy.decision(for: .init(lowPowerMode: false, thermalState: .nominal), work: .utility)
        XCTAssertEqual(decision.mode, .balanced)
        XCTAssertEqual(decision.recommendedConcurrency, 4)
        XCTAssertTrue(decision.allowHeavyWork)
        XCTAssertTrue(decision.allowOptionalAnalysis)
        let performance = ResourcePolicy.decision(for: .init(lowPowerMode: false, thermalState: .nominal),
                                                  work: .interactive, preferredMode: .performance)
        XCTAssertEqual(performance.mode, .performance)
    }

    func testLowPowerModeReducesUserRequestedWorkWithoutRefusingIt() {
        let decision = ResourcePolicy.decision(for: .init(lowPowerMode: true, thermalState: .nominal), work: .utility)
        XCTAssertEqual(decision.mode, .batterySaver)
        XCTAssertEqual(decision.recommendedConcurrency, 1)
        XCTAssertTrue(decision.allowHeavyWork)
        XCTAssertFalse(decision.allowOptionalAnalysis)
    }

    func testSeriousAndCriticalThermalPolicies() {
        let serious = ResourcePolicy.decision(for: .init(lowPowerMode: false, thermalState: .serious), work: .utility)
        XCTAssertEqual(serious.recommendedConcurrency, 1)
        XCTAssertFalse(serious.allowOptionalAnalysis)
        let criticalBackground = ResourcePolicy.decision(for: .init(lowPowerMode: false, thermalState: .critical),
                                                         work: .background, userInitiated: false)
        XCTAssertTrue(criticalBackground.shouldPauseExpensiveWork)
        XCTAssertFalse(criticalBackground.allowHeavyWork)
        let criticalInteractive = ResourcePolicy.decision(for: .init(lowPowerMode: false, thermalState: .critical),
                                                          work: .interactive, userInitiated: true)
        XCTAssertTrue(criticalInteractive.allowHeavyWork)
        XCTAssertEqual(criticalInteractive.recommendedConcurrency, 1)
    }

    func testResourcePolicyRefreshesFromNotificationsWithoutPolling() {
        let center = NotificationCenter()
        let state = ResourceStateBox(.init(lowPowerMode: false, thermalState: .nominal))
        let policy = ResourcePolicy(center: center, reader: { state.value })
        XCTAssertEqual(policy.recommendedConcurrency, 4)
        state.value = .init(lowPowerMode: true, thermalState: .serious)
        center.post(name: .NSProcessInfoPowerStateDidChange, object: ProcessInfo.processInfo)
        XCTAssertEqual(policy.recommendedConcurrency, 1)
        XCTAssertTrue(policy.isLowPowerMode)
    }

    func testBoundedConcurrencyNeverExceedsLimitAndPreservesOrder() async throws {
        let probe = WorkProbe()
        let values = try await BoundedConcurrency.map(Array(0..<30), limit: 3) { value in
            await probe.begin()
            try await Task.sleep(for: .milliseconds(3))
            await probe.end()
            return value * 2
        }
        XCTAssertEqual(values, Array(0..<30).map { $0 * 2 })
        let maximum = await probe.maximum
        XCTAssertLessThanOrEqual(maximum, 3)
    }

    func testCancellationStopsSchedulingNewBoundedWork() async {
        let probe = WorkProbe()
        let task = Task {
            try await BoundedConcurrency.map(Array(0..<100), limit: 2) { value in
                await probe.begin()
                do {
                    try await Task.sleep(for: .seconds(1))
                    await probe.end()
                    return value
                } catch {
                    await probe.end()
                    throw error
                }
            }
        }
        for _ in 0..<100 where await probe.started < 2 { await Task.yield() }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Cancellation should propagate")
        } catch { XCTAssertTrue(error is CancellationError) }
        let started = await probe.started
        XCTAssertLessThanOrEqual(started, 2)
    }

    func testBoundedSchedulerHonoursReducedLimitWhileRunning() async throws {
        let probe = WorkProbe()
        let limit = AdjustableLimit(3)
        _ = try await BoundedConcurrency.map(Array(0..<12), limit: 3,
            limitProvider: { await limit.value },
            progress: { completed, _ in if completed == 1 { await limit.set(1) } },
            operation: { value in
                await probe.begin()
                try await Task.sleep(for: .milliseconds(3))
                await probe.end()
                return value
            })
        let starts = await probe.activeAtStart
        XCTAssertEqual(Array(starts.dropFirst(3)), Array(repeating: 1, count: 9))
    }

    func testBoundedCacheUsesLRUEvictionAndRejectsDifferentSignatures() {
        struct Signature: Hashable { let id: String; let modified: Int }
        var cache = BoundedCache<Signature, String>(capacity: 2)
        let first = Signature(id: "a", modified: 1)
        let second = Signature(id: "b", modified: 1)
        cache.insert("first", for: first)
        cache.insert("second", for: second)
        XCTAssertEqual(cache.value(for: first), "first")
        cache.insert("third", for: Signature(id: "c", modified: 1))
        XCTAssertNil(cache.value(for: second))
        XCTAssertEqual(cache.count, 2)
        XCTAssertNil(cache.value(for: Signature(id: "a", modified: 2)))
    }

    func testProgressThrottlerCoalescesHighFrequencyUpdates() {
        var throttler = ProgressThrottler(maximumUpdatesPerSecond: 8)
        let start = Date(timeIntervalSince1970: 1_000)
        for item in 1...1_000 {
            _ = throttler.shouldPublish(completed: item, total: 1_000,
                                        now: start.addingTimeInterval(Double(item) / 10_000))
        }
        XCTAssertLessThanOrEqual(throttler.emissionCount, 2)
        XCTAssertGreaterThanOrEqual(throttler.emissionCount, 1)
    }

    func testFileToolOutputHasExplicitByteAndItemBounds() throws {
        let items = (0..<200).map { index in
            let number = String(index)
            return FileItem(filename: number + ".txt", relativePath: String(repeating: "x", count: 2_000) + "/" + number + ".txt",
                     fileExtension: "txt", isDirectory: false, size: index, modificationDate: nil)
        }
        let output = try ActionResult(items: items, totalMatchCount: items.count, truncated: false,
                                      scanIncomplete: false, skippedCount: 0).toolOutput()
        XCTAssertLessThanOrEqual(output.utf8.count, ModelContextLimits.toolResultCharacters)
        XCTAssertTrue(output.contains("\"truncated\":true"))
    }

    func testPerformanceMetricsAreBounded() throws {
        let monitor = PerformanceMonitor(capacity: 3)
        for index in 0..<5 { _ = monitor.measure(.runtime, operation: "test \(index)") { index } }
        XCTAssertEqual(monitor.recent.count, 3)
        XCTAssertEqual(monitor.recent.last?.operation, "test 4")
    }
}

private actor WorkProbe {
    private(set) var active = 0
    private(set) var maximum = 0
    private(set) var started = 0
    private(set) var activeAtStart: [Int] = []
    func begin() { active += 1; started += 1; maximum = max(maximum, active); activeAtStart.append(active) }
    func end() { active -= 1 }
}

private actor AdjustableLimit {
    private(set) var value: Int
    init(_ value: Int) { self.value = value }
    func set(_ value: Int) { self.value = value }
}

private final class ResourceStateBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: ResourceConditions
    init(_ value: ResourceConditions) { storage = value }
    var value: ResourceConditions {
        get { lock.withLock { storage } }
        set { lock.withLock { storage = newValue } }
    }
}
