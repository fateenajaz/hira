import Foundation
import XCTest
@testable import Hira

@MainActor
final class AgentExecutionLoopTests: XCTestCase {
    private var store: RuntimeStore!
    private var logger: ActivityLogger!

    override func setUp() async throws {
        store = try RuntimeStore(inMemory: true)
        logger = ActivityLogger(store: store)
    }

    func testAgentObservationIsContextBoundedAndPrioritizesWritableFocusedControl() {
        var elements = (0..<149).map { index in
            UIObservedElement(id: "button-\(index)", role: "AXButton", subrole: nil,
                title: String(repeating: "button", count: 40), elementDescription: nil,
                value: String(repeating: "value", count: 50), enabled: true, focused: false,
                actions: [.press], depth: 2)
        }
        elements.append(UIObservedElement(id: "important-writable", role: "AXTextArea", subrole: nil,
            title: "Document", elementDescription: nil, value: "", enabled: true, focused: true,
            actions: [.setText, .focus], depth: 1))
        let observation = UIObservation(id: UUID(), taskID: UUID(), targetApplication: "TextEdit",
            bundleIdentifier: "com.apple.TextEdit", processIdentifier: 1, windowTitle: "Untitled",
            focusedElementSummary: nil, elements: elements, truncated: true, timestamp: Date())

        let description = observation.agentDescription()
        XCTAssertLessThanOrEqual(description.count, ModelContextLimits.uiObservationCharacters)
        XCTAssertTrue(description.contains("handle=important-writable"))
    }

    func testInitialObservationPrecedesDecisionAndEveryActionGetsFreshVerification() async {
        let bridge = FakeUIControlBridge(changesAfterAction: true)
        let provider = FakeUIDecisionProvider { context, call in
            if call == 1 {
                return .action(UIAgentAction(observationID: context.observation.id, kind: .press,
                    handle: context.observation.elements[0].id, text: nil, reason: "Open Settings"))
            }
            return .done(summary: "Settings is visible.")
        }
        let loop = makeLoop(bridge, provider)
        let task = Task { await loop.start(request: "Open Settings", target: app()) }
        await approveTask(loop)
        let result = await task.value
        XCTAssertEqual(result.status, .completed)
        XCTAssertEqual(result.actionCount, 1)
        XCTAssertEqual(bridge.observationCount, 2)
        XCTAssertEqual(bridge.performed.count, 1)
        XCTAssertEqual(provider.contexts.count, 2)
        XCTAssertNotEqual(provider.contexts[0].observation.id, provider.contexts[1].observation.id)
    }

    func testTaskApprovalCancellationReadsNoAccessibilityData() async {
        let bridge = FakeUIControlBridge(changesAfterAction: true)
        let provider = FakeUIDecisionProvider { _, _ in .done(summary: "unused") }
        let loop = makeLoop(bridge, provider)
        let task = Task { await loop.start(request: "Open Settings", target: app()) }
        for _ in 0..<500 where loop.pendingTaskApproval == nil { await Task.yield() }
        let approval = try! XCTUnwrap(loop.pendingTaskApproval)
        loop.resolveTaskApproval(id: approval.id, approved: false)
        let result = await task.value
        XCTAssertEqual(result.status, .cancelled)
        XCTAssertEqual(bridge.observationCount, 0)
        XCTAssertTrue(provider.contexts.isEmpty)
    }

    func testStaleObservationAndFabricatedHandleAreRejected() async {
        let bridge = FakeUIControlBridge(changesAfterAction: true)
        let stale = FakeUIDecisionProvider { context, _ in
            .action(UIAgentAction(observationID: UUID(), kind: .press,
                handle: context.observation.elements[0].id, text: nil, reason: "stale"))
        }
        var loop = makeLoop(bridge, stale)
        var task = Task { await loop.start(request: "Open", target: app()) }
        await approveTask(loop)
        var result = await task.value
        XCTAssertEqual(result.status, .blocked)
        XCTAssertEqual(bridge.performed.count, 0)

        let fabricated = FakeUIDecisionProvider { context, _ in
            .action(UIAgentAction(observationID: context.observation.id, kind: .press,
                handle: "ax-fabricated", text: nil, reason: "invented"))
        }
        loop = makeLoop(bridge, fabricated)
        task = Task { await loop.start(request: "Open", target: app()) }
        await approveTask(loop)
        result = await task.value
        XCTAssertEqual(result.status, .failed)
        XCTAssertEqual(bridge.performed.count, 0)
    }

