import Foundation
import XCTest
@testable import Hira

@MainActor
final class TaskOrchestratorTests: XCTestCase {
    func testPlannerCatalogExactlyMatchesProductionTaskExecutor() {
        // Every planner capability is executable; the executor's only extras are the fast-path-only ones.
        XCTAssertEqual(FoundationTaskPlanner.supportedCapabilityIdentifiers,
                       RuntimeTaskCapabilityExecutor.supportedCapabilityIdentifiers
                           .subtracting(RuntimeTaskCapabilityExecutor.fastPathOnlyCapabilityIdentifiers))
        XCTAssertTrue(FoundationTaskPlanner.planningCapabilities.allSatisfy {
            CapabilityRegistry.capability(id: $0.identifier) != nil
        })
    }

    func testPolicyRecomputesRiskReversibilityAndCatalogFromConcreteSteps() throws {
        let step = TaskStep(order: 0, domain: .files, capabilityIdentifier: "file.delete",
            arguments: .fileMutation(.delete(source: "old.txt")), risk: .safe)
        let plan = try TaskPolicy.validate(makePlan([step]))

        XCTAssertEqual(plan.highestRisk, .destructive)
        XCTAssertEqual(plan.steps[0].risk, .destructive)
        XCTAssertTrue(plan.steps[0].reversible)
        XCTAssertTrue(plan.steps[0].requiresConfirmation)
        XCTAssertEqual(plan.estimatedCapabilities, ["file.delete"])
        XCTAssertTrue(plan.reviewSummary.contains("STOP for Allow Once"))
    }

    func testPolicyRejectsUnsupportedMismatchedSensitiveAndOversizedPlans() {
        assertPolicyError(.unsupportedCapability("invented.capability")) {
            try TaskPolicy.validate(makePlan([TaskStep(order: 0, domain: .files,
                capabilityIdentifier: "invented.capability", arguments: .none)]))
        }
        assertPolicyError(.invalidArguments("file.search")) {
            try TaskPolicy.validate(makePlan([TaskStep(order: 0, domain: .files,
                capabilityIdentifier: "file.search", arguments: .none)]))
        }
        assertPolicyError(.sensitiveData) {
            try TaskPolicy.validate(makePlan([TaskStep(order: 0, domain: .uiControl,
                capabilityIdentifier: "ui.performTask",
                arguments: .uiTask(applicationName: "Browser", bundleIdentifier: nil,
                                   goal: "Enter my password and one-time code"))]))
        }
        let oversized = (0...TaskPolicy.maximumSteps).map {
            TaskStep(order: $0, domain: .files, capabilityIdentifier: "file.list", arguments: .none)
        }
        assertPolicyError(.excessivePlanSize) { try TaskPolicy.validate(makePlan(oversized)) }
    }

    func testPolicyRejectsForwardDependenciesAndSilentRefinementExpansion() throws {
        var first = TaskStep(order: 0, domain: .files, capabilityIdentifier: "file.list", arguments: .none)
        let second = TaskStep(order: 1, domain: .files, capabilityIdentifier: "file.search",
                              arguments: .fileQuery("report"))
        first.dependencies = [second.id]
        assertPolicyError(.invalidDependency) { try TaskPolicy.validate(makePlan([first, second])) }

        var refinement = second
        refinement.order = 0
        assertPolicyError(.silentCapabilityExpansion) {
            try TaskPolicy.validate(makePlan([refinement]), allowingCapabilities: ["file.list"])
        }

        let unresolved = TaskStep(order: 0, domain: .applications,
            capabilityIdentifier: "app.openFile",
            arguments: .openResource(path: "{{latestFile}}", applicationName: "Preview"))
        assertPolicyError(.invalidDependency) { try TaskPolicy.validate(makePlan([unresolved])) }
    }

