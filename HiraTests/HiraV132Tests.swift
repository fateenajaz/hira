import AppKit
import XCTest
@testable import Hira

@MainActor
final class HiraV132RecoveryTests: XCTestCase {
    private func fixture(retentionDays: Int = 30) throws -> (URL, RuntimePermission, TransactionManager) {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("HiraV132-\(UUID().uuidString)")
        let scope = base.appendingPathComponent("scope", isDirectory: true)
        try FileManager.default.createDirectory(at: scope, withIntermediateDirectories: true)
        let permission = RuntimePermission(root: scope,
            recoveryRoot: scope.appendingPathComponent(".hira-recovery", isDirectory: true))
        let manager = TransactionManager(store: try RuntimeStore(inMemory: true),
                                         retentionDays: retentionDays)
        return (base, permission, manager)
    }

    func testUndoReturnsCorrectTransactionWhenTerminalMetadataIsPruned() async throws {
        let (base, permission, manager) = try fixture()
        defer { try? FileManager.default.removeItem(at: base) }
        var originals: [FileTransaction] = []
        for index in 0..<201 {
            let name = "item-\(index).txt"
            try Data("demo".utf8).write(to: permission.root.appendingPathComponent(name))
            let prepared = try await manager.prepare(.copy(source: name, destination: "copy-" + name), permission: permission)
            originals.append(try await manager.execute(prepared))
        }
        for transaction in originals.reversed() {
            let result = try await manager.undo(id: transaction.id, permission: permission)
            XCTAssertEqual(result.id, transaction.id)
            XCTAssertEqual(result.status, .undone)
        }
        XCTAssertEqual(manager.transactions.count, 200)
    }