    func testStepLimitStopsAfterExactBound() async {
        let bridge = FakeUIControlBridge(changesAfterAction: true)
        let provider = FakeUIDecisionProvider { context, _ in
            .action(UIAgentAction(observationID: context.observation.id, kind: .press,
                handle: context.observation.elements[0].id, text: nil, reason: "Continue"))
        }
        let loop = makeLoop(bridge, provider, maximumSteps: 2)
        let task = Task { await loop.start(request: "Never complete", target: app()) }
        await approveTask(loop)
        let result = await task.value
        XCTAssertEqual(result.status, .stepLimitReached)
        XCTAssertEqual(result.actionCount, 2)
        XCTAssertEqual(bridge.performed.count, 2)
        XCTAssertEqual(bridge.observationCount, 3)
    }

    func testRepeatedUnchangedActionBlocksDeterministically() async {
        let bridge = FakeUIControlBridge(changesAfterAction: false)
        let provider = FakeUIDecisionProvider { context, _ in
            .action(UIAgentAction(observationID: context.observation.id, kind: .press,
                handle: context.observation.elements[0].id, text: nil, reason: "Try again"))
        }
        let loop = makeLoop(bridge, provider)
        let task = Task { await loop.start(request: "Do something unavailable", target: app()) }
        await approveTask(loop)
        let result = await task.value
        XCTAssertEqual(result.status, .blocked)
        XCTAssertEqual(result.actionCount, UIAgentLimits.repeatedUnchangedActionLimit)
        XCTAssertTrue(result.summary.contains("repeatedly"))
    }

    func testChangedObservationResetsRepeatDetection() async {
        let bridge = FakeUIControlBridge(changesAfterAction: false,
                                         changePattern: [false, false, true, false, false])
        let provider = FakeUIDecisionProvider { context, call in
            if call > 5 { return .done(summary: "Finished after a meaningful change") }
            return .action(UIAgentAction(observationID: context.observation.id, kind: .press,
                handle: context.observation.elements[0].id, text: nil, reason: "Continue"))
        }
        let loop = makeLoop(bridge, provider)
        let task = Task { await loop.start(request: "Navigate", target: app()) }
        await approveTask(loop)
        let result = await task.value
        XCTAssertEqual(result.status, .completed)
        XCTAssertEqual(result.actionCount, 5)
    }

    func testTargetQuitDuringVerificationStopsTask() async {
        let bridge = FakeUIControlBridge(changesAfterAction: true, failObservationAt: 2)
        let provider = FakeUIDecisionProvider { context, _ in
            .action(UIAgentAction(observationID: context.observation.id, kind: .press,
                handle: context.observation.elements[0].id, text: nil, reason: "Navigate"))
        }
        let loop = makeLoop(bridge, provider)
        let task = Task { await loop.start(request: "Navigate", target: app()) }
        await approveTask(loop)
        let result = await task.value
        XCTAssertEqual(result.status, .failed)
        XCTAssertEqual(result.actionCount, 1)
        XCTAssertEqual(bridge.performed.count, 1)
        XCTAssertEqual(bridge.endedSessions.count, 1)
    }

