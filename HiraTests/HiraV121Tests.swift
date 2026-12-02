import AVFoundation
import AppKit
import XCTest
@testable import Hira

/// v1.2.1: Siri-style command surface geometry, window architecture, and idle chrome.
@MainActor
final class HiraV121CommandSurfaceTests: XCTestCase {
    func testIdlePresentationRules() {
        XCTAssertEqual(CommandSurfaceLayout.placeholder, "Ask Hira")
        XCTAssertEqual(CommandSurfaceLayout.accessibilityLabel, "Ask Hira")
        XCTAssertFalse(CommandSurfaceLayout.showsResultSurface(state: .idle, hasInlineRequest: false))
        for state in [CommandWindowState.planning, .review, .running, .highRisk, .completed, .failed, .cancelled] {
            XCTAssertTrue(CommandSurfaceLayout.showsResultSurface(state: state, hasInlineRequest: false), "\(state)")
        }
        XCTAssertTrue(CommandSurfaceLayout.showsResultSurface(state: .idle, hasInlineRequest: true))
        XCTAssertEqual(CommandSurfaceLayout.idleWindowHeight,
                       CommandSurfaceLayout.capsuleHeight + 2 * CommandSurfaceLayout.shadowMargin)
        // v1.2.2: height, type, and insets follow the measured Siri reference (86 pt, 22 pt type).
        XCTAssertEqual(CommandSurfaceLayout.capsuleHeight, 86)
        XCTAssertEqual(CommandSurfaceLayout.capsuleFontSize, 22)
        XCTAssertGreaterThanOrEqual(CommandSurfaceLayout.shadowMargin,
            CommandSurfaceLayout.shadowRadius + CommandSurfaceLayout.shadowYOffset, "Shadow must not clip")
        XCTAssertLessThanOrEqual(CommandSurfaceLayout.shadowMargin, 20, "Keep the invisible host region small")
        XCTAssertLessThanOrEqual(CommandSurfaceLayout.resultGap, 16, "Small gap between capsule and results")
    }

    func testCapsuleWidthMatchesSiriProportions() {
        // v1.2.3: the measured Siri reference is ~520 x 86 pt (about 6:1); never desktop-wide.
        for visible in [CGFloat(1280), 1728, 2560, 5120] {
            XCTAssertEqual(CommandSurfaceLayout.capsuleWidth(forVisibleWidth: visible), 520, "\(visible)")
        }
        XCTAssertEqual(CommandSurfaceLayout.windowWidth(forVisibleWidth: 1728), 552, "Host = capsule + 16 pt margins")
        XCTAssertEqual(CommandSurfaceLayout.idleWindowHeight, 118)
        let ratio = CommandSurfaceLayout.preferredWidth / CommandSurfaceLayout.capsuleHeight
        XCTAssert((5.5...6.5).contains(ratio), "Siri ratio, got \(ratio)")
        XCTAssertLessThanOrEqual(CommandSurfaceLayout.maximumWidth, 600)
        // Unusually small screens shrink safely inside the visible frame.
        XCTAssertEqual(CommandSurfaceLayout.capsuleWidth(forVisibleWidth: 480), 432)
        XCTAssertLessThanOrEqual(CommandSurfaceLayout.windowWidth(forVisibleWidth: 480), 480)
    }

    func testPlacementIsCentredInUpperRegionAndExpandsDownward() {
        let visible = CGRect(x: 0, y: 0, width: 1728, height: 1080)
        let size = CGSize(width: 552, height: CommandSurfaceLayout.idleWindowHeight)
        let frame = CommandSurfaceLayout.frame(for: size, in: visible)
        XCTAssertEqual(frame.midX, visible.midX, accuracy: 1)
        XCTAssertLessThan(frame.maxY, visible.maxY - 100, "Not at the extreme top")
        XCTAssertGreaterThan(frame.minY, visible.midY, "Upper region of the display")

        let expanded = CommandSurfaceLayout.topAnchoredFrame(from: frame, to: CGSize(width: 552, height: 420))
        XCTAssertEqual(expanded.maxY, frame.maxY, "Top edge stays fixed")
        XCTAssertEqual(expanded.midX, frame.midX)
        XCTAssertEqual(CommandSurfaceLayout.topAnchoredFrame(from: expanded, to: size), frame, "Shrinks back")
    }