    func testRecoveryCreatedLinkedMeasuredAndUndoReleasesIt() async throws {
        let (base, permission, manager) = try fixture()
        defer { try? FileManager.default.removeItem(at: base) }
        let source = permission.root.appendingPathComponent("old.pdf")
        try Data(repeating: 7, count: 8_192).write(to: source)
        let transaction = try await manager.execute(try await manager.prepare(.delete(source: "old.pdf"), permission: permission))
        let item = try XCTUnwrap(manager.recoveryStore.items.first)
        XCTAssertEqual(item.transactionID, transaction.id)
        XCTAssertEqual(item.originalPath, source.path)
        XCTAssertEqual(item.state, .undoable)
        XCTAssertGreaterThanOrEqual(manager.recoveryStore.recoverySize, 8_192)
        XCTAssertTrue(FileManager.default.fileExists(atPath: item.recoveryPath))

        _ = try await manager.undo(id: transaction.id, permission: permission)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: item.recoveryPath))
        XCTAssertEqual(manager.recoveryStore.items.first?.state, .permanentlyReleased)
    }

    func testExpiredCleanupButActiveUndoIsRetained() async throws {
        let (expiredBase, expiredPermission, expiredManager) = try fixture(retentionDays: 0)
        defer { try? FileManager.default.removeItem(at: expiredBase) }
        try Data("old".utf8).write(to: expiredPermission.root.appendingPathComponent("old.txt"))
        let expired = try await expiredManager.execute(try await expiredManager.prepare(.delete(source: "old.txt"), permission: expiredPermission))
        XCTAssertEqual(expiredManager.cleanExpiredRecovery(now: Date().addingTimeInterval(2)), 1)
        XCTAssertEqual(expiredManager.transactions.first(where: { $0.id == expired.id })?.status, .expired)
        XCTAssertFalse(FileManager.default.fileExists(atPath: expiredManager.recoveryStore.items.first!.recoveryPath))

        let (activeBase, activePermission, activeManager) = try fixture(retentionDays: 30)
        defer { try? FileManager.default.removeItem(at: activeBase) }
        try Data("active".utf8).write(to: activePermission.root.appendingPathComponent("active.txt"))
        let active = try await activeManager.execute(try await activeManager.prepare(.delete(source: "active.txt"), permission: activePermission))
        XCTAssertEqual(activeManager.cleanExpiredRecovery(now: Date().addingTimeInterval(2)), 0)
        XCTAssertTrue(activeManager.transactions.first(where: { $0.id == active.id })?.canUndo == true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: activeManager.recoveryStore.items.first!.recoveryPath))
    }

    func testAuditMarksMissingAndOrphanedDataWithoutDeletingAmbiguousResource() async throws {
        let (base, permission, manager) = try fixture()
        defer { try? FileManager.default.removeItem(at: base) }
        try Data("missing".utf8).write(to: permission.root.appendingPathComponent("missing.txt"))
        let transaction = try await manager.execute(try await manager.prepare(.delete(source: "missing.txt"), permission: permission))
        let known = try XCTUnwrap(manager.recoveryStore.items.first)
        try FileManager.default.removeItem(atPath: known.recoveryPath)
        let missingAudit = manager.recoveryStore.reconcile(transactions: [transaction])
        XCTAssertEqual(missingAudit.missingResources, 1)
        XCTAssertEqual(manager.recoveryStore.items.first?.state, .suspicious)

        let orphanURL = permission.recoveryRoot.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: permission.recoveryRoot, withIntermediateDirectories: true)
        try Data("ambiguous user data".utf8).write(to: orphanURL)
        let orphanAudit = manager.recoveryStore.reconcile(transactions: [])
        XCTAssertGreaterThanOrEqual(orphanAudit.orphanedResources, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: orphanURL.path), "Ambiguous orphan data is diagnosed, never auto-deleted")
    }

    func testTransactionPayloadContainsMetadataNotFileContentsAndUsesIsolatedRoot() async throws {
        let realHomeRecovery = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".hira-recovery")
        let before = (try? FileManager.default.contentsOfDirectory(atPath: realHomeRecovery.path).sorted()) ?? []
        let (base, permission, manager) = try fixture()
        defer { try? FileManager.default.removeItem(at: base) }
        let secret = "UNIQUE-FILE-CONTENT-\(UUID().uuidString)"
        try Data(secret.utf8).write(to: permission.root.appendingPathComponent("payload.txt"))
        let transaction = try await manager.execute(try await manager.prepare(.delete(source: "payload.txt"), permission: permission))
        let encoded = try JSONEncoder().encode(transaction)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains(secret))
        XCTAssertTrue(manager.recoveryStore.items[0].recoveryPath.hasPrefix(base.path))
        let after = (try? FileManager.default.contentsOfDirectory(atPath: realHomeRecovery.path).sorted()) ?? []
        XCTAssertEqual(after, before)
    }
}

@MainActor
final class HiraV132ActivationPolicyTests: XCTestCase {
    func testAccessoryAndAuxiliaryWindowLifecycle() {
        XCTAssertEqual(ApplicationPresentationController.policy(showDockPreference: false, commandPanelVisible: false,
            settingsWindowVisible: false, historyWindowVisible: false), .accessory)
        XCTAssertEqual(ApplicationPresentationController.policy(showDockPreference: false, commandPanelVisible: true,
            settingsWindowVisible: false, historyWindowVisible: false), .accessory)
        XCTAssertEqual(ApplicationPresentationController.policy(showDockPreference: false, commandPanelVisible: false,
            settingsWindowVisible: true, historyWindowVisible: false), .regular)
        XCTAssertEqual(ApplicationPresentationController.policy(showDockPreference: false, commandPanelVisible: false,
            settingsWindowVisible: false, historyWindowVisible: true), .regular)
        XCTAssertEqual(ApplicationPresentationController.policy(showDockPreference: true, commandPanelVisible: false,
            settingsWindowVisible: false, historyWindowVisible: false), .regular)
    }
}

