import Foundation
import XCTest
@testable import Hira

@MainActor
final class ControlCoreTests: XCTestCase {
    func testInspectionBoundsCountDepthStringsAndRedactsSecureValues() throws {
        let adapter = FakeAccessibilityAdapter()
        let secure = node(role: "AXTextField", subrole: "AXSecureTextField", value: "secret", settable: true)
        let long = node(role: "AXButton", title: String(repeating: "x", count: 800), press: true)
        let many = (0..<200).map { node(role: "AXButton", title: "Button \($0)", press: true) }
        adapter.root = node(role: "AXWindow", children: [secure, long] + many)
        let processor = ControlRequestProcessor(adapter: adapter)
        let session = UUID()
        let observation = UUID()
        let response = processor.process(.inspect(sessionID: session, observationID: observation, processIdentifier: nil,
            bundleIdentifier: "com.example.Test", applicationName: "Test"))
        guard case .snapshot(let snapshot) = response else { return XCTFail("Expected snapshot") }
        XCTAssertEqual(snapshot.elements.count, LocalControlConfiguration.maximumElements)
        XCTAssertTrue(snapshot.truncated)
        let secureResult = try XCTUnwrap(snapshot.elements.first(where: { $0.subrole == "AXSecureTextField" }))
        XCTAssertNil(secureResult.value)
        XCTAssertFalse(secureResult.actions.contains(.setText))
        XCTAssertEqual(snapshot.elements.first(where: { $0.title?.hasPrefix("xxx") == true })?.title?.count,
                       LocalControlConfiguration.maximumFieldCharacters)

        adapter.root = deepNode(depth: 12)
        guard case .snapshot(let deep) = processor.process(.inspect(sessionID: UUID(), observationID: UUID(), processIdentifier: nil,
            bundleIdentifier: "com.example.Test", applicationName: "Test")) else {
            return XCTFail("Expected snapshot")
        }
        XCTAssertEqual(deep.elements.map(\.depth).max(), LocalControlConfiguration.maximumTreeDepth)
        XCTAssertTrue(deep.truncated)
    }

    func testHandlesValidateSessionApplicationExpiryAndSessionEnd() throws {
        var current = Date()
        let adapter = FakeAccessibilityAdapter()
        adapter.root = node(role: "AXButton", title: "Save", press: true)
        let processor = ControlRequestProcessor(adapter: adapter, now: { current })
        let session = UUID()
        let inspected = try inspectHandle(processor, session: session)
        let handle = inspected.handle
        XCTAssertFailure(processor.process(.press(sessionID: UUID(), observationID: inspected.observationID, processIdentifier: nil,
            bundleIdentifier: "com.example.Test", handle: handle)), .wrongSession)
        XCTAssertFailure(processor.process(.press(sessionID: session, observationID: inspected.observationID, processIdentifier: nil,
            bundleIdentifier: "com.example.Other", handle: handle)), .wrongApplication)
        XCTAssertFailure(processor.process(.press(sessionID: session, observationID: inspected.observationID, processIdentifier: nil,
            bundleIdentifier: "com.example.Test", handle: "ax-fabricated")), .unknownHandle)
        XCTAssertFailure(processor.process(.press(sessionID: session, observationID: UUID(), processIdentifier: nil,
            bundleIdentifier: "com.example.Test", handle: handle)), .wrongObservation)
        current.addTimeInterval(LocalControlConfiguration.handleLifetime + 1)
        XCTAssertFailure(processor.process(.press(sessionID: session, observationID: inspected.observationID, processIdentifier: nil,
            bundleIdentifier: "com.example.Test", handle: handle)), .expiredHandle)

        current = Date()
        let newInspected = try inspectHandle(processor, session: session)
        _ = processor.process(.endSession(sessionID: session))
        XCTAssertFailure(processor.process(.press(sessionID: session, observationID: newInspected.observationID, processIdentifier: nil,
            bundleIdentifier: "com.example.Test", handle: newInspected.handle)), .unknownHandle)
    }

