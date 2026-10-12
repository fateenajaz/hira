import Foundation

@MainActor
protocol AccessibilityAdapting: AnyObject {
    var isTrusted: Bool { get }
    func inspect(bundleIdentifier: String, processIdentifier: Int32?) throws -> AccessibilityRawNode
    func press(_ reference: AnyObject) throws
    func setText(_ value: String, on reference: AnyObject) throws
    func focus(_ reference: AnyObject) throws
}

/// A deliberately user-safe description for failures returned by a concrete
/// Accessibility adapter. Technical error values stay inside the low-level control layer.
protocol ControlFailureDescribing: Error {
    var controlFailureMessage: String { get }
}

struct AccessibilityRawNode {
    let reference: AnyObject
    let role: String
    let subrole: String?
    let title: String?
    let elementDescription: String?
    let value: String?
    let enabled: Bool
    let focused: Bool
    let supportsPress: Bool
    let valueSettable: Bool
    let focusSettable: Bool
    let secure: Bool
    let children: [AccessibilityRawNode]
    let childrenTruncated: Bool
}

@MainActor
final class ControlRequestProcessor {
    private struct HandleRecord {
        let reference: AnyObject
        let sessionID: UUID
        let observationID: UUID
        let processIdentifier: Int32?
        let bundleIdentifier: String
        let expiresAt: Date
        let role: String
        let enabled: Bool
        let supportsPress: Bool
        let valueSettable: Bool
        let focusSettable: Bool
        let secure: Bool
    }

    private let adapter: any AccessibilityAdapting
    private let now: () -> Date
    private var handles: [String: HandleRecord] = [:]

    init(adapter: any AccessibilityAdapting, now: @escaping () -> Date = Date.init) {
        self.adapter = adapter
        self.now = now
    }

    func process(_ body: ControlRequestBody) -> ControlResponseBody {
        do {
            switch body {
            case .inspect(let sessionID, let observationID, let processIdentifier, let bundleIdentifier, let applicationName):
                guard adapter.isTrusted else { return failure(.accessibilityDenied, "Accessibility permission is required.") }
                guard !Self.isSensitiveTarget(bundleIdentifier, applicationName) else {
                return failure(.sensitiveTarget, "Hira refuses this sensitive application.")
                }
                handles = handles.filter { $0.value.expiresAt > now() && $0.value.sessionID != sessionID }
                let root = try adapter.inspect(bundleIdentifier: bundleIdentifier, processIdentifier: processIdentifier)
                let (elements, truncated) = flatten(root, sessionID: sessionID, observationID: observationID,
                    processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier)
                return .snapshot(ControlSnapshot(sessionID: sessionID, observationID: observationID,
                    processIdentifier: processIdentifier, applicationName: Self.bounded(applicationName),
                    bundleIdentifier: bundleIdentifier, elements: elements, truncated: truncated))
            case .press(let sessionID, let observationID, let processIdentifier, let bundleIdentifier, let handle):
                let record = try resolve(handle, sessionID: sessionID, observationID: observationID,
                    processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier)
                guard record.enabled else { return failure(.disabledElement, "The control is disabled.") }
                guard record.supportsPress else { return failure(.unsupported, "The control does not support semantic press.") }
                guard !record.secure else { return failure(.secureElement, "Secure controls are unavailable.") }
                try adapter.press(record.reference)
                return .actionCompleted
            case .setText(let sessionID, let observationID, let processIdentifier, let bundleIdentifier, let handle, let value):
                guard value.count <= LocalControlConfiguration.maximumTextCharacters else {
                    return failure(.oversizedText, "Text exceeds the 4,000-character limit.")
                }
                let record = try resolve(handle, sessionID: sessionID, observationID: observationID,
                    processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier)
                guard record.enabled else { return failure(.disabledElement, "The control is disabled.") }
                guard !record.secure else { return failure(.secureElement, "Secure controls are unavailable.") }
                guard Self.textRoles.contains(record.role), record.valueSettable else {
                    return failure(.readOnly, "The control is not a writable text element.")
                }
                try adapter.setText(value, on: record.reference)
                return .actionCompleted
            case .focus(let sessionID, let observationID, let processIdentifier, let bundleIdentifier, let handle):
                let record = try resolve(handle, sessionID: sessionID, observationID: observationID,
                    processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier)
                guard record.enabled else { return failure(.disabledElement, "The control is disabled.") }
                guard !record.secure, record.focusSettable else { return failure(.unsupported, "The control cannot be focused semantically.") }
                try adapter.focus(record.reference)
                return .actionCompleted
            case .endSession(let sessionID):
                handles = handles.filter { $0.value.sessionID != sessionID }
                return .sessionEnded
            }
        } catch let failure as ControlProcessingError {
            return .failure(failure.failure)
        } catch let error as any ControlFailureDescribing {
            return failure(.cannotComplete, Self.bounded(error.controlFailureMessage))
        } catch {
            return failure(.cannotComplete, "The target application could not complete the Accessibility request.")
        }
    }