final class HiraV132EntityGroundingTests: XCTestCase {
    func testUnusualPhrasingStaysOnFastDeterministicRoutes() {
        let environment = QuickIntentDetector.Environment(
            referents: ConversationReferents(lastFiles: ["Downloads/lecture.pdf"]),
            isApplication: { $0.caseInsensitiveCompare("Calculator") == .orderedSame })
        XCTAssertEqual(QuickIntentDetector.detect("could you throw that PDF into uni stuff", environment: environment)?.action,
            RoutedAction(kind: .move, paths: ["Downloads/lecture.pdf"], destination: "uni stuff"))
        XCTAssertEqual(QuickIntentDetector.detect("make me a folder on the desktop called old reports")?.action.path,
                       "Desktop/old reports")
        XCTAssertEqual(QuickIntentDetector.detect("get calculator up", environment: environment)?.action.applicationName,
                       "calculator")
    }

    func testValidatorRejectsInventedFileAppURLAndAbsoluteDate() {
        let input = "move report.pdf into Archive"
        let proposed = RoutedAction(kind: .move, applicationName: "Preview", path: "Taxes/secret.pdf",
            destination: "Archive", url: "https://invented.example", dueISO8601: "2038-01-19T03:14:07Z")
        let value = EntityGroundingValidator.validate(proposed, input: input)
        XCTAssertNil(value.path)
        XCTAssertNil(value.applicationName)
        XCTAssertEqual(value.destination, "Archive")
        XCTAssertNil(value.url)
        XCTAssertNil(value.dueISO8601)
    }

    func testValidatorAllowsDeterministicAppDiscoveryRelativeTimeAndClarifiesAmbiguousReferent() {
        let environment = QuickIntentDetector.Environment(
            referents: ConversationReferents(lastFiles: ["a.pdf", "b.pdf"]),
            isApplication: { $0 == "Calculator" })
        let app = EntityGroundingValidator.validate(RoutedAction(kind: .openApplication, applicationName: "Calculator"),
                                                     input: "bring up the calculator", environment: environment)
        XCTAssertEqual(app.applicationName, "Calculator")
        let reminder = EntityGroundingValidator.validate(
            RoutedAction(kind: .createReminder, title: "submit report", dueISO8601: "2026-09-26T09:00:00Z"),
            input: "remind me tomorrow to submit report")
        XCTAssertNotNil(reminder.dueISO8601)
        XCTAssertEqual(QuickIntentDetector.detect("open it", environment: environment)?.confidence, .low)
    }
}

final class HiraV132StorageTests: XCTestCase {
    @MainActor
    func testInMemoryStoreDoesNotMeasureUserPersistence() throws {
        XCTAssertEqual(try RuntimeStore(inMemory: true).storageSize, 0)
    }

    func testTemporaryDataMeasurementReturnsZeroForAbsentStore() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("HiraTemp-\(UUID().uuidString)")
        final class TestFileManager: FileManager, @unchecked Sendable {
            let root: URL
            init(root: URL) { self.root = root; super.init() }
            override var temporaryDirectory: URL { root }
        }
        let manager = TestFileManager(root: root)
        XCTAssertEqual(LocalControlConfiguration.temporaryDataSize(fileManager: manager), 0)
    }
}

@MainActor
final class HiraV132PlannerValidationTests: XCTestCase {
    func testMalformedUnrequestedUIIsPrunedBeforeNativeValidation() throws {
        let generated = FoundationTaskPlanner.GeneratedPlan(title: "Create and open", steps: [
            .init(kind: .createFolder, dependencyOrders: [], destinationPath: "demo"),
            .init(kind: .uiTask, dependencyOrders: [0]),
            .init(kind: .openResource, dependencyOrders: [0, 1], sourcePath: "demo", applicationName: "Finder")
        ])
        let plan = try FoundationTaskPlanner().validatedPlan(from: generated,
            goal: "Create a folder called demo and open the folder in Finder.")
        XCTAssertEqual(plan.steps.map(\.capabilityIdentifier), ["file.createFolder", "app.openFile"])
        XCTAssertEqual(plan.steps[1].dependencies, [plan.steps[0].id])
    }

