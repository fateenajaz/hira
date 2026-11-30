import AppKit
@preconcurrency import ApplicationServices
import Foundation
import os

@MainActor
final class SystemAccessibilityPermissionProvider: AccessibilityPermissionProviding {
    private let log = OSLog(subsystem: "com.fateen.Hira", category: "accessibility-onboarding")

    func isTrusted() throws -> Bool { AXIsProcessTrusted() }

    func requestPrompt() throws {
        let bundleIdentifier = Bundle.main.bundleIdentifier ?? "missing"
        let bundlePath = Bundle.main.bundleURL.path
        let processIdentifier = ProcessInfo.processInfo.processIdentifier
        let trustedBefore = AXIsProcessTrusted()
#if DEBUG
        os_log(.info, log: log,
               "AX prompt request BEFORE bundle=%{public}s path=%{public}s pid=%{public}d trusted=%{public}s",
               bundleIdentifier, bundlePath, processIdentifier, trustedBefore.description)
#endif
        let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [promptKey: kCFBooleanTrue!] as CFDictionary
        let requestResult = AXIsProcessTrustedWithOptions(options)
        let trustedAfter = AXIsProcessTrusted()
#if DEBUG
        os_log(.info, log: log,
               "AX prompt request AFTER bundle=%{public}s path=%{public}s pid=%{public}d result=%{public}s trusted=%{public}s promptCFBoolean=true",
               bundleIdentifier, bundlePath, processIdentifier, requestResult.description, trustedAfter.description)
#endif
    }
}

@MainActor
final class AXAccessibilityAdapter: AccessibilityAdapting {
    var isTrusted: Bool { AXIsProcessTrusted() }

    func inspect(bundleIdentifier: String, processIdentifier: Int32?) throws -> AccessibilityRawNode {
        guard isTrusted else { throw AXControlError.apiDisabled }
        guard let app = NSWorkspace.shared.runningApplications.first(where: {
            $0.bundleIdentifier == bundleIdentifier && !$0.isTerminated && $0.activationPolicy == .regular
                && (processIdentifier == nil || $0.processIdentifier == processIdentifier)
        }) else { throw AXControlError.targetUnavailable }
        let application = AXUIElementCreateApplication(app.processIdentifier)
        // An approved target can lose focus as Hira comes forward for review. Prefer its first
        // real window before falling back to the application tree, whose menu hierarchy can
        // otherwise consume the bounded observation before content controls are reached.
        let root = (try? elementAttribute(application, kAXFocusedWindowAttribute))
            ?? arrayAttribute(application, kAXWindowsAttribute).first
            ?? application
        var     visited = Set<CFHashCode>()
        var count = 0
        return try node(for: root, depth: 0, visited: &visited, count: &count)
    }

    func press(_ reference: AnyObject) throws { try check(AXUIElementPerformAction(reference as! AXUIElement, kAXPressAction as CFString)) }
    func setText(_ value: String, on reference: AnyObject) throws {
        try check(AXUIElementSetAttributeValue(reference as! AXUIElement, kAXValueAttribute as CFString, value as CFTypeRef))
    }
    func focus(_ reference: AnyObject) throws {
        try check(AXUIElementSetAttributeValue(reference as! AXUIElement, kAXFocusedAttribute as CFString, kCFBooleanTrue))
    }