    func testLockedTargetDoesNotDependOnFrontmostApplication() async {
        let bridge = FakeUIControlBridge(changesAfterAction: true)
        let provider = FakeUIDecisionProvider { _, _ in .done(summary: "Observed target") }
        let loop = makeLoop(bridge, provider)
        let target = ApplicationItem(displayName: "TextEdit", bundleIdentifier: "com.apple.TextEdit",
            isRunning: true, isFrontmost: false, processIdentifier: 123)
        let task = Task { await loop.start(request: "Inspect TextEdit", target: target) }
        await approveTask(loop)
        let result = await task.value
        XCTAssertEqual(result.status, .completed)
        XCTAssertEqual(bridge.observedApplications, [target])
    }

    func testHighRiskActionWaitsForAllowOnceAndDenialStops() async {
        let bridge = FakeUIControlBridge(title: "Send", changesAfterAction: true)
        let provider = FakeUIDecisionProvider { context, call in
            call == 1
                ? .action(UIAgentAction(observationID: context.observation.id, kind: .press,
                    handle: context.observation.elements[0].id, text: nil, reason: "Send message"))
                : .done(summary: "Sent")
        }
        let loop = makeLoop(bridge, provider)
        let task = Task { await loop.start(request: "Send", target: app()) }
        await approveTask(loop)
        let approval = await waitForActionApproval(loop)
        XCTAssertEqual(bridge.performed.count, 0)
        loop.resolveActionApproval(id: approval.id, approved: true)
        let result = await task.value
        XCTAssertEqual(result.status, .completed)
        XCTAssertTrue(result.hadExternalEffectRisk)
        XCTAssertEqual(bridge.performed.count, 1)

        let secondBridge = FakeUIControlBridge(title: "Delete", changesAfterAction: true)
        let deniedProvider = FakeUIDecisionProvider { context, _ in
            .action(UIAgentAction(observationID: context.observation.id, kind: .press,
                handle: context.observation.elements[0].id, text: nil, reason: "Delete item"))
        }
        let second = makeLoop(secondBridge, deniedProvider)
        let denied = Task { await second.start(request: "Delete", target: app()) }
        await approveTask(second)
        let deniedApproval = await waitForActionApproval(second)
        second.resolveActionApproval(id: deniedApproval.id, approved: false)
        let deniedResult = await denied.value
        XCTAssertEqual(deniedResult.status, .cancelled)
        XCTAssertEqual(secondBridge.performed.count, 0)
    }

    func testCancellationDuringModelCallPreventsActionsAndEndsSession() async {
        let bridge = FakeUIControlBridge(changesAfterAction: true)
        let provider = FakeUIDecisionProvider { _, _ in
            try await Task.sleep(for: .seconds(10))
            return .done(summary: "late")
        }
        let loop = makeLoop(bridge, provider)
        let task = Task { await loop.start(request: "Wait", target: app()) }
        await approveTask(loop)
        for _ in 0..<300 where provider.contexts.isEmpty { await Task.yield() }
        loop.stop()
        let result = await task.value
        XCTAssertEqual(result.status, .cancelled)
        XCTAssertEqual(bridge.performed.count, 0)
        XCTAssertEqual(bridge.endedSessions.count, 1)
    }

    func testTimeoutCancelsModelCallWithoutPolling() async {
        let bridge = FakeUIControlBridge(changesAfterAction: true)
        let provider = FakeUIDecisionProvider { _, _ in
            try await Task.sleep(for: .seconds(10))
            return .done(summary: "late")
        }
        let loop = makeLoop(bridge, provider, timeout: 0.02)
        let task = Task { await loop.start(request: "Wait", target: app()) }
        await approveTask(loop)
        let result = await task.value
        XCTAssertEqual(result.status, .failed)
        XCTAssertTrue(result.summary.contains("deadline"))
        XCTAssertEqual(bridge.performed.count, 0)
    }

