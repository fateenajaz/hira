import Foundation
import XCTest
@testable import Hira

@MainActor
final class AutomationRuntimeTests: XCTestCase {
    private var root: URL!
    private var store: RuntimeStore!
    private var apps: FakeApplicationService!
    private var shortcuts: FakeShortcutsService!
    private var automation: AutomationRuntime!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = try RuntimeStore(inMemory: true)
        apps = FakeApplicationService()
        shortcuts = FakeShortcutsService()
        automation = AutomationRuntime(applications: apps, shortcuts: shortcuts, store: store, logger: ActivityLogger(store: store))
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    func testDiscoveryReturnsOpaqueHandlesWithoutBundlePathsOrPIDs() {
        apps.running = [app("TextEdit", "com.apple.TextEdit", running: true, frontmost: true)]
        let output = automation.refreshRunningApplications()
        XCTAssertTrue(output.contains("handle=app-"))
        XCTAssertTrue(output.contains("name=TextEdit"))
        XCTAssertFalse(output.contains("com.apple.TextEdit"))
        XCTAssertFalse(output.lowercased().contains("pid"))
        XCTAssertFalse(output.contains("/Applications"))
        XCTAssertTrue(automation.getFrontmostApplication().contains("frontmost=true"))
    }

    func testResolutionRequiresExactUnambiguousOSValidatedMatch() {
        apps.running = [app("Notes", "com.example.one", running: true), app("Notes", "com.example.two", running: true)]
        XCTAssertTrue(automation.resolveApplication(name: "Notes", bundleIdentifier: nil).contains("Multiple"))
        XCTAssertTrue(automation.resolveApplication(name: "Made Up", bundleIdentifier: "com.fake.MadeUp").contains("failed"))
        apps.installed["com.example.notes"] = app("Notes", "com.example.notes")
        let output = automation.resolveApplication(name: "Notes", bundleIdentifier: "com.example.notes")
        XCTAssertTrue(output.contains("handle=app-"))
        XCTAssertFalse(output.contains("com.example.notes"))

        apps.installedByName["Preview"] = app("Preview", "com.apple.Preview")
        XCTAssertTrue(automation.resolveApplication(name: "Preview", bundleIdentifier: nil).contains("handle=app-"))
    }

    func testExpiredAndFabricatedApplicationHandlesAreRejected() throws {
        XCTAssertThrowsError(try automation.application(for: "app-fabricated"))
        automation = AutomationRuntime(applications: apps, shortcuts: shortcuts, store: store,
                                       logger: ActivityLogger(), handleLifetime: -1)
        apps.running = [app("Notes", "com.example.notes", running: true)]
        let handle = parseHandle(automation.refreshRunningApplications())
        XCTAssertThrowsError(try automation.application(for: handle))
    }

    func testURLValidationRejectsUnsafeSchemesCredentialsAndControls() throws {
        XCTAssertThrowsError(try automation.safeWebAddress("file:///tmp/secret"))
        XCTAssertThrowsError(try automation.safeWebAddress("javascript:alert(1)"))
        XCTAssertThrowsError(try automation.safeWebAddress("https://user:pass@example.com"))
        XCTAssertThrowsError(try automation.safeWebAddress("https://example.com/\nnext"))
        let safe = try automation.safeWebAddress("https://example.com/path?token=secret#private")
        XCTAssertEqual(safe.reviewAddress, "https://example.com/path?token=secret#private")
        XCTAssertEqual(safe.displayAddress, "https://example.com/path")
        XCTAssertEqual(try automation.safeWebAddress("http://example.com").reviewAddress, "http://example.com")
        let encoded = String(data: try JSONEncoder().encode(safe), encoding: .utf8)!
        XCTAssertFalse(encoded.contains("secret"))
        XCTAssertFalse(encoded.contains("private"))
    }

    func testShortcutRegistryPersistsAndEnforcesInputPolicy() throws {
        try automation.registerShortcut(name: "Daily Brief", acceptsTextInput: false)
        let item = try XCTUnwrap(automation.registeredShortcuts.first)
        XCTAssertThrowsError(try automation.shortcut(for: item.id, textInput: "private"))
        XCTAssertThrowsError(try automation.shortcut(for: "shortcut-fabricated", textInput: nil))
        XCTAssertThrowsError(try automation.registerShortcut(name: "Daily\nBrief", acceptsTextInput: false))
        try automation.registerShortcut(name: "Text Shortcut", acceptsTextInput: true)
        let textShortcut = try XCTUnwrap(automation.registeredShortcuts.first(where: { $0.name == "Text Shortcut" }))
        XCTAssertThrowsError(try automation.shortcut(for: textShortcut.id, textInput: String(repeating: "x", count: 1_001)))

        let restored = AutomationRuntime(applications: apps, shortcuts: shortcuts, store: store, logger: ActivityLogger())
        XCTAssertEqual(Set(restored.registeredShortcuts.map(\.name)), Set(["Daily Brief", "Text Shortcut"]))
        try restored.removeShortcut(id: item.id)
        XCTAssertEqual(restored.registeredShortcuts.map(\.name), ["Text Shortcut"])
    }