    private func node(for element: AXUIElement, depth: Int, visited: inout Set<CFHashCode>,
                      count: inout Int) throws -> AccessibilityRawNode {
        let identity = CFHash(element)
        if visited.contains(identity) || count >= LocalControlConfiguration.maximumElements {
            return emptyNode(element)
        }
        visited.insert(identity)
        count += 1
        let role = stringAttribute(element, kAXRoleAttribute) ?? "AXUnknown"
        let subrole = stringAttribute(element, kAXSubroleAttribute)
        let secure = role == "AXSecureTextField" || subrole == kAXSecureTextFieldSubrole as String
        let actions = actionNames(element)
        let childElements = arrayAttribute(element, kAXChildrenAttribute)
        let children: [AccessibilityRawNode]
        if depth < LocalControlConfiguration.maximumTreeDepth, count < LocalControlConfiguration.maximumElements {
            children = childElements.prefix(LocalControlConfiguration.maximumElements - count).compactMap {
                try? node(for: $0, depth: depth + 1, visited: &visited, count: &count)
            }
        } else { children = [] }
        return AccessibilityRawNode(reference: element, role: role, subrole: subrole,
            title: stringAttribute(element, kAXTitleAttribute),
            elementDescription: stringAttribute(element, kAXDescriptionAttribute),
            value: secure ? nil : shortValue(element), enabled: boolAttribute(element, kAXEnabledAttribute) ?? true,
            focused: boolAttribute(element, kAXFocusedAttribute) ?? false,
            supportsPress: actions.contains(kAXPressAction as String),
            valueSettable: isSettable(element, kAXValueAttribute), focusSettable: isSettable(element, kAXFocusedAttribute),
            secure: secure, children: children,
            childrenTruncated: childElements.count > children.count || (depth >= LocalControlConfiguration.maximumTreeDepth && !childElements.isEmpty))
    }

    private func emptyNode(_ element: AXUIElement) -> AccessibilityRawNode {
        AccessibilityRawNode(reference: element, role: "AXUnknown", subrole: nil, title: nil,
            elementDescription: nil, value: nil, enabled: false, focused: false,
            supportsPress: false, valueSettable: false, focusSettable: false, secure: false, children: [], childrenTruncated: true)
    }
    private func stringAttribute(_ element: AXUIElement, _ name: String) -> String? {
        guard let value = try? attribute(element, name as CFString) else { return nil }
        return value as? String
    }
    private func shortValue(_ element: AXUIElement) -> String? {
        guard let value = try? attribute(element, kAXValueAttribute as CFString) else { return nil }
        if let text = value as? String { return String(text.prefix(LocalControlConfiguration.maximumFieldCharacters)) }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }
    private func boolAttribute(_ element: AXUIElement, _ name: String) -> Bool? {
        (try? attribute(element, name as CFString)) as? Bool
    }
    private func arrayAttribute(_ element: AXUIElement, _ name: String) -> [AXUIElement] {
        (try? attribute(element, name as CFString)) as? [AXUIElement] ?? []
    }
    private func elementAttribute(_ element: AXUIElement, _ name: String) throws -> AXUIElement {
        let value = try attribute(element, name as CFString)
        guard CFGetTypeID(value) == AXUIElementGetTypeID() else { throw AXControlError.invalidElement }
        return unsafeBitCast(value, to: AXUIElement.self)
    }
    private func attribute(_ element: AXUIElement, _ name: CFString) throws -> CFTypeRef {
        var value: CFTypeRef?
        try check(AXUIElementCopyAttributeValue(element, name, &value))
        guard let value else { throw AXControlError.invalidElement }
        return value
    }
    private func actionNames(_ element: AXUIElement) -> [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(element, &names) == .success else { return [] }
        return names as? [String] ?? []
    }
    private func isSettable(_ element: AXUIElement, _ name: String) -> Bool {
        var settable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, name as CFString, &settable) == .success && settable.boolValue
    }
    private func check(_ error: AXError) throws {
        guard error == .success else { throw AXControlError(error) }
    }
}

private enum AXControlError: ControlFailureDescribing {
    case apiDisabled, invalidElement, targetUnavailable, cannotComplete, unsupported, other(AXError)

    var controlFailureMessage: String {
        switch self {
        case .apiDisabled:
            "Accessibility access is no longer available. Open Hira and confirm it is granted."
        case .invalidElement:
            "Hira could not interact with this control because the application stopped exposing it. Try again."
        case .targetUnavailable:
            "The target application is no longer running."
        case .cannotComplete:
            "The application could not complete this Accessibility action. Bring it forward and try again."
        case .unsupported:
            "This control no longer supports the requested Accessibility action."
        case .other:
            "The application returned an unexpected Accessibility error. Try again."
        }
    }

    init(_ error: AXError) {
        switch error {
        case .apiDisabled: self = .apiDisabled
        case .invalidUIElement: self = .invalidElement
        case .cannotComplete: self = .cannotComplete
        case .actionUnsupported, .notImplemented: self = .unsupported
        default: self = .other(error)
        }
    }
}
