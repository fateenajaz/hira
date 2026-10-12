import Foundation
import XCTest
@testable import Hira

@MainActor
final class TaskOrchestrationIntegrationTests: XCTestCase {
    func testProductionCompositionFindsNewestMatchingPDFAndOpensItInPreview() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("HiraTaskComposition-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let old = root.appendingPathComponent("wiring-v1.pdf")
        let newest = root.appendingPathComponent("wiring-v2.pdf")
        try Data("old".utf8).write(to: old)
        try Data("new".utf8).write(to: newest)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000)],
                                              ofItemAtPath: old.path)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 2_000)],
                                              ofItemAtPath: newest.path)

        let store = try RuntimeStore(inMemory: true)
        let logger = ActivityLogger(store: store)
        let folders = TaskCompositionFolders(root: root)
        let files = HiraRuntime(folders: folders, logger: logger, store: store)
        let applications = TaskCompositionApplications()
        applications.preview = ApplicationItem(displayName: "Preview", bundleIdentifier: "com.apple.Preview",
            isRunning: false, isFrontmost: false)
        let automation = AutomationRuntime(applications: applications,
            shortcuts: TaskCompositionShortcuts(), store: store, logger: logger)
        let productivity = ProductivityRuntime(folders: folders, files: files.transactions,
            store: store, logger: logger, automation: automation)
        let photos = PhotosRuntime(store: store, logger: logger)
        let uiAgent = AgentExecutionLoop(control: TaskCompositionControl(),
            decisions: TaskCompositionDecisions(), logger: logger, store: store)

        let search = TaskStep(order: 0, domain: .files,
            capabilityIdentifier: CapabilityRegistry.search.id,
            arguments: .fileQuery("wiring PDF"))
        let open = TaskStep(order: 1, domain: .applications,
            capabilityIdentifier: CapabilityRegistry.openResource.id,
            arguments: .openResource(path: "{{latestFile}}", applicationName: "Preview"),
            dependencies: [search.id])
        let plan = TaskPlan(title: "Open newest wiring PDF", userGoal: "Open the newest wiring PDF in Preview",
                            steps: [search, open])
        let planner = TaskCompositionPlanner(plan: plan)
        let composition = TaskOrchestrationComposition(files: files, photos: photos,
            productivity: productivity, automation: automation, uiAgent: uiAgent,
            planner: planner, refiner: planner, store: store)

        composition.orchestrator.start(goal: plan.userGoal)
        let approval = await waitForApproval(composition.orchestrator)
        composition.orchestrator.resolvePlanApproval(id: approval.id, approved: true)
        await waitUntilFinished(composition.orchestrator)

        XCTAssertEqual(composition.orchestrator.activePlan?.status, .completed)
        XCTAssertEqual(applications.openedResources.map(\.lastPathComponent), ["wiring-v2.pdf"])
        XCTAssertEqual(applications.openedBundleIdentifiers, ["com.apple.Preview"])
        XCTAssertEqual(composition.orchestrator.activePlan?.id,
                       composition.orchestrator.memory.rootTaskID)
    }

    private func waitForApproval(_ orchestrator: TaskOrchestrator) async -> TaskApprovalRequest {
        for _ in 0..<5_000 {
            if let approval = orchestrator.pendingApproval { return approval }
            await Task.yield()
        }
        return try! XCTUnwrap(orchestrator.pendingApproval)
    }

    private func waitUntilFinished(_ orchestrator: TaskOrchestrator) async {
        for _ in 0..<10_000 {
            if orchestrator.activePlan?.status.isTerminal == true { return }
            await Task.yield()
        }
        XCTFail("Production task composition did not finish.")
    }
}

@MainActor
private final class TaskCompositionPlanner: TaskPlanning, TaskPlanRefining {
    let planValue: TaskPlan
    init(plan: TaskPlan) { planValue = plan }
    func plan(goal: String) async throws -> TaskPlan { planValue }
    func refine(plan: TaskPlan, memory: TaskMemory, afterStep: TaskStep) async throws -> [TaskStep] {
        XCTFail("A concrete latestFile consumer must not invoke model refinement.")
        return []
    }
}

@MainActor
private final class TaskCompositionFolders: FolderPermissionProviding {
    let selectedURL: URL?
    private let grant: RuntimePermission
    init(root: URL) { selectedURL = root; grant = RuntimePermission(root: root) }
    func permission() throws -> RuntimePermission { grant }
}

@MainActor
private final class TaskCompositionApplications: ApplicationServicing {
    var preview: ApplicationItem?
    var openedResources: [URL] = []
    var openedBundleIdentifiers: [String?] = []
    func runningApplications() -> [ApplicationItem] { [] }
    func frontmostApplication() -> ApplicationItem? { nil }
    func installedApplication(bundleIdentifier: String) -> ApplicationItem? {
        preview?.bundleIdentifier == bundleIdentifier ? preview : nil
    }
    func installedApplication(named name: String) -> ApplicationItem? {
        preview?.displayName.caseInsensitiveCompare(name) == .orderedSame ? preview : nil
    }
    func launch(bundleIdentifier: String) async throws {}
    func activate(bundleIdentifier: String) throws {}
    func open(resource: URL, with bundleIdentifier: String?) async throws {
        openedResources.append(resource)
        openedBundleIdentifiers.append(bundleIdentifier)
    }
    func openWebURL(_ url: URL) async throws {}
}

@MainActor
private final class TaskCompositionShortcuts: ShortcutsServicing {
    func dispatch(name: String, textInput: String?) async throws {}
}

@MainActor
private final class TaskCompositionDecisions: UIAgentDecisionProviding {
    func decision(for context: UIAgentStepContext) async throws -> UIAgentDecision {
        .done(summary: "Unused by this workflow")
    }
}

@MainActor
private final class TaskCompositionControl: UIControlBridging {
    func observe(application: ApplicationItem, sessionID: UUID) async throws -> UIObservation {
        throw ControlRuntimeError.unsupported
    }
    func action(handle: String, kind: UIControlActionDescriptor.Kind,
                text: String?) throws -> UIControlActionDescriptor {
        throw ControlRuntimeError.unsupported
    }
    func perform(_ action: UIControlActionDescriptor) async throws {
        throw ControlRuntimeError.unsupported
    }
    func endSession(id: UUID) async {}
}