    func testDisplaySelectionPrefersPointerThenLastScreen() {
        let left = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let right = CGRect(x: 1728, y: 0, width: 2560, height: 1440)
        XCTAssertEqual(CommandSurfaceLayout.targetScreenIndex(pointer: CGPoint(x: 2000, y: 500),
            screenFrames: [left, right], lastUsed: left), 1)
        XCTAssertEqual(CommandSurfaceLayout.targetScreenIndex(pointer: CGPoint(x: -50, y: -50),
            screenFrames: [left, right], lastUsed: right), 1)
        XCTAssertEqual(CommandSurfaceLayout.targetScreenIndex(pointer: CGPoint(x: -50, y: -50),
            screenFrames: [left, right], lastUsed: nil), 0)
        XCTAssertNil(CommandSurfaceLayout.targetScreenIndex(pointer: .zero, screenFrames: [], lastUsed: nil))
    }

    func testPanelIsTransparentBorderlessAndNotAboveSystemUI() {
        let panel = CommandPanel()
        XCTAssertFalse(panel.isOpaque)
        XCTAssertEqual(panel.backgroundColor, .clear)
        XCTAssertFalse(panel.hasShadow, "A window shadow would outline the whole transparent rectangle")
        XCTAssertTrue(panel.styleMask.contains(.borderless))
        XCTAssertFalse(panel.styleMask.contains(.titled))
        XCTAssertNil(panel.standardWindowButton(.closeButton))
        XCTAssertNil(panel.toolbar)
        XCTAssertTrue(panel.canBecomeKey, "The text field must receive focus without a click")
        XCTAssertEqual(panel.level, .floating)
        XCTAssertLessThan(panel.level.rawValue, NSWindow.Level.modalPanel.rawValue)
        XCTAssertTrue(panel.collectionBehavior.contains(.fullScreenAuxiliary))
    }

    func testIdleWindowHugsCapsuleAndContainsOnlyTheInputField() throws {
        let window = CommandWindowController(controller: HiraAppModel.shared.controller,
                                             settings: HiraAppModel.shared.settings)
        window.panel.alphaValue = 0
        defer { window.panel.orderOut(nil) }
        window.show()
        try waitForLayout(window)

        XCTAssertEqual(window.panel.frame.height, CommandSurfaceLayout.idleWindowHeight, accuracy: 1)
        XCTAssertEqual(window.panel.frame.width,
            CommandSurfaceLayout.windowWidth(forVisibleWidth: window.panel.screen?.visibleFrame.width ?? 1440),
            accuracy: 1)

        // AppKit view tree: exactly one editable field, carrying the Siri placeholder.
        let fields = allSubviews(of: try XCTUnwrap(window.panel.contentView))
            .compactMap { $0 as? NSTextField }.filter(\.isEditable)
        XCTAssertEqual(fields.count, 1)
        // The styled Siri placeholder is carried as an attributed placeholder.
        XCTAssertEqual(fields.first.flatMap { $0.placeholderString ?? $0.placeholderAttributedString?.string },
                       CommandSurfaceLayout.placeholder)

        // Real accessibility tree, queried as VoiceOver would. SwiftUI draws buttons and images
        // itself, so only this tree can prove the idle bar has no icon, history, or settings control.
        guard AXIsProcessTrusted() else { throw XCTSkip("The test host needs Accessibility to inspect its AX tree.") }
        let nodes = try axTree(ofWindowTitled: "Hira")
        XCTAssertFalse(nodes.contains { $0.role == kAXButtonRole as String }, "No buttons in the idle bar: \(nodes)")
        XCTAssertFalse(nodes.contains { $0.role == kAXImageRole as String }, "No Hira icon in the idle bar: \(nodes)")
        let axFields = nodes.filter { $0.role == kAXTextFieldRole as String }
        XCTAssertEqual(axFields.count, 1, "\(nodes)")
        XCTAssertEqual(axFields.first?.label, CommandSurfaceLayout.accessibilityLabel)
    }

