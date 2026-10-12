import XCTest
@testable import Hira

@MainActor
final class PlanTests: XCTestCase {
    private var base: URL!
    private var root: URL!
    private var grant: RuntimePermission!
    private var store: RuntimeStore!
    private var manager: TransactionManager!
    private var coordinator: PlanCoordinator!
    override func setUp() async throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        root = base.appendingPathComponent("scope")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for file in ["report.pdf", "wiring.pdf", "notes.txt", "old-copy.pdf"] { try Data(file.utf8).write(to: root.appendingPathComponent(file)) }
        grant = RuntimePermission(root: root)
        store = try RuntimeStore(url: base.appendingPathComponent("history.store"))
        manager = TransactionManager(store: store)
        coordinator = PlanCoordinator(transactions: manager, logger: ActivityLogger(store: store))
    }
    override func tearDown() async throws {
        coordinator = nil; manager = nil; store = nil
        try FileManager.default.removeItem(at: base)
    }
    private func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path) }
    private func plan(_ operations: [FileMutation]) async -> PreparedPlan {
        await coordinator.validate(title: "Test plan", summary: "Fixture changes", operations: operations, permission: grant)
    }

    func testOrderedPlanAndWholeUndo() async throws {
        let prepared = await plan([.createFolder(path: "Archive"), .move(source: "report.pdf", destination: "Archive/report.pdf"), .copy(source: "wiring.pdf", destination: "Archive/wiring.pdf")])
        XCTAssertEqual(prepared.plan.validation, .valid)
        XCTAssertFalse(exists("Archive"), "Validation must not mutate")
        let group = try await coordinator.execute(prepared)
        XCTAssertEqual(group.status, .completed)
        XCTAssertEqual(group.actions.map(\.execution), [.executed, .executed, .executed])
        XCTAssertTrue(exists("Archive/report.pdf"))
        let undone = try await coordinator.undo(groupID: group.id, permission: grant)
        XCTAssertEqual(undone.status, .undone)
        XCTAssertEqual(undone.actions.map(\.rollback), [.succeeded, .succeeded, .succeeded])
        XCTAssertFalse(exists("Archive"))
        XCTAssertTrue(exists("report.pdf"))
        XCTAssertTrue(exists("wiring.pdf"))
    }

    func testCreatedFolderReferencesUseDeclaredCase() async throws {
        let prepared = await plan([.createFolder(path: "Archive"), .move(source: "report.pdf", destination: "archive/report.pdf")])
        XCTAssertEqual(prepared.plan.validation, .valid)
        XCTAssertEqual(prepared.plan.actions[1].operation.destination, "Archive/report.pdf")
        let group = try await coordinator.execute(prepared)
        XCTAssertEqual(group.status, .completed)
        XCTAssertTrue(exists("Archive/report.pdf"))
        _ = try await coordinator.undo(groupID: group.id, permission: grant)
        XCTAssertFalse(exists("Archive"))
    }

    func testRepeatedSourceNameTargetsNewFolder() async throws {
        let prepared = await plan([.createFolder(path: "Archive"), .move(source: "report.pdf", destination: "report.pdf")])
        XCTAssertEqual(prepared.plan.validation, .valid)
        XCTAssertEqual(prepared.plan.actions[1].operation.destination, "Archive/report.pdf")
    }

    func testInvalidActionRejectsEntirePlan() async throws {
        let prepared = await plan([.createFolder(path: "Archive"), .move(source: "../../secret.txt", destination: "Archive/secret.txt")])
        XCTAssertEqual(prepared.plan.validation, .invalid)
        XCTAssertTrue(prepared.plan.actions[0].validated)
        XCTAssertNotNil(prepared.plan.actions[1].validationError)
        do { _ = try await coordinator.execute(prepared); XCTFail("Invalid plan must not execute") } catch {}
        XCTAssertFalse(exists("Archive"))
        XCTAssertTrue(manager.transactions.isEmpty)
    }

    func testFailureStopsRemainingAndRollsBackReverseOrder() async throws {
        let prepared = await plan([.createFolder(path: "Archive"), .move(source: "report.pdf", destination: "Archive/report.pdf"), .move(source: "wiring.pdf", destination: "Archive/wiring.pdf"), .createFolder(path: "NeverCreated")])
        try Data("edited during review".utf8).write(to: root.appendingPathComponent("wiring.pdf"))
        let group = try await coordinator.execute(prepared)
        XCTAssertEqual(group.status, .rolledBack)
        XCTAssertEqual(group.actions.map(\.execution), [.executed, .executed, .failed, .notExecuted])
        XCTAssertFalse(exists("NeverCreated"))
        XCTAssertFalse(exists("Archive"))
        XCTAssertTrue(exists("report.pdf"))
        let events = try store.load(ActivityEntry.self, category: "activity").filter { $0.status == .rollbackStarted }.sorted { $0.timestamp < $1.timestamp }
        XCTAssertEqual(events.map(\.action.capability.id), ["file.move", "file.createFolder"])
    }

    func testUnsafePlanUndoStopsAndRecordsPartialState() async throws {
        let prepared = await plan([.createFolder(path: "Archive"), .move(source: "report.pdf", destination: "Archive/report.pdf")])
        let group = try await coordinator.execute(prepared)
        try Data("new user data".utf8).write(to: root.appendingPathComponent("report.pdf"))
        let undone = try await coordinator.undo(groupID: group.id, permission: grant)
        XCTAssertEqual(undone.status, .partiallyRolledBack)
        XCTAssertEqual(undone.actions[1].rollback, .failed)
        XCTAssertEqual(undone.actions[0].rollback, .notAttempted)
        XCTAssertTrue(exists("Archive/report.pdf"))
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("report.pdf"), encoding: .utf8), "new user data")
    }

    func testMixedDestructiveGroupPersistsAndRestores() async throws {
        let prepared = await plan([.createFolder(path: "OldFiles"), .move(source: "notes.txt", destination: "OldFiles/notes.txt"), .delete(source: "old-copy.pdf")])
        XCTAssertEqual(prepared.plan.highestRisk, .destructive)
        let group = try await coordinator.execute(prepared)
        XCTAssertFalse(exists("old-copy.pdf"))
        let reloadStore = try RuntimeStore(url: base.appendingPathComponent("history.store"))
        let reloadManager = TransactionManager(store: reloadStore)
        let reload = PlanCoordinator(transactions: reloadManager, logger: ActivityLogger(store: reloadStore))
        XCTAssertEqual(reload.groups.first?.id, group.id)
        XCTAssertEqual(reloadManager.transactions.filter { $0.groupID == group.id }.count, 3)
        let undone = try await reload.undo(groupID: group.id, permission: grant)
        XCTAssertEqual(undone.status, .undone)
        XCTAssertTrue(exists("old-copy.pdf"))
        XCTAssertTrue(exists("notes.txt"))
        XCTAssertFalse(exists("OldFiles"))
    }

    func testDuplicateDestinationAndEmptyPlanRejected() async {
        let duplicate = await plan([.createFolder(path: "Archive"), .createFolder(path: "archive")])
        XCTAssertEqual(duplicate.plan.validation, .invalid)
        let empty = await plan([])
        XCTAssertEqual(empty.plan.validation, .invalid)
    }
}