    func testNewObservationInvalidatesPriorHandlesAndProcessIdentityIsLocked() throws {
        let adapter = FakeAccessibilityAdapter()
        adapter.root = node(role: "AXButton", title: "Save", press: true)
        let processor = ControlRequestProcessor(adapter: adapter)
        let session = UUID(), firstObservation = UUID(), secondObservation = UUID()
        guard case .snapshot(let first) = processor.process(.inspect(sessionID: session,
            observationID: firstObservation, processIdentifier: 42,
            bundleIdentifier: "com.example.Test", applicationName: "Test")) else {
            return XCTFail("Expected first snapshot")
        }
        let firstHandle = try XCTUnwrap(first.elements.first?.id)
        XCTAssertFailure(processor.process(.press(sessionID: session, observationID: firstObservation,
            processIdentifier: 43, bundleIdentifier: "com.example.Test", handle: firstHandle)), .wrongProcess)
        guard case .snapshot = processor.process(.inspect(sessionID: session,
            observationID: secondObservation, processIdentifier: 42,
            bundleIdentifier: "com.example.Test", applicationName: "Test")) else {
            return XCTFail("Expected second snapshot")
        }
        XCTAssertFailure(processor.process(.press(sessionID: session, observationID: firstObservation,
            processIdentifier: 42, bundleIdentifier: "com.example.Test", handle: firstHandle)), .unknownHandle)
    }

    func testPressAndTextDefenseInDepth() throws {
        let adapter = FakeAccessibilityAdapter()
        adapter.root = node(role: "AXWindow", children: [
            node(role: "AXButton", title: "Save", press: true),
            node(role: "AXButton", title: "Disabled", enabled: false, press: true),
            node(role: "AXStaticText", title: "Label"),
            node(role: "AXTextArea", title: "Document", settable: true),
            node(role: "AXTextArea", title: "Disabled Document", enabled: false, settable: true),
            node(role: "AXTextField", subrole: "AXSecureTextField", title: "Password", settable: true)
        ])
        let processor = ControlRequestProcessor(adapter: adapter)
        let session = UUID()
        let observation = UUID()
        guard case .snapshot(let snapshot) = processor.process(.inspect(sessionID: session, observationID: observation, processIdentifier: nil,
            bundleIdentifier: "com.example.Test", applicationName: "Test")) else {
            return XCTFail("Expected snapshot")
        }
        func handle(_ title: String) throws -> String { try XCTUnwrap(snapshot.elements.first { $0.title == title }?.id) }
        XCTAssertEqual(processor.process(.press(sessionID: session, observationID: observation, processIdentifier: nil,
            bundleIdentifier: "com.example.Test", handle: try handle("Save"))), .actionCompleted)
        XCTAssertEqual(adapter.pressCount, 1)
        XCTAssertFailure(processor.process(.press(sessionID: session, observationID: observation, processIdentifier: nil,
            bundleIdentifier: "com.example.Test", handle: try handle("Disabled"))), .disabledElement)
        XCTAssertFailure(processor.process(.press(sessionID: session, observationID: observation, processIdentifier: nil,
            bundleIdentifier: "com.example.Test", handle: try handle("Label"))), .unsupported)
        XCTAssertEqual(processor.process(.setText(sessionID: session, observationID: observation, processIdentifier: nil,
            bundleIdentifier: "com.example.Test", handle: try handle("Document"), value: "Hello")), .actionCompleted)
        XCTAssertEqual(adapter.lastText, "Hello")
        XCTAssertFailure(processor.process(.setText(sessionID: session, observationID: observation, processIdentifier: nil,
            bundleIdentifier: "com.example.Test", handle: try handle("Label"), value: "No")), .readOnly)
        XCTAssertFailure(processor.process(.setText(sessionID: session, observationID: observation, processIdentifier: nil,
            bundleIdentifier: "com.example.Test", handle: try handle("Disabled Document"), value: "No")), .disabledElement)
        XCTAssertFailure(processor.process(.setText(sessionID: session, observationID: observation, processIdentifier: nil,
            bundleIdentifier: "com.example.Test", handle: try handle("Password"), value: "No")), .secureElement)
        XCTAssertFailure(processor.process(.setText(sessionID: session, observationID: observation, processIdentifier: nil,
            bundleIdentifier: "com.example.Test", handle: try handle("Document"), value: String(repeating: "x", count: 4_001))), .oversizedText)
    }