    func testTextHistoryStoresLengthSummaryNotEnteredText() async throws {
        let bridge = FakeUIControlBridge(role: "AXTextArea", title: "Document",
                                         action: .setText, changesAfterAction: true)
        let provider = FakeUIDecisionProvider { context, call in
            call == 1
                ? .action(UIAgentAction(observationID: context.observation.id, kind: .setText,
                    handle: context.observation.elements[0].id, text: "private note", reason: "Enter note"))
                : .done(summary: "Note entered")
        }
        let loop = makeLoop(bridge, provider)
        let task = Task { await loop.start(request: "Write 'private note' into the document", target: app()) }
        await approveTask(loop)
        let result = await task.value
        XCTAssertEqual(result.status, .completed)
        let records = try store.load(UITaskHistoryRecord.self, category: "ui-task")
        let data = try JSONEncoder().encode(records)
        let encoded = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(encoded.contains("private note"))
        XCTAssertTrue(encoded.contains("12 characters"))
    }

    func testExactTextGoalRejectsUngroundedCompletionUntilFreshValueMatches() async {
        let bridge = FakeUIControlBridge(role: "AXTextArea", title: "Document",
                                         action: .setText, changesAfterAction: true)
        let expected = "grounded text"
        let provider = FakeUIDecisionProvider { context, call in
            if call == 1 { return .done(summary: "Premature completion") }
            if call == 2 {
                return .action(UIAgentAction(observationID: context.observation.id, kind: .setText,
                    handle: context.observation.elements[0].id, text: expected, reason: "Enter exact text"))
            }
            return .done(summary: "The fresh observation contains the exact requested text.")
        }
        let loop = makeLoop(bridge, provider)
        let task = Task { await loop.start(request: "Write '\(expected)' into the document", target: app()) }
        await approveTask(loop)
        let result = await task.value
        XCTAssertEqual(result.status, .completed)
        XCTAssertEqual(result.actionCount, 1)
        XCTAssertEqual(provider.contexts.count, 3)
        XCTAssertEqual(provider.contexts.last?.observation.elements.first?.value, expected)
    }

    func testSystemSecurityAndUnknownControlsAreConservative() {
        let security = descriptor(role: "AXButton", title: "Allow Accessibility",
            bundle: "com.apple.systempreferences", kind: .press)
        guard case .blocked = UIActionPolicy.classify(security) else { return XCTFail("Expected block") }
        let unknown = descriptor(role: "AXUnknown", title: "Mystery", bundle: "com.example.App", kind: .press)
        guard case .confirmation = UIActionPolicy.classify(unknown) else { return XCTFail("Expected confirmation") }
        let ordinary = descriptor(role: "AXButton", title: "Settings", bundle: "com.example.App", kind: .press)
        XCTAssertEqual(UIActionPolicy.classify(ordinary), .ordinary)
    }

    func testSemanticTaskNeverCapturesWhenAccessibilityIsSufficient() async {
        let bridge = FakeUIControlBridge(changesAfterAction: true, visualReady: true)
        let provider = FakeUIDecisionProvider { _, _ in .done(summary: "AX was sufficient") }
        let loop = makeLoop(bridge, provider)
        let task = Task { await loop.start(request: "Inspect settings", target: app()) }
        await approveTask(loop)
        let result = await task.value
        XCTAssertEqual(result.status, .completed)
        XCTAssertEqual(bridge.visualCaptureCount, 0)
        XCTAssertEqual(bridge.visualClickCount, 0)
    }

    func testLiveDescriptionOfSyntheticSettingsWindow() async throws {
        guard ProcessInfo.processInfo.environment["HIRA_TEST_MODEL_RECOVERY"] == "1" else {
            throw XCTSkip("Opt in to on-device inference")
        }
        let image = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Docs/Images/hira-settings.png")
        let semantic = try await FakeUIControlBridge(changesAfterAction: false)
            .observe(application: app(), sessionID: UUID())
        let ocr = try await LocalVisionTextAdapter().recognizeText(in: image)
        let visual = VisualObservation(id: UUID(), taskID: semantic.taskID, axObservationID: semantic.id,
            targetApplication: "Fixture", bundleIdentifier: "com.example.fixture", processIdentifier: 1,
            windowID: 1, windowTitle: nil, pixelWidth: 900, pixelHeight: 600, imageURL: image,
            ocrItems: ocr.items, ocrTruncated: ocr.truncated, timestamp: Date(), expiresAt: Date().addingTimeInterval(60))
        let decision = try await FoundationVisualDecisionProvider().decision(goal: "Describe this window",
            observation: HybridUIObservation(semantic: semantic, visual: visual), previousStepResult: nil)
        guard case .done(let description) = decision else { return XCTFail("Expected an image description") }
        XCTAssertTrue(description.localizedCaseInsensitiveContains("settings"), description)
    }