    func testShortcutOfficialURLIsEncodedAndOnlyDispatchIsClaimed() async throws {
        let capture = FakeApplicationService()
        let service = ShortcutsService(applications: capture)
        try await service.dispatch(name: "Review & Send", textInput: "hello + world")
        let components = try XCTUnwrap(URLComponents(url: try XCTUnwrap(capture.openedWebURL), resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.scheme, "shortcuts")
        XCTAssertEqual(components.host, "run-shortcut")
        XCTAssertEqual(components.queryItems?.first(where: { $0.name == "name" })?.value, "Review & Send")
        XCTAssertEqual(components.queryItems?.first(where: { $0.name == "input" })?.value, "text")
        XCTAssertEqual(components.queryItems?.first(where: { $0.name == "text" })?.value, "hello + world")
    }

    func testLaunchWaitsForApprovalAndIsNonReversible() async throws {
        apps.running = [app("Notes", "com.example.notes", running: true)]
        let handle = parseHandle(automation.refreshRunningApplications())
        let runtime = makeProductivityRuntime()
        let task = Task { await runtime.propose(title: "Launch", summary: "Open Notes",
                                                mutations: [.launchApplication(handle: handle)]) }
        let plan = await waitForPlan(runtime)
        XCTAssertTrue(apps.launched.isEmpty)
        XCTAssertTrue(plan.containsNonReversibleActions)
        runtime.resolvePlan(id: plan.id, approved: true)
        let response = await task.value
        XCTAssertEqual(apps.launched, ["com.example.notes"])
        XCTAssertFalse(try XCTUnwrap(runtime.groups.first).canUndo)
        XCTAssertTrue(response.contains("dispatched"))
    }

    func testRejectedAutomationDoesNothing() async {
        apps.running = [app("Notes", "com.example.notes", running: true)]
        let handle = parseHandle(automation.refreshRunningApplications())
        let runtime = makeProductivityRuntime()
        let task = Task { await runtime.propose(title: "Activate", summary: "Bring forward",
                                                mutations: [.activateApplication(handle: handle)]) }
        let plan = await waitForPlan(runtime)
        runtime.resolvePlan(id: plan.id, approved: false)
        _ = await task.value
        XCTAssertTrue(apps.activated.isEmpty)
    }

    func testNonReversibleEffectIsMarkedUnavailableWhenLaterActionFails() async {
        apps.running = [app("Notes", "com.example.notes", running: true)]
        apps.failWebOpen = true
        let handle = parseHandle(automation.refreshRunningApplications())
        let runtime = makeProductivityRuntime()
        let task = Task { await runtime.propose(title: "Partial", summary: "Launch then URL",
            mutations: [.launchApplication(handle: handle), .openURL("https://example.com")]) }
        let plan = await waitForPlan(runtime)
        runtime.resolvePlan(id: plan.id, approved: true)
        _ = await task.value
        XCTAssertEqual(runtime.groups.first?.status, .partiallyRolledBack)
        XCTAssertEqual(runtime.groups.first?.actions.first?.rollback, .unavailable)
        XCTAssertTrue(runtime.groups.first?.message.contains("cannot be undone") == true)
    }

    func testExactURLIsReviewedAndDispatchedButHistoryIsRedacted() async throws {
        let runtime = makeProductivityRuntime()
        let exact = "https://example.com/path?token=secret#section"
        let task = Task { await runtime.propose(title: "Website", summary: exact, mutations: [.openURL(exact)]) }
        let plan = await waitForPlan(runtime)
        XCTAssertTrue(plan.actions.first?.summary.contains("token=secret") == true)
        runtime.resolvePlan(id: plan.id, approved: true)
        _ = await task.value
        XCTAssertEqual(apps.openedWebURL?.absoluteString, exact)
        let group = try XCTUnwrap(runtime.groups.first)
        XCTAssertFalse(group.plan.summary.contains("secret"))
        XCTAssertFalse(group.actions.first?.planned.summary.contains("secret") == true)
        let encoded = String(data: try JSONEncoder().encode(group), encoding: .utf8)!
        XCTAssertFalse(encoded.contains("secret"))
        let transaction = try XCTUnwrap(runtime.transactions.first)
        XCTAssertFalse(transaction.message.contains("secret"))
        XCTAssertFalse(String(data: try JSONEncoder().encode(transaction), encoding: .utf8)!.contains("secret"))
    }

    func testCreatedFolderCanBeOpenedInSamePlanAndTargetIsRevalidated() async throws {
        let runtime = makeProductivityRuntime()
        let task = Task { await runtime.propose(title: "Folder", summary: "Create and open",
            mutations: [.createFolder(path: "Project"), .openResource(path: "Project", applicationHandle: nil)]) }
        let plan = await waitForPlan(runtime)
        XCTAssertEqual(plan.validation, .valid)
        runtime.resolvePlan(id: plan.id, approved: true)
        _ = await task.value
        XCTAssertEqual(apps.openedResources.first?.lastPathComponent, "Project")

        runtime.beginRequest()
        try Data().write(to: root.appendingPathComponent("safe.txt"))
        let changed = Task { await runtime.propose(title: "Open", summary: "Revalidate",
            mutations: [.openResource(path: "safe.txt", applicationHandle: nil)]) }
        let changedPlan = await waitForPlan(runtime)
        try FileManager.default.removeItem(at: root.appendingPathComponent("safe.txt"))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("safe.txt"),
                                                  withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))
        runtime.resolvePlan(id: changedPlan.id, approved: true)
        _ = await changed.value
        XCTAssertEqual(apps.openedResources.count, 1)

