#if DEBUG
import AppKit
import ApplicationServices

/// Verifier-owned cleanup for documents that acceptance tests open in other apps (Preview).
/// Ownership is deterministic: a window is closed only when its document lives inside the fixture
/// root the test created. Pre-existing user windows, and the app itself when the user already had
/// it running, are never touched.
@MainActor
enum FixtureWindowCleanup {
    /// Pure ownership rule. /tmp and /private/tmp name the same place, whether or not the file still
    /// exists (symlink resolution alone is inconsistent for deleted fixture files).
    static func isOwned(document: String?, fixtureRoot: URL) -> Bool {
        guard let document, !document.isEmpty else { return false }
        let url = URL(string: document).flatMap { $0.isFileURL ? $0 : nil } ?? URL(fileURLWithPath: document)
        let path = canonical(url), root = canonical(fixtureRoot)
        return path == root || path.hasPrefix(root + "/")
    }

    private static func canonical(_ url: URL) -> String {
        var path = url.standardizedFileURL.path
        if path.hasPrefix("/private/") { path.removeFirst("/private".count) }
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }

    /// Document URLs of the app's windows, read through Accessibility (the test host is trusted).
    static func windowDocuments(bundleIdentifier: String) -> [(window: AXUIElement, document: String?)] {
        NSWorkspace.shared.runningApplications.filter { $0.bundleIdentifier == bundleIdentifier && !$0.isTerminated }
            .flatMap { app -> [(window: AXUIElement, document: String?)] in
                let root = AXUIElementCreateApplication(app.processIdentifier)
                AXUIElementSetMessagingTimeout(root, 2)
                var value: CFTypeRef?
                guard AXUIElementCopyAttributeValue(root, kAXWindowsAttribute as CFString, &value) == .success,
                      let windows = value as? [AXUIElement] else { return [] }
                return windows.map { window in
                    var document: CFTypeRef?
                    AXUIElementCopyAttributeValue(window, kAXDocumentAttribute as CFString, &document)
                    return (window, document as? String)
                }
            }
    }

    /// Closes only windows showing documents under `fixtureRoot`. Returns how many were closed.
    @discardableResult
    static func closeOwnedWindows(bundleIdentifier: String, fixtureRoot: URL) async -> Int {
        var closed = 0
        for (window, document) in windowDocuments(bundleIdentifier: bundleIdentifier)
        where isOwned(document: document, fixtureRoot: fixtureRoot) {
            var button: CFTypeRef?
            if AXUIElementCopyAttributeValue(window, kAXCloseButtonAttribute as CFString, &button) == .success,
               let button, AXUIElementPerformAction(button as! AXUIElement, kAXPressAction as CFString) == .success {
                closed += 1
            }
        }
        // Let the app process the closes before anyone inspects or quits it.
        for _ in 0..<100 where ownedDocumentsOpen(bundleIdentifier: bundleIdentifier, fixtureRoot: fixtureRoot) > 0 {
            try? await Task.sleep(for: .milliseconds(20))
        }
        return closed
    }

    static func ownedDocumentsOpen(bundleIdentifier: String, fixtureRoot: URL) -> Int {
        windowDocuments(bundleIdentifier: bundleIdentifier).filter { isOwned(document: $0.document, fixtureRoot: fixtureRoot) }.count
    }

    static func isRunning(_ bundleIdentifier: String) -> Bool {
        NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == bundleIdentifier && !$0.isTerminated }
    }

    /// Full cleanup for one app: close the fixture's windows; quit the app only if the test launched
    /// it (it was not running before) and nothing else is open in it.
    static func cleanUp(bundleIdentifier: String, fixtureRoot: URL, wasRunningBefore: Bool) async {
        await closeOwnedWindows(bundleIdentifier: bundleIdentifier, fixtureRoot: fixtureRoot)
        guard !wasRunningBefore, windowDocuments(bundleIdentifier: bundleIdentifier).isEmpty else { return }
        let running = NSWorkspace.shared.runningApplications.filter { $0.bundleIdentifier == bundleIdentifier && !$0.isTerminated }
        running.forEach { _ = $0.terminate() }
        for _ in 0..<300 where running.contains(where: { !$0.isTerminated }) { try? await Task.sleep(for: .milliseconds(10)) }
    }
}
#endif