    func testDeniedAccessibilityAndSensitiveTargetsRejectInspection() {
        let adapter = FakeAccessibilityAdapter()
        adapter.trusted = false
        let processor = ControlRequestProcessor(adapter: adapter)
        XCTAssertFailure(processor.process(.inspect(sessionID: UUID(), observationID: UUID(), processIdentifier: nil,
            bundleIdentifier: "com.example.Test", applicationName: "Test")), .accessibilityDenied)
        adapter.trusted = true
        XCTAssertFailure(processor.process(.inspect(sessionID: UUID(), observationID: UUID(), processIdentifier: nil,
            bundleIdentifier: "com.agilebits.onepassword", applicationName: "1Password")), .sensitiveTarget)
    }

    func testAdapterFailureUsesSafeUserFacingDescription() throws {
        let adapter = FakeAccessibilityAdapter()
        adapter.root = node(role: "AXButton", title: "Run", press: true)
        adapter.actionError = TestControlFailure(message: "The target application is no longer running.")
        let processor = ControlRequestProcessor(adapter: adapter)
        let session = UUID()
        let inspected = try inspectHandle(processor, session: session)

        let response = processor.process(.press(sessionID: session,
            observationID: inspected.observationID, processIdentifier: nil,
            bundleIdentifier: "com.example.Test", handle: inspected.handle))

        guard case .failure(let failure) = response else { return XCTFail("Expected failure") }
        XCTAssertEqual(failure.code, .cannotComplete)
        XCTAssertEqual(failure.message, "The target application is no longer running.")
    }

    private func inspectHandle(_ processor: ControlRequestProcessor, session: UUID) throws -> (handle: String, observationID: UUID) {
        let observation = UUID()
        guard case .snapshot(let snapshot) = processor.process(.inspect(sessionID: session,
            observationID: observation, processIdentifier: nil,
            bundleIdentifier: "com.example.Test", applicationName: "Test")) else {
            throw NSError(domain: "LocalControlTests", code: 1)
        }
        return (try XCTUnwrap(snapshot.elements.first?.id), observation)
    }
    private func deepNode(depth: Int) -> AccessibilityRawNode {
        depth == 0 ? node(role: "AXButton") : node(role: "AXGroup", children: [deepNode(depth: depth - 1)])
    }
    private func node(role: String, subrole: String? = nil, title: String? = nil, value: String? = nil,
                      enabled: Bool = true, press: Bool = false, settable: Bool = false,
                      children: [AccessibilityRawNode] = []) -> AccessibilityRawNode {
        AccessibilityRawNode(reference: NSObject(), role: role, subrole: subrole, title: title,
            elementDescription: nil, value: value, enabled: enabled, focused: false,
            supportsPress: press, valueSettable: settable, focusSettable: false,
            secure: subrole == "AXSecureTextField", children: children, childrenTruncated: false)
    }
}

@MainActor
private final class FakeAccessibilityAdapter: AccessibilityAdapting {
    var trusted = true
    var root = AccessibilityRawNode(reference: NSObject(), role: "AXWindow", subrole: nil, title: nil,
        elementDescription: nil, value: nil, enabled: true, focused: false, supportsPress: false,
        valueSettable: false, focusSettable: false, secure: false, children: [], childrenTruncated: false)
    var pressCount = 0
    var lastText: String?
    var actionError: Error?
    var isTrusted: Bool { trusted }
    func inspect(bundleIdentifier: String, processIdentifier: Int32?) throws -> AccessibilityRawNode { root }
    func press(_ reference: AnyObject) throws {
        if let actionError { throw actionError }
        pressCount += 1
    }
    func setText(_ value: String, on reference: AnyObject) throws { lastText = value }
    func focus(_ reference: AnyObject) throws { }
}

private struct TestControlFailure: ControlFailureDescribing {
    let message: String
    var controlFailureMessage: String { message }
}

private func XCTAssertFailure(_ body: ControlResponseBody, _ code: ControlFailure.Code,
                              file: StaticString = #filePath, line: UInt = #line) {
    guard case .failure(let failure) = body else { return XCTFail("Expected failure", file: file, line: line) }
    XCTAssertEqual(failure.code, code, file: file, line: line)
}