    func testReviewedPlanExecutesSequentiallyAndCarriesTaskMemory() async {
        let first = TaskStep(order: 0, domain: .files, capabilityIdentifier: "file.search",
                             arguments: .fileQuery("report"))
        let second = TaskStep(order: 1, domain: .applications, capabilityIdentifier: "app.openFile",
                              arguments: .openResource(path: "{{found}}", applicationName: nil),
                              dependencies: [first.id])
        let executor = FakeTaskExecutor()
        executor.results[first.id] = TaskStepResult(summary: "Found report", resolvedResources: ["found": "report.pdf"])
        let orchestrator = makeOrchestrator(plan: makePlan([first, second]), executor: executor)

        orchestrator.start(goal: "Find and open the report")
        await approvePlan(orchestrator)
        await waitUntilFinished(orchestrator)

        XCTAssertEqual(executor.executed, [first.id, second.id])
        XCTAssertEqual(executor.memories[1].resolvedResources["found"], "report.pdf")
        XCTAssertEqual(orchestrator.activePlan?.status, .completed)
    }

    func testPlanDenialExecutesNothing() async {
        let executor = FakeTaskExecutor()
        let step = TaskStep(order: 0, domain: .files, capabilityIdentifier: "file.list", arguments: .none)
        let orchestrator = makeOrchestrator(plan: makePlan([step]), executor: executor)

        orchestrator.start(goal: "List files")
        let approval = await waitForPlanApproval(orchestrator)
        orchestrator.resolvePlanApproval(id: approval.id, approved: false)
        await waitUntilFinished(orchestrator)

        XCTAssertTrue(executor.executed.isEmpty)
        XCTAssertEqual(orchestrator.activePlan?.status, .cancelled)
    }

    func testExternalEffectAlwaysPausesAndAllowOnceExecutesExactlyOneStep() async {
        let effect = TaskStep(order: 0, domain: .uiControl, capabilityIdentifier: "ui.performTask",
            arguments: .uiTask(applicationName: "Mail", bundleIdentifier: "com.apple.mail",
                               goal: "Send the drafted message"))
        let executor = FakeTaskExecutor()
        let orchestrator = makeOrchestrator(plan: makePlan([effect]), executor: executor)

        orchestrator.start(goal: "Send the drafted message")
        await approvePlan(orchestrator)
        let approval = await waitForEffectApproval(orchestrator)
        XCTAssertEqual(orchestrator.activePlan?.highestRisk, .externalEffect)
        XCTAssertTrue(executor.executed.isEmpty)
        orchestrator.resolveEffectApproval(id: approval.id, approved: true)
        await waitUntilFinished(orchestrator)

        XCTAssertEqual(executor.executed, [effect.id])
        XCTAssertEqual(orchestrator.activePlan?.status, .completed)
    }

    func testExternalEffectDenialNeverInvokesExecutor() async {
        let effect = TaskStep(order: 0, domain: .uiControl, capabilityIdentifier: "ui.performTask",
            arguments: .uiTask(applicationName: "Store", bundleIdentifier: nil, goal: "Purchase this item"))
        let executor = FakeTaskExecutor()
        let orchestrator = makeOrchestrator(plan: makePlan([effect]), executor: executor)

        orchestrator.start(goal: "Purchase this item")
        await approvePlan(orchestrator)
        let approval = await waitForEffectApproval(orchestrator)
        orchestrator.resolveEffectApproval(id: approval.id, approved: false)
        await waitUntilFinished(orchestrator)

        XCTAssertTrue(executor.executed.isEmpty)
        XCTAssertEqual(orchestrator.activePlan?.steps[0].status, .blocked)
        XCTAssertEqual(orchestrator.activePlan?.status, .cancelled)
    }

    func testDestructiveCapabilityGetsASeparateAllowOnceGate() async {
        let deletion = TaskStep(order: 0, domain: .files, capabilityIdentifier: "file.delete",
            arguments: .fileMutation(.delete(source: "old.pdf")))
        let executor = FakeTaskExecutor()
        let orchestrator = makeOrchestrator(plan: makePlan([deletion]), executor: executor)

        orchestrator.start(goal: "Recoverably delete old.pdf")
        await approvePlan(orchestrator)
        let approval = await waitForEffectApproval(orchestrator)
        XCTAssertTrue(approval.reason.contains("Destructive action"))
        XCTAssertTrue(executor.executed.isEmpty)
        orchestrator.resolveEffectApproval(id: approval.id, approved: false)
        await waitUntilFinished(orchestrator)

        XCTAssertTrue(executor.executed.isEmpty)
    }