    func testInlineErrorExpandsBelowCapsuleAndDismissShrinksBack() async throws {
        let controller = HiraAppModel.shared.controller
        guard controller.modelAvailable else { throw XCTSkip("A real routine error path needs the model gate open.") }
        let window = CommandWindowController(controller: controller, settings: HiraAppModel.shared.settings)
        window.panel.alphaValue = 0
        defer { window.panel.orderOut(nil); controller.prompt = ""; controller.dismissResult() }
        window.show()
        try waitForLayout(window)
        let idle = window.panel.frame

        // A real routine failure (over-long request) must render inline, not as a modal alert.
        controller.prompt = String(repeating: "a", count: ModelContextLimits.promptCharacters + 1)
        await controller.run()
        XCTAssertNotNil(controller.errorMessage)
        try waitForLayout(window) { $0.panel.frame.height > idle.height + 20 }
        XCTAssertEqual(window.panel.frame.maxY, idle.maxY, accuracy: 1, "Result surface expands downward")
        if AXIsProcessTrusted() {
            // Positive control for the idle-bar AX assertions: the same walk does see real buttons.
            let nodes = try axTree(ofWindowTitled: "Hira")
            XCTAssertTrue(nodes.contains { $0.role == kAXButtonRole as String && $0.label == "Dismiss" }, "\(nodes)")
        }
        XCTAssertTrue(window.panel.sheets.isEmpty)
        XCTAssertFalse(NSApp.windows.contains { $0.isVisible && $0.className.contains("Alert") })

        let compact = window.panel.frame
        window.focus.expanded = true
        try waitForLayout(window) { $0.panel.frame.height > compact.height + 60 }
        XCTAssertGreaterThanOrEqual(window.panel.frame.width, compact.width)
        window.focus.expanded = false
        try waitForLayout(window) { abs($0.panel.frame.height - compact.height) < 1 && $0.panel.frame.width == compact.width }

        controller.dismissResult()
        try waitForLayout(window) { abs($0.panel.frame.height - CommandSurfaceLayout.idleWindowHeight) < 1 }
        XCTAssertEqual(window.panel.frame, idle)
    }

    func testDictationStartsIdleAndFitsCapsule() {
        XCTAssertEqual(VoiceInput().phase, .idle)
        XCTAssertLessThanOrEqual(CommandSurfaceLayout.microphoneSize, CommandSurfaceLayout.capsuleHeight * 0.3)
    }