    func testLiveLargePriorResultUsesCurrentObservation() async throws {
        guard ProcessInfo.processInfo.environment["HIRA_TEST_MODEL_RECOVERY"] == "1" else {
            throw XCTSkip("Opt in to on-device inference")
        }
        let bridge = FakeUIControlBridge(changesAfterAction: false)
        let observation = try await bridge.observe(application: app(), sessionID: UUID())
        let context = UIAgentStepContext(userGoal: "Press Settings", targetApplication: "Disposable",
            observation: observation, previousStepResult: "The project window is visible. " + String(repeating: "The project was opened successfully. ", count: 4_000),
            stepNumber: 2, maximumSteps: 12)
        let decision = try await FoundationUIAgentDecisionProvider().decision(for: context)
        guard case .action(let action) = decision else { return XCTFail("Expected a current control") }
        XCTAssertEqual(action.observationID, observation.id)
        XCTAssertEqual(action.handle, observation.elements[0].id)
        XCTAssertTrue(bridge.performed.isEmpty)
    }

    func testVerifiedProgressRenewsDeadlineWithoutReplayingSteps() async {
        let bridge = FakeUIControlBridge(changesAfterAction: true)
        let provider = FakeUIDecisionProvider { context, call in
            try await Task.sleep(for: .milliseconds(120))
            guard call < 5 else { return .done(summary: "Finished") }
            return .action(UIAgentAction(observationID: context.observation.id, kind: .press,
                handle: context.observation.elements[0].id, text: nil, reason: "Advance"))
        }
        let loop = makeLoop(bridge, provider, timeout: 0.4)
        let result = await loop.start(request: "Advance four times", target: app(), taskScopeApproved: true)
        XCTAssertEqual(result.status, .completed)
        XCTAssertEqual(bridge.performed.count, 4)
    }

    func testScreenDescriptionUsesOneCaptureAndPerformsNoActions() async {
        let goal = "What’s on my screen?"
        let environment = QuickIntentDetector.Environment(frontmostName: { "Disposable" })
        XCTAssertEqual(QuickIntentDetector.detect(goal, environment: environment)?.action.applicationName, "Disposable")
        XCTAssertEqual(QuickIntentDetector.detect("In this window, click Settings", environment: environment)?.action.goal,
                       "click Settings")
        let bridge = FakeUIControlBridge(changesAfterAction: false, visualReady: true)
        let semantic = FakeUIDecisionProvider { _, _ in XCTFail("Expected direct visual inspection"); return .blocked(explanation: "") }
        let visual = FakeMultimodalDecisionProvider { _ in .done("A window showing the project list.") }
        let loop = makeLoop(bridge, semantic, visual: visual)
        let result = await loop.start(request: goal, target: app(), taskScopeApproved: true)
        XCTAssertEqual(result.summary, "A window showing the project list.")
        XCTAssertEqual(result.actionCount, 0)
        XCTAssertEqual(bridge.visualCaptureCount, 1)
        XCTAssertEqual(bridge.visualDiscardCount, 1)
    }

    func testVisualFallbackWithoutPermissionNeedsUserAndDoesNotCapture() async {
        let bridge = FakeUIControlBridge(changesAfterAction: true, visualReady: false)
        let provider = FakeUIDecisionProvider { _, _ in .visualFallback(reason: "Canvas has no controls") }
        let loop = makeLoop(bridge, provider)
        let task = Task { await loop.start(request: "Open canvas settings", target: app()) }
        await approveTask(loop)
        let result = await task.value
        XCTAssertEqual(result.status, .needsUserInput)
        XCTAssertEqual(bridge.visualCaptureCount, 0)
    }