    func testClarificationSelectionResumesSameStepWithBoundedMemory() async {
        let step = TaskStep(order: 0, domain: .files, capabilityIdentifier: "file.search",
                            arguments: .fileQuery("report"))
        let executor = FakeTaskExecutor()
        executor.clarifyOnce = step.id
        let orchestrator = makeOrchestrator(plan: makePlan([step]), executor: executor)

        orchestrator.start(goal: "Find the report")
        await approvePlan(orchestrator)
        let clarification = await waitForClarification(orchestrator)
        orchestrator.resolveClarification(id: clarification.id, selection: "report-final.pdf")
        await waitUntilFinished(orchestrator)

        XCTAssertEqual(executor.executed, [step.id, step.id])
        XCTAssertEqual(executor.memories.last?.resolvedResources["userSelection"], "report-final.pdf")
        XCTAssertEqual(orchestrator.activePlan?.status, .completed)
    }

    func testFailureStopsDependentStepAndPersistsPartialHistory() async {
        let first = TaskStep(order: 0, domain: .files, capabilityIdentifier: "file.search",
                             arguments: .fileQuery("missing"))
        let second = TaskStep(order: 1, domain: .applications, capabilityIdentifier: "app.openFile",
                              arguments: .openResource(path: "missing", applicationName: nil), dependencies: [first.id])
        let executor = FakeTaskExecutor()
        executor.failures[first.id] = FakeFailure.expected
        let orchestrator = makeOrchestrator(plan: makePlan([first, second]), executor: executor)

        orchestrator.start(goal: "Open missing")
        await approvePlan(orchestrator)
        await waitUntilFinished(orchestrator)

        XCTAssertEqual(executor.executed, [first.id])
        XCTAssertEqual(orchestrator.activePlan?.steps[0].status, .failed)
        XCTAssertEqual(orchestrator.activePlan?.steps[1].status, .blocked)
        XCTAssertEqual(orchestrator.history.first?.finalStatus, .failed)
    }

    func testStopAndUndoRollsBackOnlyCompletedReversibleStep() async {
        let first = TaskStep(order: 0, domain: .files, capabilityIdentifier: "file.createFolder",
                             arguments: .fileMutation(.createFolder(path: "Archive")))
        let second = TaskStep(order: 1, domain: .applications, capabilityIdentifier: "app.launch",
                              arguments: .application(name: "TextEdit", bundleIdentifier: nil))
        let executor = FakeTaskExecutor()
        executor.results[first.id] = TaskStepResult(summary: "Created", rollbackToken: "token")
        executor.suspendedStep = second.id
        let orchestrator = makeOrchestrator(plan: makePlan([first, second]), executor: executor)

        orchestrator.start(goal: "Create then launch")
        await approvePlan(orchestrator)
        for _ in 0..<2_000 where !executor.executed.contains(second.id) { await Task.yield() }
        orchestrator.stop(undoSafeChanges: true)
        await waitUntilFinished(orchestrator)

        XCTAssertEqual(executor.rolledBack, [first.id])
        XCTAssertEqual(orchestrator.activePlan?.steps[0].status, .rolledBack)
        XCTAssertEqual(orchestrator.activePlan?.status, .cancelled)
    }

    func testRefinementCannotSilentlyIntroduceNewCapability() async {
        let search = TaskStep(order: 0, domain: .files, capabilityIdentifier: "file.search",
                              arguments: .fileQuery("report"))
        let placeholder = TaskStep(order: 1, domain: .files, capabilityIdentifier: "file.list", arguments: .none)
        let introduced = TaskStep(order: 1, domain: .applications, capabilityIdentifier: "app.launch",
                                  arguments: .application(name: "TextEdit", bundleIdentifier: nil))
        let executor = FakeTaskExecutor()
        executor.results[search.id] = TaskStepResult(summary: "Several results",
            resolvedResources: ["requiresRefinement": "true"])
        let refiner = FakeTaskRefiner(replacement: [introduced])
        let orchestrator = makeOrchestrator(plan: makePlan([search, placeholder]), executor: executor, refiner: refiner)

        orchestrator.start(goal: "Search then continue")
        await approvePlan(orchestrator)
        await waitUntilFinished(orchestrator)

        XCTAssertEqual(executor.executed, [search.id])
        XCTAssertEqual(orchestrator.activePlan?.status, .partiallyCompleted)
        XCTAssertTrue(orchestrator.errorMessage?.contains("reviewed scope") == true)
    }

