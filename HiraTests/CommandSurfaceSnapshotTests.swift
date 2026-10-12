#if DEBUG
import AppKit
import ScreenCaptureKit
import SwiftUI
import XCTest
@testable import Hira

/// Opt-in visual inspection aid: captures the real on-screen command surface (including the
/// transparent margin around it) using Hira's own Screen Recording grant. It writes PNGs for a
/// human to review and asserts only structural facts, never pixel-perfect appearance.
@MainActor
final class CommandSurfaceSnapshotTests: XCTestCase {
    private let output = URL(fileURLWithPath: "/tmp/HiraV121Snapshots", isDirectory: true)

    func testCaptureCommandSurfaceStates() async throws {
        guard FileManager.default.fileExists(atPath: "/tmp/hira-v121-snapshot") else {
            throw XCTSkip("Create /tmp/hira-v121-snapshot to capture command-surface screenshots.")
        }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let controller = HiraAppModel.shared.controller
        let window = CommandWindowController(controller: controller, settings: HiraAppModel.shared.settings)
        defer { window.panel.orderOut(nil); controller.prompt = ""; controller.dismissResult() }

        for (name, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
            window.show()
            window.panel.appearance = NSAppearance(named: appearance)
            try await settle()
            try await capture(window, name: "idle-\(name)")
        }

        window.panel.appearance = NSAppearance(named: .darkAqua)
        controller.prompt = String(repeating: "a", count: ModelContextLimits.promptCharacters + 1)
        await controller.run()
        try await settle()
        try await capture(window, name: "inline-error-dark")
        controller.prompt = ""
    }

    /// Side-by-side aid for the Siri reference: the real capsule and result views rendered over a
    /// reference-like dark backdrop in one window, so the glass has real content to refract. Captured
    /// with the single-window ScreenCaptureKit path only (no display/region capture, no new prompt).
    func testCaptureSiriReferenceComparison() async throws {
        guard FileManager.default.fileExists(atPath: "/tmp/hira-v121-snapshot") else {
            throw XCTSkip("Create /tmp/hira-v121-snapshot to capture command-surface screenshots.")
        }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for (name, scheme, typed, key) in [("reference-dark", ColorScheme.dark, "", true),
                                           ("reference-dark-inactive", .dark, "", false),
                                           ("reference-dark-typing", .dark, "Find my latest CV", true),
                                           ("reference-light", .light, "", true)] {
            let width = CommandSurfaceLayout.preferredWidth + 68
            let panel = CommandPanel()
            panel.isOpaque = true
            panel.backgroundColor = .black
            let host = NSHostingView(rootView: ReferenceComparisonView(scheme: scheme, typed: typed))
            panel.contentView = host
            panel.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            panel.setFrame(CGRect(x: 120, y: 200, width: width, height: 403), display: true)
            NSApp.activate()
            panel.makeKeyAndOrderFront(nil)
            // Inactive variant: Hira is no longer the active app, as when the user clicks elsewhere.
            let thief = NSWindow(contentRect: CGRect(x: -3000, y: -3000, width: 10, height: 10),
                                 styleMask: [.titled], backing: .buffered, defer: false)
            if !key { thief.makeKeyAndOrderFront(nil); NSApp.deactivate() }
            defer { thief.orderOut(nil) }
            try await settle()
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let scWindow = try XCTUnwrap(content.windows.first { $0.windowID == CGWindowID(panel.windowNumber) })
            let configuration = SCStreamConfiguration()
            configuration.width = Int(scWindow.frame.width * 2)
            configuration.height = Int(scWindow.frame.height * 2)
            configuration.showsCursor = false
            let image = try await SCScreenshotManager.captureImage(
                contentFilter: SCContentFilter(desktopIndependentWindow: scWindow), configuration: configuration)
            let url = output.appendingPathComponent("\(name).png")
            try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])).write(to: url)
            panel.orderOut(nil)
            print("SNAPSHOT \(name): \(url.path)")
        }
    }

    private func settle() async throws {
        for _ in 0..<40 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.025))
            await Task.yield()
        }
    }

    /// Single-window capture (the same ScreenCaptureKit path Hira's visual control uses). The PNG keeps
    /// alpha, so the transparent margin around the capsule can be verified as genuinely transparent.
    private func capture(_ window: CommandWindowController, name: String) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let scWindow = try XCTUnwrap(content.windows.first { $0.windowID == CGWindowID(window.panel.windowNumber) })
        let scale = window.panel.backingScaleFactor
        let configuration = SCStreamConfiguration()
        configuration.width = Int(scWindow.frame.width * scale)
        configuration.height = Int(scWindow.frame.height * scale)
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        let image = try await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(desktopIndependentWindow: scWindow), configuration: configuration)
        let rep = NSBitmapImageRep(cgImage: image)
        let url = output.appendingPathComponent("\(name).png")
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)

        // Window corners lie outside the capsule; the only thing there may be a faint capsule shadow.
        let corners = [(1, 1), (rep.pixelsWide - 2, 1), (1, rep.pixelsHigh - 2), (rep.pixelsWide - 2, rep.pixelsHigh - 2)]
        for (x, y) in corners {
            XCTAssertLessThan(rep.colorAt(x: x, y: y)?.alphaComponent ?? 1, 0.02, "\(name) corner (\(x),\(y)) is drawn")
        }
        let capsuleCentre = rep.colorAt(x: rep.pixelsWide / 2,
            y: Int((CommandSurfaceLayout.shadowMargin + CommandSurfaceLayout.capsuleHeight / 2) * scale))
        XCTAssertGreaterThan(capsuleCentre?.alphaComponent ?? 0, 0.5, "\(name) capsule is not drawn")
        print("SNAPSHOT \(name): \(url.path) window=\(window.panel.frame)")
    }
}

/// Mimics the reference screenshot's surroundings: black desktop, dark terminal panes, monospace text.
private struct ReferenceComparisonView: View {
    let scheme: ColorScheme
    let typed: String
    @State private var text: String
    @FocusState private var focused: Bool

    init(scheme: ColorScheme, typed: String) {
        self.scheme = scheme
        self.typed = typed
        _text = State(initialValue: typed)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black
            RoundedRectangle(cornerRadius: 10).fill(Color(white: 0.12))
                .frame(width: 460, height: 420).offset(x: 92, y: -20)
            RoundedRectangle(cornerRadius: 6).fill(Color(white: 0.16))
                .frame(width: 60, height: 90).offset(x: 0, y: 45)
            VStack(alignment: .leading, spacing: 6) {
                Text("  - remaining limitations")
                ForEach(0..<14, id: \.self) { index in
                    Text(index % 3 == 0 ? "│  ✓ Found Report_Final.pdf        │" : "│  ● Opening in Preview            │")
                }
            }
            .font(.system(size: 12, design: .monospaced)).foregroundStyle(Color(white: 0.85))
            .offset(x: 110, y: 2)
            GlassEffectContainer(spacing: 0) {
                VStack(spacing: CommandSurfaceLayout.resultGap) {
                    SiriCapsule(text: $text, focus: $focused) { EmptyView() }
                    SiriResultSurface {
                        SiriStepRow(mark: .done, text: "Found Report_Final.pdf")
                        SiriStepRow(mark: .active, text: "Opening in Preview")
                        HStack { Spacer(); Button("Stop") {} }
                    }
                }
            }
            .frame(width: CommandSurfaceLayout.preferredWidth)
            .offset(x: 34, y: 17)
        }
        .environment(\.colorScheme, scheme)
        .onAppear { focused = true }
    }
}
#endif
