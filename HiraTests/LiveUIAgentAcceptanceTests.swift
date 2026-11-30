import AppKit
import Foundation
import XCTest
@testable import Hira

/// Opt-in acceptance against Hira's real Local Control runtime and its disposable local fixture.
/// Normal regression runs skip this test because they must never manipulate the developer's GUI.
@MainActor
final class LiveUIAgentAcceptanceTests: XCTestCase {
    func testRealTextEditSetTextAndFreshVerification() async throws {
        let marker = URL(fileURLWithPath: "/tmp/hira-v08-live-acceptance.pid")
        let markedPID = try? String(contentsOf: marker, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard ProcessInfo.processInfo.environment["HIRA_LIVE_AX_ACCEPTANCE"] == "1" || markedPID != nil else {
            throw XCTSkip("Set HIRA_LIVE_AX_ACCEPTANCE=1 with a disposable TextEdit target to run.")
        }
        guard let rawPID = ProcessInfo.processInfo.environment["HIRA_LIVE_TARGET_PID"] ?? markedPID,
              let pid = Int32(rawPID),
              let running = NSRunningApplication(processIdentifier: pid),
              running.bundleIdentifier == "com.fateen.HiraAcceptanceFixture" else {
            XCTFail("HIRA_LIVE_TARGET_PID must identify the disposable Hira acceptance fixture.")
            return
        }
        running.activate(options: [.activateAllWindows])
        try await Task.sleep(for: .milliseconds(200))

        let store = try RuntimeStore(inMemory: true)
        let logger = ActivityLogger(store: store)
        let control = ControlRuntime(logger: logger)
        let expectedText = "Hira v1.2 live acceptance"
        let decisions = LiveTextEditDecisionProvider(expectedText: expectedText)
        let loop = AgentExecutionLoop(control: control, decisions: decisions, logger: logger, store: store)
        let target = ApplicationItem(displayName: "Hira Acceptance Fixture", bundleIdentifier: "com.fateen.HiraAcceptanceFixture",
            isRunning: true, isFrontmost: running.isActive, processIdentifier: pid)

        let operation = Task {
            await loop.start(request: "Write '\(expectedText)' into this disposable document.", target: target)
        }
        for _ in 0..<2_000 where loop.pendingTaskApproval == nil { await Task.yield() }
        let approval = try XCTUnwrap(loop.pendingTaskApproval)
        loop.resolveTaskApproval(id: approval.id, approved: true)
        let result = await operation.value

        let trace = loop.session?.trace.map(\.summary).joined(separator: " -> ") ?? "none"
        XCTAssertEqual(result.status, .completed, "\(result.summary) Trace: \(trace)")
        XCTAssertEqual(result.actionCount, 1)
        XCTAssertEqual(decisions.observationCount, 2)
        XCTAssertTrue(decisions.sawVerifiedText)
    }

    func testRealFoundationModelDrivesTextEditLoop() async throws {
        let marker = URL(fileURLWithPath: "/tmp/hira-v08-live-foundation.pid")
        let markedPID = try? String(contentsOf: marker, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let rawPID = ProcessInfo.processInfo.environment["HIRA_LIVE_TARGET_PID"] ?? markedPID,
              let pid = Int32(rawPID),
              let running = NSRunningApplication(processIdentifier: pid),
              running.bundleIdentifier == "com.fateen.HiraAcceptanceFixture" else {
            throw XCTSkip("Create the live Foundation acceptance marker with the disposable Hira fixture PID to run.")
        }
        running.activate(options: [.activateAllWindows])
        try await Task.sleep(for: .milliseconds(200))

        let store = try RuntimeStore(inMemory: true)
        let logger = ActivityLogger(store: store)
        let control = ControlRuntime(logger: logger)
        let loop = AgentExecutionLoop(control: control, decisions: FoundationUIAgentDecisionProvider(),
            logger: logger, store: store)
        let target = ApplicationItem(displayName: "Hira Acceptance Fixture", bundleIdentifier: "com.fateen.HiraAcceptanceFixture",
            isRunning: true, isFrontmost: running.isActive, processIdentifier: pid)
        let expectedText = "Hira v1.2 model acceptance \(UUID().uuidString.prefix(8))"

        let probeSession = UUID()
        let probe = try await control.observe(application: target, sessionID: probeSession)
        let initialValues = probe.elements.compactMap(\.value)
        XCTAssertFalse(initialValues.contains(expectedText),
            "The supposedly fresh acceptance value was already present before the loop.")
        await control.endSession(id: probeSession)

        let operation = Task {
            await loop.start(request: "Write '\(expectedText)' into this disposable document.", target: target)
        }
        for _ in 0..<2_000 where loop.pendingTaskApproval == nil { await Task.yield() }
        let approval = try XCTUnwrap(loop.pendingTaskApproval)
        loop.resolveTaskApproval(id: approval.id, approved: true)
        let result = await operation.value

        let trace = loop.session?.trace.map(\.summary).joined(separator: " -> ") ?? "none"
        XCTAssertEqual(result.status, .completed,
            "Expected: \(expectedText). \(result.summary) Trace: \(trace)")
        XCTAssertGreaterThanOrEqual(result.actionCount, 1)
        XCTAssertLessThanOrEqual(result.actionCount, 3)
    }

    func testDescribeDisposableWindow() async throws {
        guard let pid = ProcessInfo.processInfo.environment["HIRA_LIVE_TARGET_PID"].flatMap(Int32.init),
              let running = NSRunningApplication(processIdentifier: pid),
              running.bundleIdentifier == "com.fateen.HiraAcceptanceFixture" else {
            throw XCTSkip("Requires a disposable Hira fixture")
        }
        let store = try RuntimeStore(inMemory: true)
        let logger = ActivityLogger(store: store)
        let control = ControlRuntime(logger: logger)
        let target = ApplicationItem(displayName: "Hira Acceptance Fixture", bundleIdentifier: "com.fateen.HiraAcceptanceFixture",
            isRunning: true, isFrontmost: running.isActive, processIdentifier: pid)
        let loop = AgentExecutionLoop(control: control, decisions: FoundationUIAgentDecisionProvider(), logger: logger, store: store)
        let result = await loop.start(request: "Describe this window", target: target, taskScopeApproved: true)
        XCTAssertEqual(result.status, .completed, result.summary)
        XCTAssertTrue(result.summary.localizedCaseInsensitiveContains("acceptance"), result.summary)
        XCTAssertEqual(result.actionCount, 0)
    }

    func testRealVisualCaptureOCRClickAndCleanup() async throws {
        let marker = URL(fileURLWithPath: "/tmp/hira-v09-live-visual.pid")
        let markedPID = try? String(contentsOf: marker, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let rawPID = ProcessInfo.processInfo.environment["HIRA_LIVE_TARGET_PID"] ?? markedPID,
              let pid = Int32(rawPID),
              let running = NSRunningApplication(processIdentifier: pid),
              running.bundleIdentifier == "com.fateen.HiraAcceptanceFixture" else {
            throw XCTSkip("Create the live visual acceptance marker with the disposable Hira fixture PID to run.")
        }
        // A visual click lands on whatever is on top: wait until the fixture really is frontmost
        // (earlier stages may still be handing focus back) instead of a fixed short delay.
        for _ in 0..<3 where NSWorkspace.shared.frontmostApplication?.processIdentifier != pid {
            running.activate(options: [.activateAllWindows])
            for _ in 0..<50 where NSWorkspace.shared.frontmostApplication?.processIdentifier != pid {
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        XCTAssertEqual(NSWorkspace.shared.frontmostApplication?.processIdentifier, pid, "Fixture must be frontmost")
        try await Task.sleep(for: .milliseconds(300))

        let store = try RuntimeStore(inMemory: true)
        let logger = ActivityLogger(store: store)
        let control = ControlRuntime(logger: logger)
        let target = ApplicationItem(displayName: "Hira Acceptance Fixture", bundleIdentifier: "com.fateen.HiraAcceptanceFixture",
            isRunning: true, isFrontmost: running.isActive, processIdentifier: pid)
        let sessionID = UUID()
        addTeardownBlock { @MainActor in
            await control.endSession(id: sessionID)
        }

        await control.refreshStatus()
        XCTAssertTrue(control.visualControlReady, "Hira must report Visual Control ready.")

        let prepared = try await control.observe(application: target, sessionID: sessionID)

        let visual = try await control.captureVisual(application: target, sessionID: sessionID,
                                                     axObservationID: prepared.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: visual.imageURL.path))
        XCTAssertGreaterThan(visual.pixelWidth, 0)
        XCTAssertGreaterThan(visual.pixelHeight, 0)
        XCTAssertLessThanOrEqual(max(visual.pixelWidth, visual.pixelHeight),
                                 LocalControlConfiguration.maximumVisualDimension)
        let observedTitle = try XCTUnwrap(visual.windowTitle)
        let recognized = try XCTUnwrap(visual.ocrItems.first(where: {
            let letters = $0.text.lowercased().filter(\.isLetter)
            return letters.contains("activate") && letters.contains("acceptance")
        }), "Vision OCR must recognize visible text in the disposable window “\(observedTitle)”. Results: \(visual.ocrItems.map(\.text))")

        let proposal = VisualTargetProposal(observationID: visual.id, bounds: recognized.bounds,
            description: "the fixture's Activate Acceptance control", associatedText: recognized.text,
            confidence: Double(recognized.confidence))
        let visualTarget = try control.registerVisualTarget(proposal, observation: visual)
        try await control.performVisualClick(targetID: visualTarget.id)

        let verified = try await control.observe(application: target, sessionID: sessionID)
        XCTAssertEqual(verified.taskID, sessionID)
        XCTAssertTrue(verified.elements.contains(where: {
            ($0.value ?? $0.title ?? "").localizedCaseInsensitiveContains("Visual state: passed")
                || ($0.value ?? $0.title ?? "").localizedCaseInsensitiveContains("Visual Passed")
        }))
        XCTAssertFalse(FileManager.default.fileExists(atPath: visual.imageURL.path),
                       "The task-scoped screenshot must be deleted after the click.")
    }

    func testRealMultiAppSessionsInvalidateCrossApplicationHandles() async throws {
        // The release verifier launches two independent processes of the Hira-owned fixture, so
        // this test never depends on TextEdit/Preview restored-window state or quits a user's app.
        let marker = URL(fileURLWithPath: "/tmp/hira-v11-live-multiapp.pid")
        let pids = ((try? String(contentsOf: marker, encoding: .utf8)) ?? "")
            .split(whereSeparator: \.isNewline).compactMap { Int32($0.trimmingCharacters(in: .whitespaces)) }
        let fixtures = pids.compactMap(NSRunningApplication.init(processIdentifier:))
            .filter { $0.bundleIdentifier == "com.fateen.HiraAcceptanceFixture" && !$0.isTerminated }
        guard fixtures.count == 2, fixtures[0].processIdentifier != fixtures[1].processIdentifier else {
            throw XCTSkip("The release verifier launches two disposable fixture processes for this test.")
        }

        let store = try RuntimeStore(inMemory: true)
        let control = ControlRuntime(logger: ActivityLogger(store: store))
        await control.refreshStatus()
        XCTAssertTrue(control.accessibilityGranted)
        func item(_ app: NSRunningApplication) -> ApplicationItem {
            ApplicationItem(displayName: "Hira Acceptance Fixture", bundleIdentifier: "com.fateen.HiraAcceptanceFixture",
                isRunning: true, isFrontmost: app.isActive, processIdentifier: app.processIdentifier)
        }

        let firstSession = UUID()
        let first = try await control.observe(application: item(fixtures[0]), sessionID: firstSession)
        let firstHandle = try XCTUnwrap(first.elements.first(where: { !$0.actions.isEmpty })?.id)
        await control.endSession(id: firstSession)

        let secondSession = UUID()
        let second = try await control.observe(application: item(fixtures[1]), sessionID: secondSession)
        XCTAssertEqual(second.taskID, secondSession)
        XCTAssertEqual(second.bundleIdentifier, "com.fateen.HiraAcceptanceFixture")
        XCTAssertFalse(second.elements.contains(where: { $0.id == firstHandle }),
                       "A second application's session must not reuse the first application's handles.")
        XCTAssertThrowsError(try control.action(handle: firstHandle, kind: .press))
        await control.endSession(id: secondSession)
    }
}

/// Opt-in smoke test for the real on-device general planner and review boundary.
/// It deliberately cancels at review, so it does not claim end-to-end capability execution.
@MainActor
final class LiveTaskPlannerAcceptanceTests: XCTestCase {
    func testRealFoundationPlannerProducesReviewedNativePlan() async throws {
        let marker = URL(fileURLWithPath: "/tmp/hira-v101-live-planner")
        guard FileManager.default.fileExists(atPath: marker.path) else {
            throw XCTSkip("Create /tmp/hira-v101-live-planner to run the real planner smoke test.")
        }
        let planner = FoundationTaskPlanner()
        let executor = ReviewBoundaryExecutor()
        let orchestrator = TaskOrchestrator(planner: planner, executor: executor,
            refiner: planner, store: try RuntimeStore(inMemory: true))

        orchestrator.start(goal: "Find the newest wiring PDF and open it in Preview.")
        for _ in 0..<10_000 {
            if orchestrator.pendingApproval != nil || orchestrator.errorMessage != nil { break }
            try await Task.sleep(for: .milliseconds(2))
        }
        let approval = try XCTUnwrap(orchestrator.pendingApproval, orchestrator.errorMessage ?? "No review appeared.")
        let plan = try XCTUnwrap(orchestrator.activePlan)
        XCTAssertFalse(plan.steps.isEmpty)
        XCTAssertLessThanOrEqual(plan.steps.count, TaskPolicy.maximumSteps)
        XCTAssertTrue(plan.estimatedCapabilities.contains("file.search"), plan.reviewSummary)
        XCTAssertTrue(plan.estimatedCapabilities.contains("app.openFile"), plan.reviewSummary)
        XCTAssertTrue(plan.steps.allSatisfy { CapabilityRegistry.capability(id: $0.capabilityIdentifier) != nil })
        XCTAssertFalse(approval.review.isEmpty)

        orchestrator.resolvePlanApproval(id: approval.id, approved: false)
        for _ in 0..<2_000 where orchestrator.activePlan?.status.isTerminal != true { await Task.yield() }
        XCTAssertEqual(orchestrator.activePlan?.status, .cancelled)
        XCTAssertEqual(executor.executionCount, 0)
    }
}

@MainActor
private final class ReviewBoundaryExecutor: TaskCapabilityExecuting {
    private(set) var executionCount = 0
    func execute(step: TaskStep, memory: TaskMemory) async throws -> TaskStepResult {
        executionCount += 1
        return TaskStepResult(summary: "Unexpected execution")
    }
}

@MainActor
private final class LiveTextEditDecisionProvider: UIAgentDecisionProviding {
    private let expectedText: String
    private(set) var observationCount = 0
    private(set) var sawVerifiedText = false

    init(expectedText: String) { self.expectedText = expectedText }

    func decision(for context: UIAgentStepContext) async throws -> UIAgentDecision {
        observationCount += 1
        if context.observation.elements.contains(where: { $0.value == expectedText }) {
            sawVerifiedText = true
            return .done(summary: "The fresh Accessibility observation contains the requested text.")
        }
        guard let field = context.observation.elements.first(where: {
            $0.actions.contains(.setText) && ["AXTextArea", "AXTextField"].contains($0.role)
        }) else {
            let observed = context.observation.elements.map { "\($0.role):\($0.actions)" }.joined(separator: ", ")
            return .blocked(explanation: "The fixture did not expose a writable semantic text control. Observed: \(observed)")
        }
        return .action(UIAgentAction(observationID: context.observation.id, kind: .setText,
            handle: field.id, text: expectedText, reason: "Enter the requested disposable text."))
    }
}