    func testConcreteDiscoveryPlaceholderSkipsModelRefinement() async {
        let search = TaskStep(order: 0, domain: .files, capabilityIdentifier: "file.search",
                              arguments: .fileQuery("wiring PDF"))
        let open = TaskStep(order: 1, domain: .applications, capabilityIdentifier: "app.openFile",
                            arguments: .openResource(path: "{{latestFile}}", applicationName: "Preview"),
                            dependencies: [search.id])
        let executor = FakeTaskExecutor()
        executor.results[search.id] = TaskStepResult(summary: "Found two PDFs", resolvedResources: [
            "latestFile": "wiring-v2.pdf", "requiresRefinement": "true"
        ])
        let refiner = FakeTaskRefiner(replacement: [])
        let orchestrator = makeOrchestrator(plan: makePlan([search, open]), executor: executor, refiner: refiner)

        orchestrator.start(goal: "Find the newest wiring PDF and open it in Preview")
        await approvePlan(orchestrator)
        await waitUntilFinished(orchestrator)

        XCTAssertEqual(refiner.callCount, 0)
        XCTAssertEqual(executor.executed, [search.id, open.id])
        XCTAssertEqual(executor.memories.last?.resolvedResources["latestFile"], "wiring-v2.pdf")
        XCTAssertEqual(orchestrator.activePlan?.status, .completed)
    }

    func testRelaunchMarksPersistedActiveTaskInterruptedWithoutResumingIt() throws {
        let store = try RuntimeStore(inMemory: true)
        var plan = makePlan([TaskStep(order: 0, domain: .uiControl,
            capabilityIdentifier: "ui.performTask",
            arguments: .uiTask(applicationName: "TextEdit", bundleIdentifier: nil, goal: "Create a note"))])
        plan.status = .running
        try store.save(plan, key: "active-task", category: "active-task")
        let executor = FakeTaskExecutor()

        let orchestrator = TaskOrchestrator(planner: FakeTaskPlanner(plan: plan), executor: executor, store: store)

        XCTAssertNil(orchestrator.activePlan, "A relaunch must start with an idle command surface.")
        XCTAssertEqual(orchestrator.history.first?.finalStatus, .interrupted)
        XCTAssertTrue(executor.executed.isEmpty)
        XCTAssertTrue(try store.load(TaskPlan.self, category: "active-task").isEmpty)
    }

    func testTaskHistoryOmitsUITaskGoalAndStoresOnlyHighLevelSummary() async throws {
        let privateText = "private note contents"
        let step = TaskStep(order: 0, domain: .uiControl, capabilityIdentifier: "ui.performTask",
            arguments: .uiTask(applicationName: "TextEdit", bundleIdentifier: nil,
                               goal: "Type \(privateText) into the document"))
        let executor = FakeTaskExecutor()
        let store = try RuntimeStore(inMemory: true)
        let plan = TaskPlan(title: "Create a note", userGoal: "Type '\(privateText)' into my note", steps: [step])
        let orchestrator = TaskOrchestrator(planner: FakeTaskPlanner(plan: plan), executor: executor, store: store)

        orchestrator.start(goal: plan.userGoal)
        await approvePlan(orchestrator)
        await waitUntilFinished(orchestrator)

        let data = try JSONEncoder().encode(orchestrator.history)
        let encoded = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(encoded.contains(privateText))
        XCTAssertFalse(encoded.localizedCaseInsensitiveContains("AXUIElement"))
        XCTAssertFalse(encoded.localizedCaseInsensitiveContains("screenshot"))
    }

