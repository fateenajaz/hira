#if DEBUG
import AppKit
import XCTest

/// Opt-in (create /tmp/hira-v131-cleanup): verifier cleanup closes only documents the verifier owns.
/// Opens a disposable fixture PDF and a stand-in "user" PDF in Preview, runs the fixture cleanup, and
/// requires the user's window to survive. Also confirms the release acceptance left nothing open.
@MainActor
final class LiveVerifierCleanupTests: XCTestCase {
    private let preview = "com.apple.Preview"
    private let acceptanceRoot = URL(fileURLWithPath: "/tmp/HiraReleaseAcceptance", isDirectory: true)

    private func makePDF(at url: URL, text: String) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var box = CGRect(x: 0, y: 0, width: 300, height: 200)
        guard let context = CGContext(url as CFURL, mediaBox: &box, nil) else { throw CocoaError(.fileWriteUnknown) }
        context.beginPDFPage(nil)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        (text as NSString).draw(at: CGPoint(x: 20, y: 100), withAttributes: [.font: NSFont.systemFont(ofSize: 18)])
        NSGraphicsContext.restoreGraphicsState()
        context.endPDFPage()
        context.closePDF()
    }

    private func open(_ url: URL) async throws {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: preview) else { throw XCTSkip("Preview missing") }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        _ = try await NSWorkspace.shared.open([url], withApplicationAt: app, configuration: configuration)
    }

    private func windowOpen(for url: URL) -> Bool {
        FixtureWindowCleanup.windowDocuments(bundleIdentifier: preview)
            .contains { FixtureWindowCleanup.isOwned(document: $0.document, fixtureRoot: url) }
    }

    func testCleanupClosesOnlyFixtureDocumentsAndRestoresPreviewState() async throws {
        guard FileManager.default.fileExists(atPath: "/tmp/hira-v131-cleanup") else {
            throw XCTSkip("Create /tmp/hira-v131-cleanup to run the verifier cleanup check.")
        }
        guard AXIsProcessTrusted() else { throw XCTSkip("The test host needs Accessibility.") }
        // The release acceptance run that precedes this check must have left nothing behind.
        XCTAssertEqual(FixtureWindowCleanup.ownedDocumentsOpen(bundleIdentifier: preview, fixtureRoot: acceptanceRoot), 0,
                       "A release-acceptance fixture document is still open in Preview")
        XCTAssertFalse(FixtureWindowCleanup.isRunning("com.fateen.HiraAcceptanceFixture"), "Acceptance fixture app still running")

        let previewWasRunning = FixtureWindowCleanup.isRunning(preview)
        let fixtureRoot = URL(fileURLWithPath: "/tmp/HiraCleanupFixture-\(UUID().uuidString)", isDirectory: true)
        let userRoot = URL(fileURLWithPath: "/tmp/HiraCleanupUser-\(UUID().uuidString)", isDirectory: true)
        let fixture = fixtureRoot.appendingPathComponent("fixture.pdf")
        let user = userRoot.appendingPathComponent("user-document.pdf")
        defer {
            try? FileManager.default.removeItem(at: fixtureRoot)
            try? FileManager.default.removeItem(at: userRoot)
        }
        try makePDF(at: fixture, text: "Hira fixture")
        try makePDF(at: user, text: "Stand-in user document")
        try await open(user)
        try await open(fixture)
        for _ in 0..<300 where !(windowOpen(for: fixtureRoot) && windowOpen(for: userRoot)) {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(windowOpen(for: fixtureRoot) && windowOpen(for: userRoot), "Both documents opened")

        let closed = await FixtureWindowCleanup.closeOwnedWindows(bundleIdentifier: preview, fixtureRoot: fixtureRoot)
        XCTAssertEqual(closed, 1, "Exactly the fixture's window was closed")
        XCTAssertFalse(windowOpen(for: fixtureRoot))
        XCTAssertTrue(windowOpen(for: userRoot), "A window the verifier does not own is never touched")

        // Tidy the stand-in document the same way, then restore Preview's prior running state.
        await FixtureWindowCleanup.cleanUp(bundleIdentifier: preview, fixtureRoot: userRoot, wasRunningBefore: previewWasRunning)
        XCTAssertFalse(windowOpen(for: userRoot))
        XCTAssertEqual(FixtureWindowCleanup.isRunning(preview), previewWasRunning, "Preview left as it was found")
        print("CLEANUP closed=\(closed) previewWasRunning=\(previewWasRunning)")
    }
}
#endif