        runtime.beginRequest()
        let outside = Task { await runtime.propose(title: "Outside", summary: "Reject",
            mutations: [.openResource(path: "../etc/passwd", applicationHandle: nil)]) }
        let invalidPlan = await waitForPlan(runtime)
        XCTAssertEqual(invalidPlan.validation, .invalid)
        runtime.resolvePlan(id: invalidPlan.id, approved: false)
        _ = await outside.value

        runtime.beginRequest()
        let fabricated = Task { await runtime.propose(title: "Unknown app", summary: "Reject",
            mutations: [.openResource(path: "Project", applicationHandle: "app-fabricated")]) }
        let fabricatedPlan = await waitForPlan(runtime)
        XCTAssertEqual(fabricatedPlan.validation, .invalid)
        runtime.resolvePlan(id: fabricatedPlan.id, approved: false)
        _ = await fabricated.value
    }

    func testShortcutHistoryNeverPersistsInputAndStatusIsDispatched() async throws {
        try automation.registerShortcut(name: "Echo", acceptsTextInput: true)
        let handle = try XCTUnwrap(automation.registeredShortcuts.first?.id)
        let runtime = makeProductivityRuntime()
        let task = Task { await runtime.propose(title: "Shortcut", summary: "Dispatch",
            mutations: [.runShortcut(handle: handle, textInput: "top secret value")]) }
        let plan = await waitForPlan(runtime)
        XCTAssertTrue(shortcuts.calls.isEmpty)
        runtime.resolvePlan(id: plan.id, approved: true)
        let response = await task.value
        XCTAssertTrue(response.contains("dispatched"))
        XCTAssertEqual(runtime.transactions.first?.status, .dispatched)
        XCTAssertEqual(shortcuts.calls.first?.0, "Echo")
        let encoded = String(data: try JSONEncoder().encode(try XCTUnwrap(runtime.transactions.first)), encoding: .utf8)!
        XCTAssertFalse(encoded.contains("top secret value"))
    }

    private func makeProductivityRuntime() -> ProductivityRuntime {
        let folders = AutomationTestFolders(root: root)
        return ProductivityRuntime(folders: folders, files: TransactionManager(store: store), store: store,
                                   logger: ActivityLogger(store: store), automation: automation)
    }
    private func waitForPlan(_ runtime: ProductivityRuntime) async -> ProductivityPlan {
        for _ in 0..<300 where runtime.pendingPlan == nil { await Task.yield() }
        return try! XCTUnwrap(runtime.pendingPlan)
    }
    private func parseHandle(_ output: String) -> String {
        String(output.split(separator: "|")[0].split(separator: "=").last!)
    }
    private func app(_ name: String, _ bundle: String, running: Bool = false, frontmost: Bool = false) -> ApplicationItem {
        ApplicationItem(displayName: name, bundleIdentifier: bundle, isRunning: running, isFrontmost: frontmost)
    }
}

@MainActor
private final class FakeApplicationService: ApplicationServicing {
    var running: [ApplicationItem] = []
    var installed: [String: ApplicationItem] = [:]
    var installedByName: [String: ApplicationItem] = [:]
    var launched: [String] = []
    var activated: [String] = []
    var openedResources: [URL] = []
    var openedWebURL: URL?
    var failWebOpen = false
    func runningApplications() -> [ApplicationItem] { running }
    func frontmostApplication() -> ApplicationItem? { running.first(where: \.isFrontmost) }
    func installedApplication(bundleIdentifier: String) -> ApplicationItem? { installed[bundleIdentifier] }
    func installedApplication(named name: String) -> ApplicationItem? { installedByName[name] }
    func launch(bundleIdentifier: String) async throws { launched.append(bundleIdentifier) }
    func activate(bundleIdentifier: String) throws {
        guard running.contains(where: { $0.bundleIdentifier == bundleIdentifier }) else { throw AutomationError.applicationNotFound }
        activated.append(bundleIdentifier)
    }
    func open(resource: URL, with bundleIdentifier: String?) async throws { openedResources.append(resource) }
    func openWebURL(_ url: URL) async throws {
        if failWebOpen { throw AutomationError.dispatchFailed }
        openedWebURL = url
    }
}

@MainActor
private final class FakeShortcutsService: ShortcutsServicing {
    var calls: [(String, String?)] = []
    func dispatch(name: String, textInput: String?) async throws { calls.append((name, textInput)) }
}

@MainActor
private final class AutomationTestFolders: FolderPermissionProviding {
    let selectedURL: URL?
    let grant: RuntimePermission
    init(root: URL) { selectedURL = root; grant = RuntimePermission(root: root) }
    func permission() throws -> RuntimePermission { grant }
}
