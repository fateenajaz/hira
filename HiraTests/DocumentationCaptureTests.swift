#if DEBUG
import AppKit
import ApplicationServices
import ScreenCaptureKit
import SwiftUI
import XCTest
@testable import Hira

/// Opt-in genuine app-window captures. All settings, history and files are disposable.
@MainActor
final class DocumentationCaptureTests: XCTestCase {
    func testCapturePublicDocumentation() async throws {
        guard let outputPath = ProcessInfo.processInfo.environment["HIRA_DOCUMENTATION_OUTPUT"] else {
            throw XCTSkip("Set HIRA_DOCUMENTATION_OUTPUT to capture public documentation.")
        }
        let output = URL(fileURLWithPath: outputPath, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let suite = "HiraDocumentation-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = HiraSettings(defaults: defaults)
        settings.appearance = .dark
        settings.completionBehaviour = .stayOpen
        let controller = AgentController(settings: settings)
        let command = CommandWindowController(controller: controller, settings: settings)
        defer { command.hide(); controller.dismissResult() }
        command.show()
        try await capture(command.panel, name: "hira-search", output: output)

        controller.prompt = "What is recursion? Explain briefly."
        await controller.run()
        let deadline = Date().addingTimeInterval(60)
        while controller.isBusy && Date() < deadline { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertFalse(controller.isBusy)
        XCTAssertFalse(controller.reply.isEmpty, "A real model answer is required for the capture")
        try await capture(command.panel, name: "hira-response", output: output)
        command.hide()

        let presentation = ApplicationPresentationController(showDockPreference: false)
        let preferences = AuxiliaryWindowController(title: "Hira Settings", size: NSSize(width: 760, height: 520),
            visibilityChanged: { presentation.settingsVisibilityChanged($0) }) {
            AnyView(HiraSettingsView(settings: settings, controller: controller))
        }
        preferences.show()
        let settingsWindow = try XCTUnwrap(preferences.nsWindow)
        settingsWindow.appearance = NSAppearance(named: .darkAqua)
        defer { settingsWindow.close() }
        try await capture(settingsWindow, name: "hira-settings", output: output)
        settingsWindow.close()

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("HiraDocumentation-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let permission = RuntimePermission.universal(home: root, recoveryRoot: root.appendingPathComponent(".hira-recovery"))
        try Data("Synthetic demonstration notes.\n".utf8).write(to: root.appendingPathComponent("notes.txt"))
        let prepared = try await controller.runtime.transactions.prepare(
            .move(source: "notes.txt", destination: "archived-notes.txt"), permission: permission)
        _ = try await controller.runtime.transactions.execute(prepared)
        let history = AuxiliaryWindowController(title: "Hira History", size: NSSize(width: 720, height: 520),
            visibilityChanged: { presentation.historyVisibilityChanged($0) }) {
            AnyView(HistoryView(controller: controller))
        }
        history.show()
        let historyWindow = try XCTUnwrap(history.nsWindow)
        historyWindow.appearance = NSAppearance(named: .darkAqua)
        defer { historyWindow.close() }
        try await Task.sleep(for: .seconds(1))
        try expandHistory(window: historyWindow)
        try await capture(historyWindow, name: "hira-history", output: output)
    }

    private func expandHistory(window: NSWindow) throws {
        let app = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
        func children(_ element: AXUIElement, attribute: String = kAXChildrenAttribute as String) -> [AXUIElement] {
            var value: CFTypeRef?
            AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
            return value as? [AXUIElement] ?? []
        }
        let windows = children(app, attribute: kAXWindowsAttribute as String)
        let target = try XCTUnwrap(windows.first { element in
            var title: CFTypeRef?
            AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &title)
            return title as? String == window.title
        })
        var queue = children(target)
        while !queue.isEmpty {
            let element = queue.removeFirst()
            var role: CFTypeRef?
            AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
            if role as? String == kAXDisclosureTriangleRole as String {
                XCTAssertEqual(AXUIElementPerformAction(element, kAXPressAction as CFString), .success)
                return
            }
            queue.append(contentsOf: children(element))
        }
        XCTFail("History transaction disclosure was not accessible")
    }

    private func capture(_ window: NSWindow, name: String, output: URL) async throws {
        try await Task.sleep(for: .seconds(1))
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let target = try XCTUnwrap(content.windows.first { $0.windowID == CGWindowID(window.windowNumber) })
        let configuration = SCStreamConfiguration()
        configuration.width = Int(target.frame.width * 2)
        configuration.height = Int(target.frame.height * 2)
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        let image = try await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(desktopIndependentWindow: target), configuration: configuration)
        let data = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        try data.write(to: output.appendingPathComponent(name + ".png"))
    }
}
#endif
