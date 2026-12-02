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
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("HiraDocumentation-" + UUID().uuidString)
        let downloads = root.appendingPathComponent("Downloads")
        let receipts = root.appendingPathComponent("Receipts")
        let names = ["Train-ticket.pdf", "Hotel-invoice.pdf", "Lunch-receipt.pdf"]
        let files = FileManager.default
        try files.createDirectory(at: downloads, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        try files.createDirectory(at: receipts, withIntermediateDirectories: true)
        for name in names { try Data(name.utf8).write(to: downloads.appendingPathComponent(name)) }
        try Data("Trip".utf8).write(to: downloads.appendingPathComponent("Trip-notes.txt"))
        settings.filesystemAccessMode = .restricted
        let controller = AgentController(settings: settings, initialRestrictedPermissions: [RuntimePermission(root: root, mode: .restricted)])
        let command = CommandWindowController(controller: controller, settings: settings)
        defer { command.hide(); controller.dismissResult() }
        command.show()
        try await capture(command.panel, name: "hira-search", output: output)

        func submit(_ query: String) async throws {
            controller.prompt = query
            await controller.run()
            let deadline = Date().addingTimeInterval(60)
            while controller.isBusy && Date() < deadline { try await Task.sleep(for: .milliseconds(100)) }
            XCTAssertFalse(controller.isBusy)
            XCTAssertNil(controller.errorMessage)
        }
        try await submit("Move all PDFs from Downloads into Receipts")
        for name in names {
            XCTAssertEqual(try Data(contentsOf: receipts.appendingPathComponent(name)), Data(name.utf8))
            XCTAssertFalse(files.fileExists(atPath: downloads.appendingPathComponent(name).path))
        }
        XCTAssertTrue(files.fileExists(atPath: downloads.appendingPathComponent("Trip-notes.txt").path))
        try await capture(command.panel, name: "hira-response", output: output)
        let compactHeight = command.panel.frame.height
        try await submit("Undo that")
        for name in names {
            XCTAssertEqual(try Data(contentsOf: downloads.appendingPathComponent(name)), Data(name.utf8))
            XCTAssertFalse(files.fileExists(atPath: receipts.appendingPathComponent(name).path))
        }
        XCTAssertEqual(command.panel.frame.height, compactHeight, accuracy: 1)
        command.focus.expanded = true
        try await capture(command.panel, name: "hira-conversation", output: output)
        if let path = ProcessInfo.processInfo.environment["HIRA_DOCUMENTATION_FIXTURE"] {
            let url = URL(fileURLWithPath: path)
            let id = try XCTUnwrap(Bundle(url: url)?.bundleIdentifier)
            XCTAssertEqual(id, "com.fateen.HiraAcceptanceFixture")
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: id)
            guard running.isEmpty else { throw XCTSkip("The disposable fixture is already running.") }
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            let fixture = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
            defer { if !fixture.isTerminated { fixture.terminate() } }
            try await submit("Close Hira Acceptance Fixture")
            XCTAssertEqual(controller.reply, "Quit Hira Acceptance Fixture.")
            XCTAssertTrue(fixture.isTerminated)
        }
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

        settings.chatProvider = .local
        let providers = AuxiliaryWindowController(title: "Hira Settings", size: NSSize(width: 760, height: 520),
            visibilityChanged: { _ in }) {
            AnyView(HiraSettingsView(settings: settings, controller: controller, selectedTab: 4))
        }
        providers.show()
        let providerWindow = try XCTUnwrap(providers.nsWindow)
        providerWindow.appearance = NSAppearance(named: .darkAqua)
        try await capture(providerWindow, name: "hira-providers", output: output)
        providerWindow.close()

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
        if !window.isVisible { window.orderFrontRegardless(); try await Task.sleep(for: .milliseconds(250)) }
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
