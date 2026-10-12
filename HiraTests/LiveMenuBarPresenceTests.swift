#if DEBUG
import AppKit
import ApplicationServices
import XCTest

/// Opt-in live check of a real, separately launched Hira: the status item is present in the menu bar,
/// Hira is an accessory (no Dock icon, no menu-bar takeover), pressing the item toggles Search or Ask,
/// and there is only ever one command panel. Write the running Hira's PID to /tmp/hira-menubar-target.
@MainActor
final class LiveMenuBarPresenceTests: XCTestCase {
    func testRunningHiraLivesInTheMenuBar() async throws {
        guard let raw = try? String(contentsOfFile: "/tmp/hira-menubar-target", encoding: .utf8),
              let pid = pid_t(raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              let app = NSRunningApplication(processIdentifier: pid), app.bundleIdentifier == "com.fateen.Hira" else {
            throw XCTSkip("Write a running Hira PID to /tmp/hira-menubar-target.")
        }
        guard AXIsProcessTrusted() else { throw XCTSkip("The test host needs Accessibility.") }
        XCTAssertEqual(app.activationPolicy, .accessory, "No Dock icon and no menu-bar takeover by default")

        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 2)
        var extras: CFTypeRef?
        XCTAssertEqual(AXUIElementCopyAttributeValue(root, "AXExtrasMenuBar" as CFString, &extras), .success,
                       "Hira exposes a menu-bar extra")
        let items = children(extras as! AXUIElement)
        XCTAssertEqual(items.count, 1, "Exactly one Hira status item")
        let item = try XCTUnwrap(items.first)
        var sizeValue: CFTypeRef?
        AXUIElementCopyAttributeValue(item, kAXSizeAttribute as CFString, &sizeValue)
        var size = CGSize.zero
        if let sizeValue { AXValueGetValue(sizeValue as! AXValue, .cgSize, &size) }
        XCTAssertGreaterThan(size.width, 10, "Status item has a real size in the menu bar")
        XCTAssertLessThanOrEqual(size.width, 40, "Standard square status item, not a text item")

        let panelsBefore = commandPanels(root)
        XCTAssertEqual(panelsBefore, 1, "One command panel on screen after launch")
        AXUIElementPerformAction(item, kAXPressAction as CFString)          // left-click equivalent: toggle
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(commandPanels(root), 0, "Clicking the orb hides Search or Ask")
        AXUIElementPerformAction(item, kAXPressAction as CFString)
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(commandPanels(root), 1, "Clicking again shows the same single panel")
        XCTAssertNotEqual(NSWorkspace.shared.menuBarOwningApplication?.processIdentifier, pid,
                          "Showing Search or Ask never replaces the user's menu bar with Hira's menus")
        print("MENUBAR status item \(Int(size.width))x\(Int(size.height)); policy accessory; panels toggled 1→0→1")
    }

    private func children(_ element: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success else { return [] }
        return value as? [AXUIElement] ?? []
    }

    private func commandPanels(_ root: AXUIElement) -> Int {
        children(root).filter { window in
            var role: CFTypeRef?
            AXUIElementCopyAttributeValue(window, kAXRoleAttribute as CFString, &role)
            guard (role as? String) == kAXWindowRole as String else { return false }
            var queue = children(window)
            while !queue.isEmpty {
                let next = queue.removeFirst()
                var childRole: CFTypeRef?
                AXUIElementCopyAttributeValue(next, kAXRoleAttribute as CFString, &childRole)
                if (childRole as? String) == kAXTextFieldRole as String { return true }
                queue.append(contentsOf: children(next))
            }
            return false
        }.count
    }
}
#endif