    func testVisualFallbackCapturesOnceClicksOnceAndRequiresFreshAXObservation() async {
        let bridge = FakeUIControlBridge(changesAfterAction: true, visualReady: true)
        let semantic = FakeUIDecisionProvider { _, call in
            call == 1 ? .visualFallback(reason: "Unlabelled custom gear") : .done(summary: "Panel is open")
        }
        let visual = FakeMultimodalDecisionProvider { hybrid in
            .visualTarget(VisualTargetProposal(observationID: hybrid.visual.id,
                bounds: NormalizedControlRect(x: 0.2, y: 0.2, width: 0.1, height: 0.1),
                description: "Settings gear", associatedText: nil, confidence: 0.95))
        }
        let loop = makeLoop(bridge, semantic, visual: visual)
        let task = Task { await loop.start(request: "Open settings", target: app()) }
        await approveTask(loop)
        let result = await task.value
        XCTAssertEqual(result.status, .completed)
        XCTAssertEqual(result.actionCount, 1)
        XCTAssertEqual(bridge.visualCaptureCount, 1)
        XCTAssertEqual(bridge.visualClickCount, 1)
        XCTAssertEqual(bridge.observationCount, 2)
        XCTAssertEqual(bridge.visualDiscardCount, 1)
    }

    func testUnknownVisualTargetRequiresAllowOnceAndCancellationSendsZeroClicks() async {
        let bridge = FakeUIControlBridge(changesAfterAction: true, visualReady: true)
        let semantic = FakeUIDecisionProvider { _, _ in .visualFallback(reason: "Custom surface") }
        let visual = FakeMultimodalDecisionProvider { hybrid in
            .visualTarget(VisualTargetProposal(observationID: hybrid.visual.id,
                bounds: NormalizedControlRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2),
                description: "Unknown icon", associatedText: nil, confidence: 0.4))
        }
        let loop = makeLoop(bridge, semantic, visual: visual)
        let task = Task { await loop.start(request: "Use the unknown icon", target: app()) }
        await approveTask(loop)
        let approval = await waitForActionApproval(loop)
        XCTAssertEqual(bridge.visualClickCount, 0)
        loop.resolveActionApproval(id: approval.id, approved: false)
        let result = await task.value
        XCTAssertEqual(result.status, .cancelled)
        XCTAssertEqual(bridge.visualClickCount, 0)
        XCTAssertEqual(bridge.visualDiscardCount, 1)
    }

    func testVisualTargetValidationAndSecurityPolicyAreConservative() {
        XCTAssertFalse(NormalizedControlRect(x: -0.1, y: 0, width: 0.2, height: 0.2).isValid)
        XCTAssertFalse(NormalizedControlRect(x: 0.9, y: 0.9, width: 0.2, height: 0.2).isValid)
        let target = VisualTarget(id: UUID(), taskID: UUID(), observationID: UUID(),
            bundleIdentifier: "com.apple.systempreferences", processIdentifier: 1, windowID: 1,
            bounds: NormalizedControlRect(x: 0.1, y: 0.1, width: 0.1, height: 0.1),
            description: "Allow Screen Recording", associatedText: nil, confidence: 1)
        guard case .blocked = VisualActionPolicy.classify(target, applicationName: "System Settings") else {
            return XCTFail("Security UI must be blocked")
        }
        XCTAssertThrowsError(try VisualObservationFileStore.resolve(relativePath: "VisualObservations/../secret.png"))
        XCTAssertThrowsError(try VisualObservationFileStore.resolve(relativePath: "/tmp/capture.png"))
    }

    private func makeLoop(_ bridge: FakeUIControlBridge, _ provider: FakeUIDecisionProvider,
                          visual: (any MultimodalDecisionProviding)? = nil,
                          maximumSteps: Int = UIAgentLimits.maximumSteps,
                          timeout: TimeInterval = UIAgentLimits.sessionTimeout) -> AgentExecutionLoop {
        if let visual {
            return AgentExecutionLoop(control: bridge, decisions: provider, visualDecisions: visual,
                                      logger: logger, store: store,
                                      maximumSteps: maximumSteps, timeout: timeout)
        }
        return AgentExecutionLoop(control: bridge, decisions: provider, logger: logger, store: store,
                                  maximumSteps: maximumSteps, timeout: timeout)
    }
    private func app() -> ApplicationItem {
        ApplicationItem(displayName: "Disposable", bundleIdentifier: "com.example.Disposable",
                        isRunning: true, isFrontmost: true)
    }
    private func approveTask(_ loop: AgentExecutionLoop) async {
        for _ in 0..<500 where loop.pendingTaskApproval == nil { await Task.yield() }
        let approval = try! XCTUnwrap(loop.pendingTaskApproval)
        loop.resolveTaskApproval(id: approval.id, approved: true)
    }
    private func waitForActionApproval(_ loop: AgentExecutionLoop) async -> UIActionApproval {
        for _ in 0..<500 where loop.pendingActionApproval == nil { await Task.yield() }
        return try! XCTUnwrap(loop.pendingActionApproval)
    }
    private func descriptor(role: String, title: String, bundle: String,
                            kind: UIControlActionDescriptor.Kind) -> UIControlActionDescriptor {
        UIControlActionDescriptor(kind: kind, sessionID: UUID(), observationID: UUID(), handle: "ax-test",
            applicationName: "Test", bundleIdentifier: bundle, role: role, controlTitle: title)
    }
}

