import XCTest
@testable import Hira

@MainActor
final class RuntimeConfirmationTests: XCTestCase {
    private var root: URL!
    private var folders: TestFolderScope!
    private var logger: ActivityLogger!
    private var runtime: HiraRuntime!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        folders = TestFolderScope(root: root)
        logger = ActivityLogger()
        runtime = HiraRuntime(folders: folders, logger: logger)
    }
    override func tearDown() async throws { try FileManager.default.removeItem(at: root) }

    private func waitForProposal() async throws -> PendingAction {
        for _ in 0..<200 {
            if let action = runtime.pendingAction { return action }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw MutationError.io("Timed out waiting for confirmation")
    }
    private func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: root.appendingPathComponent(name).path) }

    func testNoMutationBeforeApprovalThenExecutionAndUndoAreAudited() async throws {
        let task = Task { await runtime.propose(.createFolder(path: "Archive")) }
        let pending = try await waitForProposal()
        XCTAssertFalse(exists("Archive"))
        XCTAssertTrue(runtime.transactions.transactions.isEmpty)
        XCTAssertEqual(logger.entries.map(\.status), [.proposed])
        runtime.resolveConfirmation(id: UUID(), approved: true)
        XCTAssertNotNil(runtime.pendingAction, "An unrelated or stale button cannot approve an action")
        runtime.resolveConfirmation(id: pending.id, approved: true)
        let result = await task.value
        XCTAssertTrue(result.contains("Executed successfully"))
        XCTAssertTrue(exists("Archive"))
        XCTAssertEqual(logger.entries.map(\.status), [.executed, .approved, .proposed])
        let transaction = try XCTUnwrap(runtime.transactions.transactions.first)
        try await runtime.undo(transactionID: transaction.id)
        XCTAssertFalse(exists("Archive"))
        XCTAssertEqual(logger.entries.first?.status, .undone)
        XCTAssertEqual(Set(logger.entries.map(\.id)).count, logger.entries.count)
    }

    func testRejectedProposalNeverExecutes() async throws {
        let task = Task { await runtime.propose(.createFolder(path: "Archive")) }
        let pending = try await waitForProposal()
        runtime.resolveConfirmation(id: pending.id, approved: false)
        let result = await task.value
        XCTAssertTrue(result.contains("Rejected"))
        XCTAssertFalse(exists("Archive"))
        XCTAssertTrue(runtime.transactions.transactions.isEmpty)
        XCTAssertEqual(logger.entries.map(\.status), [.rejected, .proposed])
        XCTAssertTrue(runtime.rejectionNotice?.contains("Cancelled") == true)
        let retry = await runtime.propose(.createFolder(path: "Retry"))
        XCTAssertTrue(retry.contains("Cancelled"))
        XCTAssertNil(runtime.pendingAction)
        XCTAssertFalse(exists("Retry"))
        runtime.beginRequest()
        XCTAssertNil(runtime.rejectionNotice)
    }

    func testCancelledToolResumesWithoutMutation() async throws {
        let task = Task { await runtime.propose(.createFolder(path: "Archive")) }
        _ = try await waitForProposal()
        task.cancel()
        _ = await task.value
        XCTAssertNil(runtime.pendingAction)
        XCTAssertFalse(runtime.isProposing)
        XCTAssertFalse(exists("Archive"))
    }

    func testScopeChangeInvalidatesApproval() async throws {
        let task = Task { await runtime.propose(.createFolder(path: "Archive")) }
        let pending = try await waitForProposal()
        folders.grant = RuntimePermission(root: root)
        runtime.resolveConfirmation(id: pending.id, approved: true)
        let result = await task.value
        XCTAssertTrue(result.contains("did not complete"))
        XCTAssertFalse(exists("Archive"))
    }

    func testTraversalRejectedBeforeConfirmation() async {
        let result = await runtime.propose(.createFolder(path: "../../Desktop/escape"))
        XCTAssertTrue(result.contains("did not complete"))
        XCTAssertNil(runtime.pendingAction)
        XCTAssertEqual(logger.entries.first?.status, .denied)
    }

    func testConcurrentProposalsCannotReplaceConfirmation() async throws {
        let first = Task { await runtime.propose(.createFolder(path: "First")) }
        let pending = try await waitForProposal()
        let second = await runtime.propose(.createFolder(path: "Second"))
        XCTAssertTrue(second.contains("No further modification"))
        XCTAssertEqual(runtime.pendingAction?.id, pending.id)
        runtime.resolveConfirmation(id: pending.id, approved: false)
        _ = await first.value
        XCTAssertFalse(exists("First"))
        XCTAssertFalse(exists("Second"))
    }

    private func waitForPlan() async throws -> ActionPlan {
        for _ in 0..<200 {
            if let plan = runtime.planProposals.pendingPlan { return plan }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw MutationError.io("Timed out waiting for plan review")
    }

    func testPlanWaitsForApprovalAndCreatesOneGroup() async throws {
        let task = Task { await runtime.proposePlan(title: "Folders", summary: "Two folders", operations: [.createFolder(path: "Images"), .createFolder(path: "Documents")]) }
        let plan = try await waitForPlan()
        XCTAssertFalse(exists("Images"))
        XCTAssertFalse(exists("Documents"))
        XCTAssertTrue(runtime.plans.groups.isEmpty)
        runtime.planProposals.resolve(id: plan.id, approved: true)
        let response = await task.value
        XCTAssertTrue(response.contains("Plan completed"))
        XCTAssertEqual(runtime.plans.groups.count, 1)
        XCTAssertEqual(runtime.transactions.transactions.count, 2)
    }

    func testCancelledPlanHasNoTransactions() async throws {
        let task = Task { await runtime.proposePlan(title: "Folders", summary: "Two folders", operations: [.createFolder(path: "Images"), .createFolder(path: "Documents")]) }
        let plan = try await waitForPlan()
        runtime.planProposals.resolve(id: plan.id, approved: false)
        let response = await task.value
        XCTAssertTrue(response.contains("cancelled"))
        XCTAssertTrue(runtime.transactions.transactions.isEmpty)
        XCTAssertFalse(exists("Images"))
    }

    func testInvalidPlanCannotBeApprovedEvenByCallback() async throws {
        let task = Task { await runtime.proposePlan(title: "Unsafe", summary: "Invalid source", operations: [.createFolder(path: "Images"), .delete(source: "../../secret.txt")]) }
        let plan = try await waitForPlan()
        XCTAssertEqual(plan.validation, .invalid)
        runtime.planProposals.resolve(id: plan.id, approved: true)
        let response = await task.value
        XCTAssertTrue(response.contains("Plan rejected"))
        XCTAssertFalse(exists("Images"))
        XCTAssertTrue(runtime.plans.groups.isEmpty)
    }

    func testDeleteRequiresDestructiveConfirmation() async throws {
        try Data("keep until approved".utf8).write(to: root.appendingPathComponent("old-copy.pdf"))
        let task = Task { await runtime.propose(.delete(source: "old-copy.pdf")) }
        let pending = try await waitForProposal()
        XCTAssertEqual(pending.risk, .destructive)
        XCTAssertTrue(exists("old-copy.pdf"))
        XCTAssertFalse(exists(".hira-recovery"))
        runtime.resolveConfirmation(id: pending.id, approved: false)
        _ = await task.value
        XCTAssertTrue(exists("old-copy.pdf"))
    }

    func testOnlyOneMutationProposalCanBeHandledPerUserRequest() async throws {
        runtime.beginRequest()
        let first = Task { await runtime.propose(.createFolder(path: "First")) }
        let pending = try await waitForProposal()
        runtime.resolveConfirmation(id: pending.id, approved: true)
        let firstResponse = await first.value
        XCTAssertTrue(firstResponse.contains("Executed successfully"))

        let second = await runtime.propose(.createFolder(path: "Second"))
        XCTAssertTrue(second.contains("No further modification"))
        XCTAssertNil(runtime.pendingAction)
        XCTAssertTrue(exists("First"))
        XCTAssertFalse(exists("Second"))

        let plan = await runtime.proposePlan(title: "Third", summary: "Must wait", operations: [.createFolder(path: "Third")])
        XCTAssertTrue(plan.contains("No further modification"))
        XCTAssertNil(runtime.planProposals.pendingPlan)
        XCTAssertFalse(exists("Third"))
    }

    func testRiskAndCapabilitiesAreOwnedByRuntime() {
        XCTAssertEqual(CapabilityRegistry.all.filter { $0.risk == .sensitive }.map(\.id), ["file.createFolder", "file.copy", "file.move", "file.rename", "file.organize", "calendar.createEvent", "calendar.updateEvent", "reminders.create", "reminders.update", "reminders.complete", "productivity.plan", "app.launch", "app.activate", "app.openFile", "app.openURL", "shortcut.run", "ui.inspect", "ui.press", "ui.setText", "ui.focus", "ui.visual.inspect", "ui.visual.click", "ui.performTask"])
        XCTAssertEqual(CapabilityRegistry.all.filter { $0.risk == .destructive }.map(\.id), ["file.delete", "photos.deleteAssets", "calendar.deleteEvent", "reminders.delete"])
    }
}

@MainActor
private final class TestFolderScope: FolderPermissionProviding {
    let selectedURL: URL?
    var grant: RuntimePermission
    init(root: URL) { selectedURL = root; grant = RuntimePermission(root: root) }
    func permission() throws -> RuntimePermission { grant }
}
