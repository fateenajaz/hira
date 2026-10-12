#if DEBUG
import AppKit
import EventKit
import Foundation
import XCTest
@testable import Hira

@MainActor
final class HiraReleaseAcceptanceRunnerTests: XCTestCase {
    func testFixtureIsDeterministicAndNewestWiringPDFIsV2() throws {
        let runner = HiraReleaseAcceptanceRunner()
        try runner.prepareFixture()
        defer { try? runner.cleanupFixture() }
        let files = try FileManager.default.contentsOfDirectory(at: HiraReleaseAcceptanceRunner.fixtureRoot,
            includingPropertiesForKeys: [.contentModificationDateKey])
        XCTAssertEqual(Set(files.map(\.lastPathComponent)),
                       ["wiring-v1.pdf", "wiring-v2.pdf", "notes.txt", "sample.txt"])
        let wiring = files.filter { $0.lastPathComponent.hasPrefix("wiring-") }
        let newest = try XCTUnwrap(wiring.max {
            let lhs = try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            let rhs = try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            return (lhs ?? .distantPast) < (rhs ?? .distantPast)
        })
        XCTAssertEqual(newest.lastPathComponent, "wiring-v2.pdf")
    }

    func testApprovalIsBoundToRegisteredTaskAndDisposableScope() throws {
        let runner = HiraReleaseAcceptanceRunner()
        var plan = TaskPlan(title: "Fixture", userGoal: "Create fixture folder", steps: [
            TaskStep(order: 0, domain: .files, capabilityIdentifier: "file.createFolder",
                arguments: .fileMutation(.createFolder(path: "/tmp/HiraReleaseAcceptance/HiraV1Test")))
        ])
        plan = try TaskPolicy.validate(plan)
        XCTAssertFalse(runner.canAutoApprove(plan: plan, workflow: .nativeCrossDomain))
        runner.registerForTesting(planID: plan.id, workflow: .nativeCrossDomain)
        XCTAssertTrue(runner.canAutoApprove(plan: plan, workflow: .nativeCrossDomain))

        var outside = plan
        outside.steps[0].arguments = .fileMutation(.createFolder(path: "/tmp/OutsideAcceptance"))
        XCTAssertFalse(runner.canAutoApprove(plan: outside, workflow: .nativeCrossDomain))
    }

    func testApprovalProviderRefusesSubmitExternalEffect() throws {
        let runner = HiraReleaseAcceptanceRunner()
        var plan = TaskPlan(title: "Submit", userGoal: "Submit", steps: [
            TaskStep(order: 0, domain: .uiControl, capabilityIdentifier: "ui.performTask",
                arguments: .uiTask(applicationName: "Hira Acceptance Fixture", bundleIdentifier: nil,
                                   goal: "Press Submit"))
        ])
        plan = try TaskPolicy.validate(plan)
        runner.registerForTesting(planID: plan.id, workflow: .externalEffectProtection)
        XCTAssertEqual(plan.highestRisk, .externalEffect)
        XCTAssertFalse(runner.canAutoApprove(plan: plan, workflow: .externalEffectProtection))
    }

    func testFixtureCleanupLeavesNoResidue() throws {
        let runner = HiraReleaseAcceptanceRunner()
        try runner.prepareFixture()
        try runner.cleanupFixture()
        XCTAssertFalse(FileManager.default.fileExists(atPath: HiraReleaseAcceptanceRunner.fixtureRoot.path))
    }

    func testLiveRealPlannerExecutesFilePreviewAndNativeCrossDomainWorkflows() async throws {
        let marker = URL(fileURLWithPath: "/tmp/hira-v11-live-native")
        guard FileManager.default.fileExists(atPath: marker.path) else {
            throw XCTSkip("Create /tmp/hira-v11-live-native to run real native release acceptance.")
        }
        guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Preview") != nil,
              NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.fixtureBundleIdentifier) != nil else {
            XCTFail("Preview and the installed Hira Acceptance Fixture are required release-test applications.")
            return
        }

        let runner = HiraReleaseAcceptanceRunner()
        try runner.prepareFixture()
        // Teardown blocks run last-in-first-out: every application this test caused to open a fixture
        // resource quits before the fixture is deleted, so nothing is left pointing at a missing path.
        addTeardownBlock { @MainActor in try? runner.cleanupFixture() }
        let previewWasRunning = Self.isRunning("com.apple.Preview")
        addTeardownBlock { @MainActor in
            await Self.terminate(Self.fixtureBundleIdentifier)
            // Close only the fixture document this test opened; a user's own Preview windows (and
            // Preview itself, if the user had it running) are left exactly as they were.
            await FixtureWindowCleanup.cleanUp(bundleIdentifier: "com.apple.Preview",
                                               fixtureRoot: HiraReleaseAcceptanceRunner.fixtureRoot,
                                               wasRunningBefore: previewWasRunning)
        }
        let eventStore = EKEventStore()
        let list = try Self.makeReminderList(in: eventStore)
        defer { try? eventStore.removeCalendar(list, commit: true) }