@MainActor
private final class FakeUIDecisionProvider: UIAgentDecisionProviding {
    typealias Handler = (UIAgentStepContext, Int) async throws -> UIAgentDecision
    private let handler: Handler
    private(set) var contexts: [UIAgentStepContext] = []
    init(handler: @escaping Handler) { self.handler = handler }
    func decision(for context: UIAgentStepContext) async throws -> UIAgentDecision {
        contexts.append(context)
        return try await handler(context, contexts.count)
    }
}

@MainActor
private final class FakeUIControlBridge: UIControlBridging {
    let role: String
    let title: String
    let supportedAction: ControlElementAction
    let changesAfterAction: Bool
    let changePattern: [Bool]?
    let failObservationAt: Int?
    let visualControlReady: Bool
    private(set) var observationCount = 0
    private(set) var performed: [UIControlActionDescriptor] = []
    private(set) var endedSessions: [UUID] = []
    private(set) var observedApplications: [ApplicationItem] = []
    private(set) var visualCaptureCount = 0
    private(set) var visualClickCount = 0
    private(set) var visualDiscardCount = 0
    private var visualTargets: [UUID: VisualTarget] = [:]
    private var latestObservationID: UUID?
    private var latestHandle: String?
    private var currentSession: UUID?
    private var stateVersion = 0
    private var textValue: String?

    init(role: String = "AXButton", title: String = "Settings", action: ControlElementAction = .press,
         changesAfterAction: Bool, changePattern: [Bool]? = nil, failObservationAt: Int? = nil,
         visualReady: Bool = false) {
        self.role = role
        self.title = title
        supportedAction = action
        self.changesAfterAction = changesAfterAction
        self.changePattern = changePattern
        self.failObservationAt = failObservationAt
        visualControlReady = visualReady
    }

    func observe(application: ApplicationItem, sessionID: UUID) async throws -> UIObservation {
        observationCount += 1
        if observationCount == failObservationAt { throw ControlRuntimeError.targetUnavailable }
        observedApplications.append(application)
        currentSession = sessionID
        let observation = UUID()
        let handle = "ax-\(observationCount)"
        latestObservationID = observation
        latestHandle = handle
        let element = UIObservedElement(id: handle, role: role, subrole: nil, title: title,
            elementDescription: nil, value: textValue ?? "state-\(stateVersion)", enabled: true, focused: false,
            actions: [supportedAction], depth: 1)
        return UIObservation(id: observation, taskID: sessionID, targetApplication: application.displayName,
            bundleIdentifier: application.bundleIdentifier, processIdentifier: application.processIdentifier,
            windowTitle: "Window", focusedElementSummary: nil,
            elements: [element], truncated: false, timestamp: Date())
    }