    private func makePlan(_ steps: [TaskStep]) -> TaskPlan {
        TaskPlan(title: "Test task", userGoal: "Test goal", steps: steps)
    }

    private func makeOrchestrator(plan: TaskPlan, executor: FakeTaskExecutor,
                                  refiner: (any TaskPlanRefining)? = nil) -> TaskOrchestrator {
        TaskOrchestrator(planner: FakeTaskPlanner(plan: plan), executor: executor,
                         refiner: refiner, store: try! RuntimeStore(inMemory: true))
    }

    private func approvePlan(_ orchestrator: TaskOrchestrator) async {
        let approval = await waitForPlanApproval(orchestrator)
        orchestrator.resolvePlanApproval(id: approval.id, approved: true)
    }

    private func waitForPlanApproval(_ orchestrator: TaskOrchestrator) async -> TaskApprovalRequest {
        for _ in 0..<2_000 {
            if let value = orchestrator.pendingApproval { return value }
            await Task.yield()
        }
        return try! XCTUnwrap(orchestrator.pendingApproval)
    }

    private func waitForEffectApproval(_ orchestrator: TaskOrchestrator) async -> TaskEffectApprovalRequest {
        for _ in 0..<2_000 {
            if let value = orchestrator.pendingEffectApproval { return value }
            await Task.yield()
        }
        return try! XCTUnwrap(orchestrator.pendingEffectApproval)
    }

    private func waitForClarification(_ orchestrator: TaskOrchestrator) async -> TaskClarificationRequest {
        for _ in 0..<2_000 {
            if let value = orchestrator.pendingClarification { return value }
            await Task.yield()
        }
        return try! XCTUnwrap(orchestrator.pendingClarification)
    }

    private func waitUntilFinished(_ orchestrator: TaskOrchestrator) async {
        for _ in 0..<5_000 {
            if orchestrator.activePlan?.status.isTerminal == true { return }
            await Task.yield()
        }
        XCTFail("The task orchestrator did not reach a terminal state.")
    }

    private func assertPolicyError(_ expected: TaskPolicyError, _ body: () throws -> TaskPlan,
                                   file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try body(), file: file, line: line) { error in
            XCTAssertEqual(error as? TaskPolicyError, expected, file: file, line: line)
        }
    }
}

@MainActor
private final class FakeTaskPlanner: TaskPlanning {
    let output: TaskPlan
    init(plan: TaskPlan) { output = plan }
    func plan(goal: String) async throws -> TaskPlan { output }
}

private enum FakeFailure: LocalizedError { case expected
    var errorDescription: String? { "Expected test failure" }
}

@MainActor
private final class FakeTaskExecutor: TaskCapabilityExecuting {
    var results: [UUID: TaskStepResult] = [:]
    var failures: [UUID: any Error] = [:]
    var clarifyOnce: UUID?
    var suspendedStep: UUID?
    var executed: [UUID] = []
    var memories: [TaskMemory] = []
    var rolledBack: [UUID] = []

    func execute(step: TaskStep, memory: TaskMemory) async throws -> TaskStepResult {
        executed.append(step.id)
        memories.append(memory)
        if clarifyOnce == step.id {
            clarifyOnce = nil
            throw TaskOrchestratorError.clarification("Which report?", ["report-final.pdf", "report-draft.pdf"])
        }
        if let error = failures[step.id] { throw error }
        if suspendedStep == step.id {
            try await Task.sleep(for: .seconds(30))
        }
        return results[step.id] ?? TaskStepResult(summary: "Completed \(step.capabilityIdentifier)")
    }

    func rollback(step: TaskStep, token: String) async throws { rolledBack.append(step.id) }
    func cancelActiveWork() async {}
}

@MainActor
private final class FakeTaskRefiner: TaskPlanRefining {
    let replacement: [TaskStep]
    private(set) var callCount = 0
    init(replacement: [TaskStep]) { self.replacement = replacement }
    func refine(plan: TaskPlan, memory: TaskMemory, afterStep: TaskStep) async throws -> [TaskStep] {
        callCount += 1
        return replacement
    }
}