    func testGeneratedDependenciesKeepTheirMeaningAfterPruning() throws {
        let generated = FoundationTaskPlanner.GeneratedPlan(title: "Folders", steps: [
            .init(kind: .createFolder, dependencyOrders: [], destinationPath: "first"),
            .init(kind: .uiTask, dependencyOrders: []),
            .init(kind: .createFolder, dependencyOrders: [0], destinationPath: "second"),
            .init(kind: .openResource, dependencyOrders: [2], sourcePath: "second", applicationName: "Finder")
        ])
        let plan = try FoundationTaskPlanner().validatedPlan(from: generated,
            goal: "Create folders first and second, then open second in Finder.")
        XCTAssertEqual(plan.steps.map(\.order), [0, 1, 2])
        XCTAssertEqual(plan.steps[2].dependencies, [plan.steps[1].id])
    }

    func testFindAndOpenStillRequiresDiscovery() {
        let generated = FoundationTaskPlanner.GeneratedPlan(title: "Find and open", steps: [
            .init(kind: .openResource, dependencyOrders: [], sourcePath: "report.pdf", applicationName: "Preview")
        ])
        XCTAssertThrowsError(try FoundationTaskPlanner().validatedPlan(from: generated,
            goal: "Find the newest report and open it in Preview."))
    }

    func testReminderNounDoesNotGroundAnUnrequestedApplication() {
        let generated = FoundationTaskPlanner.GeneratedPlan(title: "Reminder and folder", steps: [
            .init(kind: .launchApplication, dependencyOrders: [], applicationName: "Reminders")
        ])
        XCTAssertThrowsError(try FoundationTaskPlanner().validatedPlan(from: generated,
            goal: "Create a reminder and open the folder in Hira Acceptance Fixture.")) { error in
            XCTAssertTrue(error.localizedDescription.contains("Unrequested application"))
        }
    }

    func testDefaultResourceHandlerDoesNotRequireAnInventedApplication() throws {
        let generated = FoundationTaskPlanner.GeneratedPlan(title: "Open", steps: [
            .init(kind: .openResource, dependencyOrders: [], sourcePath: "report.pdf")
        ])
        let plan = try FoundationTaskPlanner().validatedPlan(from: generated, goal: "Open report.pdf.")
        guard case .openResource(_, let application) = plan.steps[0].arguments else { return XCTFail("Expected resource open") }
        XCTAssertNil(application)
    }

    func testInventedBundleIdentifierDoesNotOverrideNamedApplication() throws {
        for candidate in ["com.invented.Demo", "", " "] {
            let generated = FoundationTaskPlanner.GeneratedPlan(title: "Launch", steps: [
                .init(kind: .launchApplication, dependencyOrders: [], applicationName: "Demo",
                      bundleIdentifier: candidate)
            ])
            let plan = try FoundationTaskPlanner().validatedPlan(from: generated, goal: "Launch Demo.")
            guard case .application(let name, let identifier) = plan.steps[0].arguments else { return XCTFail("Expected application launch") }
            XCTAssertEqual(name, "Demo")
            XCTAssertNil(identifier)
        }
    }

    func testExplicitBundleIdentifierIsPreservedForRuntimeValidation() throws {
        let generated = FoundationTaskPlanner.GeneratedPlan(title: "Launch", steps: [
            .init(kind: .launchApplication, dependencyOrders: [], applicationName: "Demo",
                  bundleIdentifier: "com.example.Demo")
        ])
        let plan = try FoundationTaskPlanner().validatedPlan(from: generated,
            goal: "Launch Demo using com.example.Demo.")
        guard case .application(_, let identifier) = plan.steps[0].arguments else { return XCTFail("Expected application launch") }
        XCTAssertEqual(identifier, "com.example.Demo")
    }

    func testRequestedUIStillRejectsMissingApplication() {
        let generated = FoundationTaskPlanner.GeneratedPlan(title: "Save", steps: [
            .init(kind: .uiTask, dependencyOrders: [], goal: "Click Save")
        ])
        XCTAssertThrowsError(try FoundationTaskPlanner().validatedPlan(from: generated,
            goal: "Click Save inside Preview.")) { error in
            XCTAssertTrue(error.localizedDescription.contains("applicationName for uiTask"))
        }
    }
}
