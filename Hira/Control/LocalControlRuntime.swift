import AppKit
import Foundation

/// The sole high-level boundary to Accessibility, one-shot window capture, and constrained visual action.
/// Main-actor isolation serializes control state so unrelated mutation streams cannot race.
@MainActor
protocol LocalControlServing: AnyObject {
    func status() -> ControlStatusPayload
    func refreshPermissionState() -> ControlStatusPayload
    func requestAccessibility() -> AccessibilityPermissionState
    func requestVisualControl() -> VisualPermissionState
    func inspect(sessionID: UUID, observationID: UUID, processIdentifier: Int32?,
                 bundleIdentifier: String, applicationName: String) throws -> ControlSnapshot
    func press(sessionID: UUID, observationID: UUID, processIdentifier: Int32?,
               bundleIdentifier: String, handle: String) throws
    func setText(_ value: String, sessionID: UUID, observationID: UUID, processIdentifier: Int32?,
                 bundleIdentifier: String, handle: String) throws
    func focus(sessionID: UUID, observationID: UUID, processIdentifier: Int32?,
               bundleIdentifier: String, handle: String) throws
    func capture(sessionID: UUID, visualObservationID: UUID, axObservationID: UUID,
                 processIdentifier: Int32, bundleIdentifier: String,
                 applicationName: String) async throws -> VisualCaptureDescriptor
    func visualClick(_ command: VisualClickCommand) async throws
    func discardVisual(sessionID: UUID, observationID: UUID)
    func endSession(_ sessionID: UUID)
}

@MainActor
final class LocalControlRuntime: LocalControlServing {
    private let processor: ControlRequestProcessor
    private let accessibilityPermission: AccessibilityPermissionController
    private let visualPermission: any ScreenCapturePermissionProviding
    private let visualCapture: VisualCaptureService

    init(adapter: any AccessibilityAdapting = AXAccessibilityAdapter(),
         accessibilityProvider: any AccessibilityPermissionProviding = SystemAccessibilityPermissionProvider(),
         visualPermissionProvider: any ScreenCapturePermissionProviding = SystemScreenCapturePermissionProvider(),
         visualCapture: VisualCaptureService? = nil) {
        processor = ControlRequestProcessor(adapter: adapter)
        accessibilityPermission = AccessibilityPermissionController(provider: accessibilityProvider)
        visualPermission = visualPermissionProvider
        self.visualCapture = visualCapture ?? VisualCaptureService(permission: visualPermissionProvider)
    }

    func status() -> ControlStatusPayload {
        ControlStatusPayload(accessibility: accessibilityPermission.state,
                             visualControl: visualPermission.state,
                             appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.1")
    }

    func refreshPermissionState() -> ControlStatusPayload {
        accessibilityPermission.applicationDidBecomeActive()
        _ = visualPermission.refresh()
        return status()
    }

    func requestAccessibility() -> AccessibilityPermissionState {
        accessibilityPermission.enableAccessibility()
        return accessibilityPermission.state
    }

    func requestVisualControl() -> VisualPermissionState { visualPermission.request() }

    func inspect(sessionID: UUID, observationID: UUID, processIdentifier: Int32?,
                 bundleIdentifier: String, applicationName: String) throws -> ControlSnapshot {
        try value(processor.process(.inspect(sessionID: sessionID, observationID: observationID,
            processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier,
            applicationName: applicationName))) { response in
                guard case .snapshot(let snapshot) = response else { return nil }
                return snapshot
            }
    }

    func press(sessionID: UUID, observationID: UUID, processIdentifier: Int32?,
               bundleIdentifier: String, handle: String) throws {
        try completed(processor.process(.press(sessionID: sessionID, observationID: observationID,
            processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier, handle: handle)))
    }

    func setText(_ value: String, sessionID: UUID, observationID: UUID, processIdentifier: Int32?,
                 bundleIdentifier: String, handle: String) throws {
        try completed(processor.process(.setText(sessionID: sessionID, observationID: observationID,
            processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier,
            handle: handle, value: value)))
    }

    func focus(sessionID: UUID, observationID: UUID, processIdentifier: Int32?,
               bundleIdentifier: String, handle: String) throws {
        try completed(processor.process(.focus(sessionID: sessionID, observationID: observationID,
            processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier, handle: handle)))
    }

    func capture(sessionID: UUID, visualObservationID: UUID, axObservationID: UUID,
                 processIdentifier: Int32, bundleIdentifier: String,
                 applicationName: String) async throws -> VisualCaptureDescriptor {
        try await visualCapture.capture(sessionID: sessionID, visualObservationID: visualObservationID,
            axObservationID: axObservationID, processIdentifier: processIdentifier,
            bundleIdentifier: bundleIdentifier, applicationName: applicationName)
    }

    func visualClick(_ command: VisualClickCommand) async throws {
        try await visualCapture.primaryClick(command)
    }

    func discardVisual(sessionID: UUID, observationID: UUID) {
        visualCapture.discard(sessionID: sessionID, observationID: observationID)
    }

    func endSession(_ sessionID: UUID) {
        visualCapture.endSession(sessionID)
        _ = processor.process(.endSession(sessionID: sessionID))
    }

    private func completed(_ response: ControlResponseBody) throws {
        if case .actionCompleted = response { return }
        throw failure(response)
    }

    private func value<T>(_ response: ControlResponseBody,
                          extract: (ControlResponseBody) -> T?) throws -> T {
        if let value = extract(response) { return value }
        throw failure(response)
    }

    private func failure(_ response: ControlResponseBody) -> LocalControlError {
        if case .failure(let failure) = response {
            return .operationFailed(code: failure.code, message: failure.message)
        }
        return .invalidResponse
    }
}

enum LocalControlError: LocalizedError {
    case invalidResponse
    case operationFailed(code: ControlFailure.Code, message: String)

    var errorDescription: String? {
        switch self {
        case .invalidResponse: "Local Control returned an invalid internal result."
        case .operationFailed(let code, let message): "\(code.rawValue): \(message)"
        }
    }
}
