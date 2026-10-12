#if DEBUG
import AppKit
import ApplicationServices
import XCTest

/// Opt-in live check of the real summon experience on a running Hira (PID in /tmp/hira-typing-target):
/// Option-Space → real keystrokes reach the field → Hira's menus never replace the user's menu bar →
/// the user's app stays frontmost. Posted as real key events; read back through accessibility.
@MainActor
final class LiveSummonTypingTests: XCTestCase {
    func testSummonedPanelReceivesTypingWithoutMenuTakeover() async throws {
        guard let raw = try? String(contentsOfFile: "/tmp/hira-typing-target", encoding: .utf8),
              let pid = pid_t(raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              let app = NSRunningApplication(processIdentifier: pid), app.bundleIdentifier == "com.fateen.Hira" else {
            throw XCTSkip("Write a running Hira PID to /tmp/hira-typing-target.")
        }
        guard AXIsProcessTrusted() else { throw XCTSkip("The test host needs Accessibility.") }
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 2)
        let frontBefore = NSWorkspace.shared.frontmostApplication

        for attempt in 1...3 {
            postKey(53)                                        // make sure it starts hidden
            try await Task.sleep(for: .milliseconds(500))
            postKey(49, flags: .maskAlternate)                 // Option-Space
            try await Task.sleep(for: .milliseconds(500))
            let probe = "hira\(attempt)"
            type(probe)
            try await Task.sleep(for: .milliseconds(400))
            let value = fieldValue(root)
            let menuOwner = NSWorkspace.shared.menuBarOwningApplication
            let front = NSWorkspace.shared.frontmostApplication
            print("TYPING attempt \(attempt): field=\"\(value ?? "nil")\" menu-bar-owner=\(menuOwner?.localizedName ?? "?") frontmost=\(front?.localizedName ?? "?") (before: \(frontBefore?.localizedName ?? "?"))")
            XCTAssertEqual(value, probe, "Typed keystrokes reach Hira's field")
            XCTAssertNotEqual(menuOwner?.processIdentifier, pid, "Hira's menus never replace the user's menu bar")
            XCTAssertNotEqual(front?.processIdentifier, pid, "The user's app stays frontmost")
            // Clear the probe text for the next attempt.
            for _ in probe { postKey(51) }
        }
        postKey(53)
    }

    private func type(_ text: String) {
        let source = CGEventSource(stateID: .hidSystemState)
        for character in text {
            let units = Array(String(character).utf16)
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                event?.post(tap: .cghidEventTap)
            }
            usleep(3_000)
        }
    }

    private func postKey(_ code: CGKeyCode, flags: CGEventFlags = []) {
        let source = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
            event?.flags = flags
            event?.post(tap: .cghidEventTap)
        }
    }

    private func children(_ element: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success else { return [] }
        return value as? [AXUIElement] ?? []
    }

    private func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private func fieldValue(_ root: AXUIElement) -> String? {
        var queue = children(root)
        while !queue.isEmpty {
            let next = queue.removeFirst()
            if (attribute(next, kAXRoleAttribute as String) as? String) == kAXTextFieldRole as String {
                return attribute(next, kAXValueAttribute as String) as? String
            }
            queue.append(contentsOf: children(next))
        }
        return nil
    }

}
#endif
