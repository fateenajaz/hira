#if DEBUG
import AppKit
import ApplicationServices
import ScreenCaptureKit
import XCTest

/// Opt-in visual inspection of a running Hira (PID in /tmp/hira-capture-target): summons it, types the
/// query from /tmp/hira-capture-query, presses Return, and captures the command window (single-window
/// capture only) at a few moments. Writes PNGs to /tmp/HiraCaptures for review.
@MainActor
final class LiveSurfaceCaptureTests: XCTestCase {
    func testCaptureRunningSurface() async throws {
        guard let raw = try? String(contentsOfFile: "/tmp/hira-capture-target", encoding: .utf8),
              let pid = pid_t(raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              NSRunningApplication(processIdentifier: pid) != nil else {
            throw XCTSkip("Write a running Hira PID to /tmp/hira-capture-target.")
        }
        let query = (try? String(contentsOfFile: "/tmp/hira-capture-query", encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "What is recursion?"
        let output = URL(fileURLWithPath: "/tmp/HiraCaptures", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        post(53); try await Task.sleep(for: .milliseconds(400))
        post(49, flags: .maskAlternate); try await Task.sleep(for: .milliseconds(400))
        type(query); try await Task.sleep(for: .milliseconds(200))
        // /tmp/hira-capture-noreturn: capture the typing state without submitting.
        if !FileManager.default.fileExists(atPath: "/tmp/hira-capture-noreturn") { post(36) }
        // Optional custom capture moments (ms after Return), e.g. "300,600,900" in /tmp/hira-capture-times.
        let moments = ((try? String(contentsOfFile: "/tmp/hira-capture-times", encoding: .utf8)) ?? "")
            .split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        let delays = moments.isEmpty ? [700, 2_500, 5_000] : moments
        for (index, delay) in delays.enumerated() {
            try await Task.sleep(for: .milliseconds(index == 0 ? delay : delay - delays[index - 1]))
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let window = content.windows.filter({ $0.owningApplication?.processID == pid && $0.windowLayer > 0 })
                .max(by: { $0.frame.height < $1.frame.height }) else { continue }
            let configuration = SCStreamConfiguration()
            configuration.width = Int(window.frame.width * 2)
            configuration.height = Int(window.frame.height * 2)
            configuration.showsCursor = false
            let image = try await SCScreenshotManager.captureImage(
                contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: configuration)
            let url = output.appendingPathComponent("surface-\(delay)ms.png")
            try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!.write(to: url)
            print("CAPTURE \(url.path) \(window.frame)")
        }
        // Accessibility tree as VoiceOver sees it (role · description · value).
        let root = AXUIElementCreateApplication(pid)
        var queue: [AXUIElement] = axChildren(root)
        while !queue.isEmpty {
            let element = queue.removeFirst()
            func attr(_ name: String) -> String {
                var value: CFTypeRef?
                AXUIElementCopyAttributeValue(element, name as CFString, &value)
                return (value as? String).map { String($0.prefix(70)) } ?? "-"
            }
            let role = attr(kAXRoleAttribute as String)
            if role != "AXGroup" || attr(kAXDescriptionAttribute as String) != "-" {
                print("AXNODE \(role) · \(attr(kAXDescriptionAttribute as String)) · \(attr(kAXValueAttribute as String))")
            }
            queue.append(contentsOf: axChildren(element))
        }
    }

    private func axChildren(_ element: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success else { return [] }
        return value as? [AXUIElement] ?? []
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

    private func post(_ code: CGKeyCode, flags: CGEventFlags = []) {
        let source = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
            event?.flags = flags
            event?.post(tap: .cghidEventTap)
        }
    }
}
#endif