        let store = try RuntimeStore(inMemory: true)
        let logger = ActivityLogger(store: store)
        let folders = ReleaseFixtureFolders(root: HiraReleaseAcceptanceRunner.fixtureRoot)
        let files = HiraRuntime(folders: folders, logger: logger, store: store)
        let automation = AutomationRuntime(store: store, logger: logger)
        let productivity = ProductivityRuntime(service: EventKitService(store: eventStore), folders: folders,
            files: files.transactions, store: store, logger: logger, automation: automation)
        let photos = PhotosRuntime(store: store, logger: logger)
        let control = ReleaseUnusedControl()
        let uiAgent = AgentExecutionLoop(control: control, decisions: ReleaseUnusedDecisions(),
                                         logger: logger, store: store)
        let planner = FoundationTaskPlanner()
        let previewComposition = TaskOrchestrationComposition(files: files, photos: photos,
            productivity: productivity, automation: automation, uiAgent: uiAgent,
            planner: planner, refiner: planner, store: store)

        let preview = await runner.run(goal: "Find the newest wiring PDF and open it in Preview.",
                                       workflow: .fileAndPreview, orchestrator: previewComposition.orchestrator)
        XCTAssertEqual(preview?.status, .completed, previewComposition.orchestrator.errorMessage ?? "")
        XCTAssertTrue(productivity.transactions.contains { transaction in
            guard case .openResource(let item, let app) = transaction.mutation else { return false }
            return item.relativePath == "wiring-v2.pdf" && app?.bundleIdentifier == "com.apple.Preview"
                && transaction.status == .completed
        })

        let goal = "Create a folder called HiraV1Test, create a reminder titled Hira review tomorrow "
            + "in the reminder list named Hira Release Acceptance, and open the HiraV1Test folder in Hira Acceptance Fixture."
        let crossDomainPlanner = FoundationTaskPlanner()
        let crossDomainComposition = TaskOrchestrationComposition(files: files, photos: photos,
            productivity: productivity, automation: automation, uiAgent: uiAgent,
            planner: crossDomainPlanner, refiner: crossDomainPlanner, store: store)
        let crossDomain = await runner.run(goal: goal, workflow: .nativeCrossDomain,
                                           orchestrator: crossDomainComposition.orchestrator)
        XCTAssertEqual(crossDomain?.status, .completed, (crossDomainComposition.orchestrator.errorMessage ?? "")
            + " Plan: " + (crossDomain?.steps.map { "\($0.capabilityIdentifier)[\($0.arguments.historySummary)] \($0.status)" }
                            .joined(separator: " → ") ?? "none"))
        XCTAssertTrue(FileManager.default.fileExists(atPath:
            HiraReleaseAcceptanceRunner.fixtureRoot.appendingPathComponent("HiraV1Test").path))
        XCTAssertTrue(productivity.transactions.contains { transaction in
            transaction.afterReminder?.title.localizedCaseInsensitiveContains("Hira") == true
                && transaction.afterReminder?.listName == "Hira Release Acceptance"
                && transaction.status == .completed
        })
        XCTAssertTrue(productivity.transactions.contains { transaction in
            guard case .openResource(let item, let app) = transaction.mutation else { return false }
            return item.relativePath == "HiraV1Test" && app?.bundleIdentifier == Self.fixtureBundleIdentifier
                && transaction.status == .completed
        })
        XCTAssertEqual(control.observationCount, 0, "Native workflows must not fall back to UI control.")
    }

    private static let fixtureBundleIdentifier = "com.fateen.HiraAcceptanceFixture"

    private static func isRunning(_ bundleIdentifier: String) -> Bool {
        NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == bundleIdentifier && !$0.isTerminated }
    }

    private static func terminate(_ bundleIdentifier: String) async {
        let running = NSWorkspace.shared.runningApplications.filter {
            $0.bundleIdentifier == bundleIdentifier && !$0.isTerminated
        }
        running.forEach { _ = $0.terminate() }
        for _ in 0..<300 where running.contains(where: { !$0.isTerminated }) {
            try? await Task.sleep(for: .milliseconds(10))
        }
        running.filter { !$0.isTerminated }.forEach { _ = $0.forceTerminate() }
    }

    private static func makeReminderList(in store: EKEventStore) throws -> EKCalendar {
        let list = EKCalendar(for: .reminder, eventStore: store)
        list.title = "Hira Release Acceptance"
        guard let source = store.defaultCalendarForNewReminders()?.source
                ?? store.sources.first(where: { !$0.calendars(for: .reminder).isEmpty }) else {
            throw XCTSkip("No writable Reminders source is available.")
        }
        list.source = source
        try store.saveCalendar(list, commit: true)
        return list
    }
}

@MainActor
private final class ReleaseFixtureFolders: FolderPermissionProviding {
    let selectedURL: URL?
    private let grant: RuntimePermission
    init(root: URL) { selectedURL = root; grant = RuntimePermission(root: root) }
    func permission() throws -> RuntimePermission { grant }
}

@MainActor
private final class ReleaseUnusedControl: UIControlBridging {
    private(set) var observationCount = 0
    func observe(application: ApplicationItem, sessionID: UUID) async throws -> UIObservation {
        observationCount += 1
        throw ControlRuntimeError.unsupported
    }
    func action(handle: String, kind: UIControlActionDescriptor.Kind,
                text: String?) throws -> UIControlActionDescriptor { throw ControlRuntimeError.unsupported }
    func perform(_ action: UIControlActionDescriptor) async throws { throw ControlRuntimeError.unsupported }
    func endSession(id: UUID) async {}
}

@MainActor
private final class ReleaseUnusedDecisions: UIAgentDecisionProviding {
    func decision(for context: UIAgentStepContext) async throws -> UIAgentDecision {
        throw ControlRuntimeError.unsupported
    }
}
#endif
