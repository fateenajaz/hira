import Foundation
import XCTest
@testable import Hira

@MainActor
final class AccessibilityPermissionControllerTests: XCTestCase {
    func testInitialNotGrantedState() {
        let provider = FakeAccessibilityPermissionProvider(trusted: false)
        let controller = AccessibilityPermissionController(provider: provider)
        XCTAssertEqual(controller.state, .notGranted)
        XCTAssertEqual(provider.checkCount, 1)
        XCTAssertEqual(provider.promptCount, 0)
    }

    func testEnableTransitionsToPendingAndRepeatedClicksDoNotPromptAgain() {
        let provider = FakeAccessibilityPermissionProvider(trusted: false)
        let controller = AccessibilityPermissionController(provider: provider)
        controller.enableAccessibility()
        controller.enableAccessibility()
        controller.enableAccessibility()
        XCTAssertEqual(controller.state, .requestPending)
        XCTAssertEqual(provider.promptCount, 1)
    }

    func testBecomingActivePerformsOneStateCheck() {
        let provider = FakeAccessibilityPermissionProvider(trusted: false)
        let controller = AccessibilityPermissionController(provider: provider)
        let initialChecks = provider.checkCount
        controller.applicationDidBecomeActive()
        XCTAssertEqual(provider.checkCount, initialChecks + 1)
        XCTAssertEqual(controller.state, .notGranted)
    }

    func testGrantedTransitionNotifiesOnce() {
        let provider = FakeAccessibilityPermissionProvider(trusted: false)
        let controller = AccessibilityPermissionController(provider: provider)
        var changes: [AccessibilityPermissionState] = []
        controller.onStateChange = { changes.append($0) }
        controller.enableAccessibility()
        provider.trusted = true
        controller.applicationDidBecomeActive()
        controller.applicationDidBecomeActive()
        XCTAssertEqual(controller.state, .granted)
        XCTAssertEqual(changes, [.requestPending, .granted])
        XCTAssertEqual(provider.promptCount, 1)
    }

    func testExternalActivationChecksOnlyWhilePendingAndCanDetectApproval() {
        let provider = FakeAccessibilityPermissionProvider(trusted: false)
        let controller = AccessibilityPermissionController(provider: provider)
        controller.externalApplicationDidActivate()
        XCTAssertEqual(provider.checkCount, 1, "No request is pending")
        controller.enableAccessibility()
        controller.externalApplicationDidActivate()
        XCTAssertEqual(controller.state, .requestPending)
        XCTAssertEqual(provider.checkCount, 2)
        provider.trusted = true
        controller.externalApplicationDidActivate()
        XCTAssertEqual(controller.state, .granted)
        XCTAssertEqual(provider.checkCount, 3)
        controller.externalApplicationDidActivate()
        XCTAssertEqual(provider.checkCount, 3, "Granted state does no further work")
        XCTAssertEqual(provider.promptCount, 1)
    }

    func testRepeatedActivationWhileGrantedNeverPrompts() {
        let provider = FakeAccessibilityPermissionProvider(trusted: true)
        let controller = AccessibilityPermissionController(provider: provider)
        controller.applicationDidBecomeActive()
        controller.applicationDidBecomeActive()
        controller.enableAccessibility()
        XCTAssertEqual(controller.state, .granted)
        XCTAssertEqual(provider.promptCount, 0)
    }

    func testStateChangeIsDeliveredDirectlyWithoutPollingOrIPC() {
        let provider = FakeAccessibilityPermissionProvider(trusted: false)
        let controller = AccessibilityPermissionController(provider: provider)
        var changes: [AccessibilityPermissionState] = []
        controller.onStateChange = { changes.append($0) }
        controller.enableAccessibility()
        provider.trusted = true
        controller.applicationDidBecomeActive()
        XCTAssertEqual(changes, [.requestPending, .granted])
    }
}

@MainActor
private final class FakeAccessibilityPermissionProvider: AccessibilityPermissionProviding {
    var trusted: Bool
    var checkCount = 0
    var promptCount = 0

    init(trusted: Bool) { self.trusted = trusted }
    func isTrusted() throws -> Bool { checkCount += 1; return trusted }
    func requestPrompt() throws { promptCount += 1 }
}