    func testVoiceLevelUsesAudioAndCancelledStartStaysIdle() async throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8))
        buffer.frameLength = 8
        let samples = try XCTUnwrap(buffer.floatChannelData?[0])
        for index in 0..<8 { samples[index] = 0 }
        XCTAssertEqual(VoiceInput.level(for: buffer), 0)
        for index in 0..<8 { samples[index] = 0.125 }
        XCTAssertEqual(VoiceInput.level(for: buffer), 0.5, accuracy: 0.001)
        let voice = VoiceInput()
        voice.start { _ in XCTFail("Cancelled dictation produced text") }
        voice.cancel()
        await Task.yield()
        XCTAssertEqual(voice.phase, .idle)
        XCTAssertEqual(voice.level, 0)
    }

    func testCapsuleGlassIsStaticSoHoverCannotCostIdleCPU() {
        XCTAssertFalse(CommandSurfaceLayout.glassIsInteractive,
            "Interactive glass kept animating under a resting pointer (measured mean 4.9% CPU)")
    }

    func testPanelTransparencyPersistsAndExpandedWidthFitsTheScreen() throws {
        let suite = "Hira.AppearanceTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = HiraSettings(defaults: defaults)
        XCTAssertEqual(settings.panelTransparency, 0.45)
        settings.panelTransparency = 0
        XCTAssertEqual(HiraSettings(defaults: defaults).panelTransparency, 0)
        settings.panelTransparency = 0.75
        XCTAssertEqual(HiraSettings(defaults: defaults).panelTransparency, 0.75)
        XCTAssertGreaterThan(CommandSurfaceLayout.windowWidth(forVisibleWidth: 1200, expanded: true),
                             CommandSurfaceLayout.windowWidth(forVisibleWidth: 1200))
        XCTAssertLessThan(CommandSurfaceLayout.windowWidth(forVisibleWidth: 500, expanded: true), 500)
    }

    func testExactlyOnePrimaryCommandWindow() {
        let model = HiraAppModel.shared
        XCTAssertTrue(model.commandWindow === model.commandWindow)
        model.commandWindow.panel.alphaValue = 0
        defer { model.commandWindow.panel.orderOut(nil) }
        model.summon()
        model.summon()
        model.commandWindow.toggle()   // key and visible: hides
        model.summon()
        let visible = NSApp.windows.filter { $0 is CommandPanel && $0.isVisible }
        XCTAssertEqual(visible.count, 1, "Re-invoking Hira must reuse the one command window")
        XCTAssertTrue(visible.first === model.commandWindow.panel)
    }

    func testOutsideClicksDismissPanelAndInsideClicksKeepItOpen() throws {
        let window = CommandWindowController(controller: HiraAppModel.shared.controller, settings: HiraAppModel.shared.settings)
        window.panel.alphaValue = 0
        defer { window.hide() }
        window.show()
        try waitForLayout(window)
        let frame = window.panel.frame
        let center = CGPoint(x: frame.midX, y: frame.midY)
        window.dismissForClick(in: window.panel, at: center)
        XCTAssertTrue(window.isVisible)
        window.dismissForClick(in: window.panel, at: CGPoint(x: frame.minX + 18, y: frame.minY + 18))
        XCTAssertFalse(window.isVisible, "The transparent corner is outside the search capsule")
        window.show()
        window.dismissForClick(in: nil, at: center)
        XCTAssertFalse(window.isVisible, "A click delivered to another app dismisses the panel")
    }

    func testEscapeHidesCommandWindowAndClearsFinishedResult() throws {
        let window = CommandWindowController(controller: HiraAppModel.shared.controller,
                                             settings: HiraAppModel.shared.settings)
        window.panel.alphaValue = 0
        window.show()
        XCTAssertTrue(window.isVisible)
        window.panel.cancelOperation(nil)
        XCTAssertFalse(window.isVisible)
        XCTAssertNil(HiraAppModel.shared.controller.taskOrchestrator.activePlan)
    }

    func testSettingsShortcutIsInTheAppMenuNotTheCommandBar() {
        let items = NSApp.mainMenu?.items.flatMap { $0.submenu?.items ?? [] } ?? []
        XCTAssertTrue(items.contains { $0.keyEquivalent == "," && $0.keyEquivalentModifierMask.contains(.command) },
                      "Cmd+, must open Settings from the Hira menu")
        XCTAssertTrue(items.contains { $0.keyEquivalent.lowercased() == "h"
            && $0.keyEquivalentModifierMask.contains([.command, .shift]) }, "History remains on Cmd+Shift+H")
    }

    // MARK: Helpers

    private func waitForLayout(_ window: CommandWindowController,
                               until condition: ((CommandWindowController) -> Bool)? = nil) throws {
        let deadline = Date().addingTimeInterval(3)
        repeat {
            window.panel.contentView?.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            if condition?(window) ?? (abs(window.panel.frame.height - CommandSurfaceLayout.idleWindowHeight) < 1) {
                return
            }
        } while Date() < deadline
        if let condition { XCTAssertTrue(condition(window), "Window never reached the expected layout") }
    }

    private func allSubviews(of view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap { allSubviews(of: $0) }
    }

    private struct AXNode: CustomStringConvertible {
        let role: String?, label: String?
        var description: String { "\(role ?? "?"):\(label ?? "")" }
    }

    /// Walks this process's own accessibility tree through the AX API on a background thread while
    /// the main run loop keeps servicing the requests (a main-thread self-query would deadlock).
    private func axTree(ofWindowTitled title: String) throws -> [AXNode] {
        final class Box: @unchecked Sendable { var nodes: [AXNode]? }
        let box = Box()
        let pid = ProcessInfo.processInfo.processIdentifier
        let thread = Thread {
            func string(_ element: AXUIElement, _ attribute: String) -> String? {
                var value: CFTypeRef?
                return AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success ? value as? String : nil
            }
            func children(_ element: AXUIElement) -> [AXUIElement] {
                var value: CFTypeRef?
                guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success
                else { return [] }
                return value as? [AXUIElement] ?? []
            }
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 2)
            let windows = children(app).filter { string($0, kAXRoleAttribute as String) == kAXWindowRole as String }
            guard let window = windows.first(where: {
                string($0, kAXTitleAttribute as String) == title || string($0, kAXDescriptionAttribute as String) == title
            }) ?? windows.first else { box.nodes = []; return }
            var result: [AXNode] = [], queue = children(window)
            while !queue.isEmpty, result.count < 200 {
                let element = queue.removeFirst()
                result.append(AXNode(role: string(element, kAXRoleAttribute as String),
                    label: string(element, kAXDescriptionAttribute as String) ?? string(element, kAXTitleAttribute as String)))
                queue.append(contentsOf: children(element))
            }
            box.nodes = result
        }
        thread.start()
        let deadline = Date().addingTimeInterval(8)
        while box.nodes == nil, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        return try XCTUnwrap(box.nodes, "Accessibility tree query timed out")
    }
}

/// v1.2.1: later steps consume the concrete path an earlier createFolder produced.
final class HiraV121CreatedResourceTests: XCTestCase {
    func testMatchingIsPathOrBareNameOnly() {
        XCTAssertTrue(CreatedResourceBinding.matches("HiraV1Test", createdPath: "Desktop/HiraV1Test"))
        XCTAssertTrue(CreatedResourceBinding.matches("~/Desktop/HiraV1Test/", createdPath: "Desktop/HiraV1Test"))
        XCTAssertTrue(CreatedResourceBinding.matches("desktop/hirav1test", createdPath: "Desktop/HiraV1Test"))
        XCTAssertFalse(CreatedResourceBinding.matches("Documents/HiraV1Test", createdPath: "Desktop/HiraV1Test"))
        XCTAssertFalse(CreatedResourceBinding.matches("Other", createdPath: "Desktop/HiraV1Test"))
        XCTAssertFalse(CreatedResourceBinding.matches("", createdPath: "Desktop/HiraV1Test"))
    }