    private func flatten(_ root: AccessibilityRawNode, sessionID: UUID, observationID: UUID,
                         processIdentifier: Int32?,
                         bundleIdentifier: String) -> ([ControlElementSummary], Bool) {
        var output: [ControlElementSummary] = []
        var queue: [(AccessibilityRawNode, Int)] = [(root, 0)]
        var truncated = false
        while !queue.isEmpty {
            let (node, depth) = queue.removeFirst()
            if output.count >= LocalControlConfiguration.maximumElements { truncated = true; break }
            let handle = "ax-" + UUID().uuidString.lowercased()
            let secure = node.secure || node.role == "AXSecureTextField" || node.subrole == "AXSecureTextField"
            var actions: [ControlElementAction] = []
            if node.supportsPress && node.enabled && !secure { actions.append(.press) }
            if node.enabled && node.valueSettable && Self.textRoles.contains(node.role) && !secure { actions.append(.setText) }
            if node.enabled && node.focusSettable && !secure { actions.append(.focus) }
            handles[handle] = HandleRecord(reference: node.reference, sessionID: sessionID,
                observationID: observationID,
                processIdentifier: processIdentifier,
                bundleIdentifier: bundleIdentifier, expiresAt: now().addingTimeInterval(LocalControlConfiguration.handleLifetime),
                role: node.role, enabled: node.enabled, supportsPress: node.supportsPress,
                valueSettable: node.valueSettable, focusSettable: node.focusSettable, secure: secure)
            output.append(ControlElementSummary(id: handle, role: Self.bounded(node.role),
                subrole: Self.optionalBounded(node.subrole), title: Self.optionalBounded(node.title),
                elementDescription: Self.optionalBounded(node.elementDescription),
                value: secure ? nil : Self.optionalBounded(node.value), enabled: node.enabled,
                focused: node.focused, actions: actions, depth: depth))
            if depth < LocalControlConfiguration.maximumTreeDepth {
                queue.append(contentsOf: node.children.map { ($0, depth + 1) })
            } else if !node.children.isEmpty { truncated = true }
            if node.childrenTruncated { truncated = true }
        }
        return (output, truncated)
    }

    private func resolve(_ handle: String, sessionID: UUID, observationID: UUID, processIdentifier: Int32?,
                         bundleIdentifier: String) throws -> HandleRecord {
        guard handle.hasPrefix("ax-"), let record = handles[handle] else {
            throw ControlProcessingError(.unknownHandle, "The accessibility handle is unknown.")
        }
        guard record.expiresAt > now() else {
            handles.removeValue(forKey: handle)
            throw ControlProcessingError(.expiredHandle, "The accessibility handle expired.")
        }
        guard record.sessionID == sessionID else { throw ControlProcessingError(.wrongSession, "The handle belongs to another control session.") }
        guard record.observationID == observationID else {
            throw ControlProcessingError(.wrongObservation, "The handle belongs to an older observation.")
        }
        guard record.processIdentifier == processIdentifier else {
            throw ControlProcessingError(.wrongProcess, "The handle belongs to another application process.")
        }
        guard record.bundleIdentifier == bundleIdentifier else { throw ControlProcessingError(.wrongApplication, "The handle belongs to another application.") }
        return record
    }

    private func failure(_ code: ControlFailure.Code, _ message: String) -> ControlResponseBody {
        .failure(ControlFailure(code: code, message: message))
    }
    private static func bounded(_ value: String) -> String { String(value.prefix(LocalControlConfiguration.maximumFieldCharacters)) }
    private static func optionalBounded(_ value: String?) -> String? { value.map(bounded) }
    private static let textRoles = Set(["AXTextField", "AXTextArea", "AXComboBox"])
    private static func isSensitiveTarget(_ bundle: String, _ name: String) -> Bool {
        let value = (bundle + " " + name).lowercased()
        return ["keychain", "password", "1password", "bitwarden", "lastpass",
                "com.apple.securityagent", "com.apple.coreauth", "authorizationhost"].contains { value.contains($0) }
    }
}

private struct ControlProcessingError: Error {
    let failure: ControlFailure
    init(_ code: ControlFailure.Code, _ message: String) { failure = ControlFailure(code: code, message: message) }
}