    func action(handle: String, kind: UIControlActionDescriptor.Kind,
                text: String?) throws -> UIControlActionDescriptor {
        guard handle == latestHandle, let observationID = latestObservationID,
              let sessionID = currentSession else { throw ControlRuntimeError.unknownHandle }
        let expected: ControlElementAction = switch kind { case .press: .press; case .setText: .setText; case .focus: .focus }
        guard expected == supportedAction else { throw ControlRuntimeError.unsupported }
        return UIControlActionDescriptor(kind: kind, sessionID: sessionID, observationID: observationID,
            handle: handle, applicationName: "Disposable", bundleIdentifier: "com.example.Disposable",
            role: role, controlTitle: title, text: text)
    }

    func perform(_ action: UIControlActionDescriptor) async throws {
        guard action.observationID == latestObservationID, action.handle == latestHandle else {
            throw ControlRuntimeError.unknownHandle
        }
        performed.append(action)
        if action.kind == .setText { textValue = action.text }
        let shouldChange = changePattern.flatMap { performed.count <= $0.count ? $0[performed.count - 1] : nil }
            ?? changesAfterAction
        if shouldChange { stateVersion += 1 }
    }

    func captureVisual(application: ApplicationItem, sessionID: UUID,
                       axObservationID: UUID) async throws -> VisualObservation {
        guard visualControlReady else { throw ControlRuntimeError.visualPermissionRequired }
        visualCaptureCount += 1
        return VisualObservation(id: UUID(), taskID: sessionID, axObservationID: axObservationID,
            targetApplication: application.displayName, bundleIdentifier: application.bundleIdentifier,
            processIdentifier: application.processIdentifier ?? 123, windowID: 42, windowTitle: "Disposable",
            pixelWidth: 800, pixelHeight: 600,
            imageURL: FileManager.default.temporaryDirectory.appendingPathComponent("fake-visual.png"),
            ocrItems: [], ocrTruncated: false, timestamp: Date(), expiresAt: Date().addingTimeInterval(15))
    }

    func registerVisualTarget(_ proposal: VisualTargetProposal,
                              observation: VisualObservation) throws -> VisualTarget {
        guard proposal.observationID == observation.id, proposal.bounds.isValid else {
            throw ControlRuntimeError.staleVisualObservation
        }
        let target = VisualTarget(id: UUID(), taskID: observation.taskID, observationID: observation.id,
            bundleIdentifier: observation.bundleIdentifier, processIdentifier: observation.processIdentifier,
            windowID: observation.windowID, bounds: proposal.bounds, description: proposal.description,
            associatedText: proposal.associatedText, confidence: proposal.confidence)
        visualTargets[target.id] = target
        return target
    }

    func performVisualClick(targetID: UUID) async throws {
        guard visualTargets.removeValue(forKey: targetID) != nil else {
            throw ControlRuntimeError.staleVisualObservation
        }
        visualClickCount += 1
        stateVersion += 1
    }

    func discardVisual(_ observation: VisualObservation) async {
        visualDiscardCount += 1
        visualTargets = visualTargets.filter { $0.value.observationID != observation.id }
    }

    func endSession(id: UUID) async {
        endedSessions.append(id)
        latestHandle = nil
        latestObservationID = nil
    }
}

@MainActor
private final class FakeMultimodalDecisionProvider: MultimodalDecisionProviding {
    private let handler: (HybridUIObservation) -> HybridAgentDecision
    init(handler: @escaping (HybridUIObservation) -> HybridAgentDecision) { self.handler = handler }
    func decision(goal: String, observation: HybridUIObservation,
                  previousStepResult: String?) async throws -> HybridAgentDecision { handler(observation) }
}