    func testResolveRequiresExactlyOneCreatedMatch() {
        let one = [CreatedResourceBinding.key(forCreatedPath: "Desktop/Report"): "Desktop/Report", "latestFile": "x.pdf"]
        XCTAssertEqual(CreatedResourceBinding.resolve("Report", in: one), "Desktop/Report")
        XCTAssertNil(CreatedResourceBinding.resolve("x.pdf", in: one), "Only created folders are bindable")
        let two = one.merging([CreatedResourceBinding.key(forCreatedPath: "Documents/Report"): "Documents/Report"]) { $1 }
        XCTAssertNil(CreatedResourceBinding.resolve("Report", in: two), "Ambiguous bare names are not guessed")
        XCTAssertEqual(CreatedResourceBinding.resolve("Documents/Report", in: two), "Documents/Report")
        XCTAssertLessThanOrEqual(CreatedResourceBinding.key(forCreatedPath: String(repeating: "a", count: 300)).count, 80)
    }

    @MainActor
    func testUniversalCreateFolderThenOpenConsumesCreatedPath() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("HiraV121-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let store = try RuntimeStore(inMemory: true)
        let logger = ActivityLogger(store: store)
        let folders = FixedRootFolders(root: base)
        let files = HiraRuntime(folders: folders, logger: logger, store: store)
        let automation = AutomationRuntime(applications: RecordingApplications(), store: store, logger: logger)
        let productivity = ProductivityRuntime(folders: folders, files: files.transactions, store: store,
                                               logger: logger, automation: automation)
        let executor = RuntimeTaskCapabilityExecutor(files: files, photos: PhotosRuntime(store: store, logger: logger),
            productivity: productivity, automation: automation,
            uiAgent: AgentExecutionLoop(control: ControlRuntime(logger: logger), decisions: NeverDecides(),
                                        logger: logger, store: store))

        let destination = "Projects/NewFolder"
        try FileManager.default.createDirectory(at: base.appendingPathComponent("Projects"), withIntermediateDirectories: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: base.appendingPathComponent(destination).path),
                       "The destination not existing is the expected precondition for createFolder")
        let create = TaskStep(order: 0, domain: .files, capabilityIdentifier: "file.createFolder",
                              arguments: .fileMutation(.createFolder(path: destination)))
        var memory = TaskMemory(rootTaskID: UUID())
        let created = try await executor.execute(step: create, memory: memory)
        memory.merge(created.resolvedResources, summary: created.summary)
        XCTAssertEqual(created.resolvedResources[CreatedResourceBinding.key(forCreatedPath: destination)], destination)

        // The later step names the folder loosely; it must open the concrete created path.
        let open = TaskStep(order: 1, domain: .applications, capabilityIdentifier: "app.openFile",
                            arguments: .openResource(path: "newfolder", applicationName: nil), dependencies: [create.id])
        _ = try await executor.execute(step: open, memory: memory)
        let opened = try XCTUnwrap(productivity.transactions.last(where: {
            if case .openResource = $0.mutation { true } else { false }
        }))
        guard case .openResource(let item, _) = opened.mutation else { return XCTFail() }
        XCTAssertEqual(item.relativePath, destination)
        XCTAssertEqual(opened.status, .completed)
    }
}

@MainActor
private final class FixedRootFolders: FolderPermissionProviding {
    let selectedURL: URL?
    private let grant: RuntimePermission
    init(root: URL) { selectedURL = root; grant = RuntimePermission(root: root) }
    func permission() throws -> RuntimePermission { grant }
}

@MainActor
private final class NeverDecides: UIAgentDecisionProviding {
    func decision(for context: UIAgentStepContext) async throws -> UIAgentDecision {
        throw ControlRuntimeError.unsupported
    }
}

/// Records open requests instead of launching anything on the developer's Mac.
@MainActor
private final class RecordingApplications: ApplicationServicing {
    private(set) var opened: [URL] = []
    func runningApplications() -> [ApplicationItem] { [] }
    func frontmostApplication() -> ApplicationItem? { nil }
    func installedApplication(bundleIdentifier: String) -> ApplicationItem? { nil }
    func installedApplication(named name: String) -> ApplicationItem? { nil }
    func launch(bundleIdentifier: String) async throws {}
    func activate(bundleIdentifier: String) throws {}
    func open(resource: URL, with bundleIdentifier: String?) async throws { opened.append(resource) }
    func openWebURL(_ url: URL) async throws {}
}
