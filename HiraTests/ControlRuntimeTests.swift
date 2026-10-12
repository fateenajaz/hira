import Foundation
import XCTest
@testable import Hira

@MainActor
final class ControlRuntimeTests: XCTestCase {
    private var localControl: FakeLocalControlRuntime!
    private var control: ControlRuntime!
    private var store: RuntimeStore!
    private var root: URL!

    override func setUp() async throws {
        localControl = FakeLocalControlRuntime()
        store = try RuntimeStore(inMemory: true)
        control = ControlRuntime(localControl: localControl, logger: ActivityLogger(store: store))
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    func testLocalPermissionStatusGrantedAndDenied() async {
        localControl.setAccessibility(true)
        await control.refreshStatus()
        XCTAssertEqual(control.localControlState, .ready)
        XCTAssertTrue(control.accessibilityGranted)
        localControl.setAccessibility(false)
        await control.refreshStatus()
        XCTAssertEqual(control.localControlState, .permissionRequired)
    }

    func testAccessibilityRequestUsesInProcessPermissionBoundary() {
        localControl.accessibility = false
        control.requestAccessibility()
        XCTAssertEqual(control.accessibilityState, .requestPending)
        XCTAssertEqual(control.localControlState, .permissionRequired)
        XCTAssertEqual(localControl.accessibilityRequestCount, 1)
    }

    func testInspectionReadsNothingBeforeApprovalAndReturnsOnlyOpaqueBoundedData() async {
        let task = Task { await control.inspect(application: application()) }
        let request = await waitForInspection()
        var inspectionCount = localControl.inspectionCount
        XCTAssertEqual(inspectionCount, 0)
        control.resolveInspection(id: request.id, approved: true)
        let output = await task.value
        inspectionCount = localControl.inspectionCount
        XCTAssertEqual(inspectionCount, 1)
        XCTAssertTrue(output.contains("handle=ax-test"))
        XCTAssertFalse(output.contains("com.example.Editor"))
        XCTAssertFalse(output.lowercased().contains("pid"))
        XCTAssertFalse(output.contains("/Applications"))
        XCTAssertFalse(output.contains("AXUIElement"))
    }

    func testInspectionCancellationPerformsNoRead() async {
        let task = Task { await control.inspect(application: application()) }
        let request = await waitForInspection()
        control.resolveInspection(id: request.id, approved: false)
        let result = await task.value
        let inspectionCount = localControl.inspectionCount
        XCTAssertTrue(result.contains("cancelled"))
        XCTAssertEqual(inspectionCount, 0)
    }

    func testPressRequiresPlanApprovalAndRecordsActualResult() async throws {
        try await approveInspection()
        let productivity = makeProductivityRuntime()
        let task = Task { await productivity.propose(title: "Save", summary: "Press Save",
                                                      mutations: [.pressUI(handle: "ax-test")]) }
        let plan = await waitForPlan(productivity)
        var actionCount = localControl.actionCount
        XCTAssertEqual(actionCount, 0)
        XCTAssertTrue(plan.actions.first?.summary.contains("Save") == true)
        productivity.resolvePlan(id: plan.id, approved: true)
        _ = await task.value
        actionCount = localControl.actionCount
        XCTAssertEqual(actionCount, 1)
        XCTAssertEqual(productivity.groups.first?.status, .completed)
        XCTAssertFalse(try XCTUnwrap(productivity.groups.first).canUndo)
    }

    func testSetTextIsNotPersistedAndCancellationMutatesNothing() async throws {
        try await approveInspection()
        let productivity = makeProductivityRuntime()
        let cancelled = Task { await productivity.propose(title: "Text", summary: "Secret phrase",
            mutations: [.setUIText(handle: "ax-text", value: "Secret phrase")]) }
        var plan = await waitForPlan(productivity)
        XCTAssertTrue(plan.actions.first?.summary.contains("13 characters") == true)
        productivity.resolvePlan(id: plan.id, approved: false)
        _ = await cancelled.value
        var actionCount = localControl.actionCount
        XCTAssertEqual(actionCount, 0)

        productivity.beginRequest()
        let approved = Task { await productivity.propose(title: "Text", summary: "Secret phrase",
            mutations: [.setUIText(handle: "ax-text", value: "Secret phrase")]) }
        plan = await waitForPlan(productivity)
        productivity.resolvePlan(id: plan.id, approved: true)
        _ = await approved.value
        actionCount = localControl.actionCount
        XCTAssertEqual(actionCount, 1)
        let group = try XCTUnwrap(productivity.groups.first)
        let encoded = String(data: try JSONEncoder().encode(group), encoding: .utf8)!
        XCTAssertFalse(encoded.contains("Secret phrase"))
        XCTAssertTrue(encoded.contains("textLength"))
    }

    func testUnknownAndOversizedActionsFailBeforeReview() async throws {
        XCTAssertThrowsError(try control.action(handle: "ax-fabricated", kind: .press))
        try await approveInspection()
        XCTAssertThrowsError(try control.action(handle: "ax-text", kind: .setText,
                                                text: String(repeating: "x", count: 4_001)))
        XCTAssertThrowsError(try control.action(handle: "ax-test", kind: .setText, text: "No"))
    }

    private func approveInspection() async throws {
        let task = Task { await control.inspect(application: application()) }
        let request = await waitForInspection()
        control.resolveInspection(id: request.id, approved: true)
        _ = await task.value
    }
    private func application() -> ApplicationItem {
        ApplicationItem(displayName: "Editor", bundleIdentifier: "com.example.Editor", isRunning: true, isFrontmost: true)
    }
    private func waitForInspection() async -> UIInspectionRequest {
        for _ in 0..<300 where control.pendingInspection == nil { await Task.yield() }
        return try! XCTUnwrap(control.pendingInspection)
    }
    private func makeProductivityRuntime() -> ProductivityRuntime {
        let folders = ControlTestFolders(root: root)
        return ProductivityRuntime(folders: folders, files: TransactionManager(store: store), store: store,
                                   logger: ActivityLogger(store: store), control: control)
    }
    private func waitForPlan(_ runtime: ProductivityRuntime) async -> ProductivityPlan {
        for _ in 0..<300 where runtime.pendingPlan == nil { await Task.yield() }
        return try! XCTUnwrap(runtime.pendingPlan)
    }
}

@MainActor
private final class FakeLocalControlRuntime: LocalControlServing {
    var accessibility = true
    var accessibilityPending = false
    var visualState: VisualPermissionState = .notGranted
    var inspectionCount = 0
    var actionCount = 0
    var accessibilityRequestCount = 0
    func setAccessibility(_ value: Bool) { accessibility = value; accessibilityPending = false }
    func status() -> ControlStatusPayload {
        ControlStatusPayload(accessibility: accessibility ? .granted : (accessibilityPending ? .requestPending : .notGranted),
                             visualControl: visualState, appVersion: "1.1")
    }
    func refreshPermissionState() -> ControlStatusPayload { status() }
    func requestAccessibility() -> AccessibilityPermissionState {
        accessibilityRequestCount += 1
        accessibilityPending = true
        return .requestPending
    }
    func requestVisualControl() -> VisualPermissionState { visualState }
    func inspect(sessionID: UUID, observationID: UUID, processIdentifier: Int32?,
                 bundleIdentifier: String, applicationName: String) throws -> ControlSnapshot {
        inspectionCount += 1
        return ControlSnapshot(sessionID: sessionID, observationID: observationID,
            processIdentifier: processIdentifier, applicationName: applicationName,
            bundleIdentifier: bundleIdentifier, elements: [
                ControlElementSummary(id: "ax-test", role: "AXButton", subrole: nil, title: "Save",
                    elementDescription: nil, value: nil, enabled: true, focused: false, actions: [.press], depth: 1),
                ControlElementSummary(id: "ax-text", role: "AXTextArea", subrole: nil, title: "Document",
                    elementDescription: nil, value: "", enabled: true, focused: true, actions: [.setText], depth: 1)
            ], truncated: false)
    }
    func press(sessionID: UUID, observationID: UUID, processIdentifier: Int32?,
               bundleIdentifier: String, handle: String) throws { actionCount += 1 }
    func setText(_ value: String, sessionID: UUID, observationID: UUID, processIdentifier: Int32?,
                 bundleIdentifier: String, handle: String) throws { actionCount += 1 }
    func focus(sessionID: UUID, observationID: UUID, processIdentifier: Int32?,
               bundleIdentifier: String, handle: String) throws { actionCount += 1 }
    func capture(sessionID: UUID, visualObservationID: UUID, axObservationID: UUID,
                 processIdentifier: Int32, bundleIdentifier: String,
                 applicationName: String) async throws -> VisualCaptureDescriptor {
        throw LocalControlError.operationFailed(code: .visualPermissionDenied, message: "Not enabled")
    }
    func visualClick(_ command: VisualClickCommand) async throws { actionCount += 1 }
    func discardVisual(sessionID: UUID, observationID: UUID) { }
    func endSession(_ sessionID: UUID) { }
}

@MainActor
private final class ControlTestFolders: FolderPermissionProviding {
    let selectedURL: URL?
    let grant: RuntimePermission
    init(root: URL) { selectedURL = root; grant = RuntimePermission(root: root) }
    func permission() throws -> RuntimePermission { grant }
}
