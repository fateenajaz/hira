#if DEBUG
import AppKit
import ApplicationServices
import XCTest

/// Opt-in black-box latency harness. Measures a real, separately launched Hira.app exactly as a user
/// experiences it: Option-Space and Return are posted as key events, the query is entered through the
/// app's accessibility interface, and responses are read from its accessibility tree. Every query run
/// uses a fresh launch so one slow or stuck request cannot contaminate the next. The same harness
/// measures any build, which makes before/after comparisons like-for-like.
///
/// Write "label|/path/to/Hira.app" to /tmp/hira-blackbox-target to run.
/// Safety: plans are only auto-approved for the app-open and /tmp file-move scenarios; any other review
/// is recorded and cancelled. "undo" only runs right after a successful harness move of a /tmp file.
@MainActor
final class BlackBoxLatencyTests: XCTestCase {
    private let scratch = URL(fileURLWithPath: "/tmp/HiraBlackBox", isDirectory: true)
    private let statuses: Set<String> = ["Thinking…", "Planning…", "Opening…", "Searching…", "Moving…", "Copying…",
        "Renaming…", "Reading…", "Working…", "Creating folder…", "Adding reminder…", "Undoing…",
        "Moving to Hira recovery…", "Waiting for your approval…", "In progress", "Hira is working",
        "Preparing a reviewed task plan…"]
    private var transcripts: [String] = []

    func testBlackBoxLatency() async throws {
        guard let raw = try? String(contentsOfFile: "/tmp/hira-blackbox-target", encoding: .utf8) else {
            throw XCTSkip("Write label|/path/to/Hira.app to /tmp/hira-blackbox-target to run.")
        }
        let parts = raw.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "|").map(String.init)
        guard parts.count == 2, FileManager.default.fileExists(atPath: parts[1]) else { throw XCTSkip("Bad target.") }
        guard AXIsProcessTrusted() else { throw XCTSkip("The test host needs Accessibility.") }
        let (label, appPath) = (parts[0], parts[1])
        let calculatorWasRunning = NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == "com.apple.calculator" }
        defer {
            if !calculatorWasRunning {
                NSWorkspace.shared.runningApplications.filter { $0.bundleIdentifier == "com.apple.calculator" }.forEach { $0.terminate() }
            }
            try? FileManager.default.removeItem(at: scratch)
        }
        var report = "Hira black-box latency — \(label) (\(appPath))\n"

        // Summon → focused field, within one resident process (20 runs).
        var summon: [Double] = []
        do {
            let app = try await launch(appPath)
            defer { quit(app) }
            try await Task.sleep(for: .seconds(3))
            for _ in 0..<20 {
                postKey(53)                                   // Escape hides the command surface
                try await Task.sleep(for: .milliseconds(700))
                let start = Date()
                postKey(49, flags: .maskAlternate)            // Option-Space
                while !fieldIsFocused(app), Date().timeIntervalSince(start) < 3 { usleep(500) }
                summon.append(Date().timeIntervalSince(start) * 1000)
                try await Task.sleep(for: .milliseconds(300))
            }
        }
        report += row("summon → field focused", summon)

        struct Scenario { let name: String; let query: String; let approve: Bool }
        let scenarios = [
            Scenario(name: "conversation (\"What is recursion?\")", query: "What is recursion?", approve: false),
            Scenario(name: "simple app open (\"Open Calculator\")", query: "Open Calculator", approve: true)
        ]
        for scenario in scenarios {
            var feedback: [Double] = [], response: [Double] = [], done: [Double] = [], outcomes: [String] = []
            for _ in 0..<5 {
                let result = try await measure(appPath, query: scenario.query, approve: scenario.approve)
                feedback.append(result.feedback); response.append(result.response); done.append(result.done)
                outcomes.append(result.outcome)
            }
            report += row(scenario.name, feedback, response, done, outcomes)
        }

        // File move followed by "undo" of exactly that move.
        var moveFeedback: [Double] = [], moveResponse: [Double] = [], moveDone: [Double] = [], moveOutcomes: [String] = []
        var undoFeedback: [Double] = [], undoResponse: [Double] = [], undoDone: [Double] = [], undoOutcomes: [String] = []
        for _ in 0..<5 {
            try? FileManager.default.removeItem(at: scratch)
            try FileManager.default.createDirectory(at: scratch.appendingPathComponent("Archive"), withIntermediateDirectories: true)
            try Data("latency".utf8).write(to: scratch.appendingPathComponent("note.txt"))
            let move = try await measure(appPath, query: "Move /tmp/HiraBlackBox/note.txt into /tmp/HiraBlackBox/Archive", approve: true)
            moveFeedback.append(move.feedback); moveResponse.append(move.response); moveDone.append(move.done)
            moveOutcomes.append(move.outcome)
            let moved = FileManager.default.fileExists(atPath: scratch.appendingPathComponent("Archive/note.txt").path)
            guard moved else { undoOutcomes.append("skipped: move did not complete"); continue }
            let undo = try await measure(appPath, query: "undo", approve: false)
            undoFeedback.append(undo.feedback); undoResponse.append(undo.response); undoDone.append(undo.done)
            let restored = FileManager.default.fileExists(atPath: scratch.appendingPathComponent("note.txt").path)
            undoOutcomes.append(undo.outcome + (restored ? " [file restored]" : " [file not restored]"))
        }
        report += row("small file move", moveFeedback, moveResponse, moveDone, moveOutcomes)

        // Follow-up in the same session: the first text of an answer that depends on the previous turn.
        var followFeedback: [Double] = [], followResponse: [Double] = [], followDone: [Double] = [], followOutcomes: [String] = []
        for _ in 0..<5 {
            let app = try await launch(appPath)
            defer { quit(app) }
            try await Task.sleep(for: .seconds(3))
            guard try await summonBar(app) else { followOutcomes.append("summon failed"); continue }
            let first = try await measureInSession(app, query: "What is recursion?", approve: false)
            guard first.done < 60_000 else { followOutcomes.append("first answer timed out"); continue }
            try await Task.sleep(for: .milliseconds(400))
            let follow = try await measureInSession(app, query: "Give me a Python example.", approve: false)
            followFeedback.append(follow.feedback); followResponse.append(follow.response); followDone.append(follow.done)
            followOutcomes.append(follow.outcome)
        }
        report += row("follow-up (\"Give me a Python example.\")", followFeedback, followResponse, followDone, followOutcomes)

        // "Open it" with exactly one recent item: the folder Hira just created (opens in Finder).
        var openFeedback: [Double] = [], openResponse: [Double] = [], openDone: [Double] = [], openOutcomes: [String] = []
        let folderName = "HiraOpenItProbe"
        for _ in 0..<5 {
            try? FileManager.default.removeItem(at: scratch)
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            let app = try await launch(appPath)
            defer { quit(app); closeFinderWindows(titled: folderName) }
            try await Task.sleep(for: .seconds(3))
            guard try await summonBar(app) else { openOutcomes.append("summon failed"); continue }
            let create = try await measureInSession(app, query: "Make a folder called /tmp/HiraBlackBox/\(folderName)", approve: true)
            guard FileManager.default.fileExists(atPath: scratch.appendingPathComponent(folderName).path) else {
                openOutcomes.append("setup failed: \(create.outcome)"); continue
            }
            try await Task.sleep(for: .milliseconds(400))
            let open = try await measureInSession(app, query: "Open it", approve: true)
            openFeedback.append(open.feedback); openResponse.append(open.response); openDone.append(open.done)
            openOutcomes.append(open.outcome)
        }
        report += row("open it (one recent item)", openFeedback, openResponse, openDone, openOutcomes)
        report += "\nObserved timelines (first runs):\n" + transcripts.joined(separator: "\n") + "\n"
        report += undoResponse.isEmpty ? "undo (Hira-owned command): not measured — \(Set(undoOutcomes).joined(separator: "; "))\n"
                                       : row("undo (Hira-owned command)", undoFeedback, undoResponse, undoDone, undoOutcomes)
        print(report)
        try FileManager.default.createDirectory(atPath: "/tmp/HiraLatency", withIntermediateDirectories: true)
        try report.write(toFile: "/tmp/HiraLatency/blackbox-\(label).txt", atomically: true, encoding: .utf8)
    }

    // MARK: One measured query on a fresh launch

    private struct Measurement { let feedback: Double; let response: Double; let done: Double; let outcome: String }

    private func measure(_ appPath: String, query: String, approve: Bool) async throws -> Measurement {
        let app = try await launch(appPath)
        defer { quit(app) }
        try await Task.sleep(for: .seconds(3))                 // resident and idle, as a user would find it
        guard try await summonBar(app) else {
            return Measurement(feedback: .nan, response: .nan, done: .nan, outcome: "no text field")
        }
        return try await measureInSession(app, query: query, approve: approve)
    }

    /// Exactly what a user does: Escape, then Option-Space to summon the bar.
    private func summonBar(_ app: NSRunningApplication) async throws -> Bool {
        postKey(53)
        try await Task.sleep(for: .milliseconds(500))
        // Always summon: it shows a hidden panel and refocuses a visible-but-unfocused one (an Escape
        // aimed at an unfocused panel goes to the frontmost app instead). Retry once if still hidden.
        for attempt in 0..<2 where attempt == 0 || !panelVisible(app) {
            postKey(49, flags: .maskAlternate)
            let summoned = Date()
            while !(panelVisible(app) && fieldIsFocused(app)), Date().timeIntervalSince(summoned) < 1 { usleep(1_000) }
        }
        return element(in: app, role: kAXTextFieldRole as String) != nil
    }

    /// Types one query into the already-summoned bar, presses Return, and times the response.
    private func measureInSession(_ app: NSRunningApplication, query: String, approve: Bool) async throws -> Measurement {
        guard let field = element(in: app, role: kAXTextFieldRole as String) else {
            return Measurement(feedback: .nan, response: .nan, done: .nan, outcome: "no text field")
        }
        let before = Set(texts(in: app))
        // A person starts typing a moment after the bar appears; the window server hands keyboard focus
        // to the panel asynchronously, so type after a short, human-scale pause (same for every build).
        try await Task.sleep(for: .milliseconds(250))
        type(query)
        for _ in 0..<100 where string(field, kAXValueAttribute as String) != query { try await Task.sleep(for: .milliseconds(10)) }
        guard string(field, kAXValueAttribute as String) == query else {
            return Measurement(feedback: .nan, response: .nan, done: .nan,
                               outcome: "typing did not reach the field (value \"\(string(field, kAXValueAttribute as String) ?? "nil")\", panel visible \(panelVisible(app)), frontmost \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"))")
        }
        let start = Date()
        postKey(36)                                            // Return
        var feedback: Date?, response: Date?, stableSince: Date?, outcome = "timeout"
        var reviewHandled = false
        var lastSignature = "", trace: [String] = []
        defer { if transcripts.count < 12 { transcripts.append("\(query):\n    " + trace.suffix(12).joined(separator: "\n    ")) } }
        while Date().timeIntervalSince(start) < 60 {
            let now = Date()
            let current = texts(in: app).filter { !before.contains($0) && $0 != query }
            let buttons = buttonTitles(in: app)
            if feedback == nil, !current.isEmpty || !buttons.isEmpty { feedback = now }
            let responses = current.filter { !statuses.contains($0) }
            let hasReview = buttons.contains("Run") || buttons.contains("Allow Once")
            if response == nil, !responses.isEmpty || hasReview { response = now }
            if hasReview, !reviewHandled {
                reviewHandled = true
                if approve, buttons.contains("Run") { press(app, title: "Run") }
                else {
                    outcome = "review shown (not executed): " + String(responses.joined(separator: " ").prefix(80))
                    press(app, title: "Cancel")
                    return Measurement(feedback: ms(feedback, start), response: ms(response, start), done: ms(now, start), outcome: outcome)
                }
            }
            let signature = (current + buttons.map { "[\($0)]" }).joined(separator: " · ")
            if signature != lastSignature {
                lastSignature = signature
                trace.append(String(format: "%5.0f ms: %@", now.timeIntervalSince(start) * 1000, String(signature.prefix(160))))
            }
            let working = current.contains(where: statuses.contains)
                || element(in: app, role: kAXProgressIndicatorRole as String) != nil
                || element(in: app, role: kAXBusyIndicatorRole as String) != nil
            if response != nil, !working, !hasReview {
                stableSince = stableSince ?? now
                if now.timeIntervalSince(stableSince!) > 0.3 {
                    outcome = String(responses.joined(separator: " ").prefix(90))
                    return Measurement(feedback: ms(feedback, start), response: ms(response, start),
                                       done: ms(stableSince, start), outcome: outcome)
                }
            } else { stableSince = nil }
            try await Task.sleep(for: .milliseconds(15))
        }
        return Measurement(feedback: ms(feedback, start), response: ms(response, start), done: 60_000, outcome: outcome)
    }

    private func ms(_ date: Date?, _ start: Date) -> Double { date.map { $0.timeIntervalSince(start) * 1000 } ?? 60_000 }

    // MARK: Process control

    private func launch(_ path: String) async throws -> NSRunningApplication {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        let existing = Set(NSWorkspace.shared.runningApplications.map(\.processIdentifier))
        // A clean environment: an app launched from the test host must not inherit XCTest variables.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["-i", "HOME=\(NSHomeDirectory())", "/usr/bin/open", "-n", path]
        try process.run()
        process.waitUntilExit()
        for _ in 0..<400 {
            if let app = NSWorkspace.shared.runningApplications.first(where: {
                !existing.contains($0.processIdentifier) && $0.bundleURL?.standardizedFileURL == url
            }), element(in: app, role: kAXTextFieldRole as String) != nil {
                return app
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw XCTSkip("Target app did not show its command surface.")
    }

    /// Closes only Finder windows showing the harness's own probe folder (by its unique name).
    private func closeFinderWindows(titled title: String) {
        guard let finder = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "com.apple.finder" }) else { return }
        let root = AXUIElementCreateApplication(finder.processIdentifier)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(root, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return }
        for window in windows where string(window, kAXTitleAttribute as String) == title {
            var button: CFTypeRef?
            if AXUIElementCopyAttributeValue(window, kAXCloseButtonAttribute as CFString, &button) == .success, let button {
                AXUIElementPerformAction(button as! AXUIElement, kAXPressAction as CFString)
            }
        }
    }

    private func quit(_ app: NSRunningApplication) {
        app.terminate()
        for _ in 0..<200 where !app.isTerminated { usleep(10_000) }
        if !app.isTerminated { app.forceTerminate() }
    }

    /// Types text as real keyboard events (Unicode payload), in small chunks.
    private func type(_ text: String) {
        let source = CGEventSource(stateID: .hidSystemState)
        for character in text {
            let units = Array(String(character).utf16)
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                event?.post(tap: .cghidEventTap)
            }
            usleep(2_000)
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

    // MARK: Accessibility reading (another process: no self-query deadlock)

    private func descendants(of app: NSRunningApplication) -> [AXUIElement] {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 1)
        var queue = children(root), result: [AXUIElement] = []
        while !queue.isEmpty, result.count < 400 {
            let next = queue.removeFirst()
            result.append(next)
            queue.append(contentsOf: children(next))
        }
        return result
    }

    private func children(_ element: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success else { return [] }
        return value as? [AXUIElement] ?? []
    }

    private func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private func element(in app: NSRunningApplication, role: String) -> AXUIElement? {
        descendants(of: app).first { string($0, kAXRoleAttribute as String) == role }
    }

    private func texts(in app: NSRunningApplication) -> [String] {
        descendants(of: app).filter {
            string($0, kAXRoleAttribute as String) == kAXStaticTextRole as String
        }.compactMap { string($0, kAXValueAttribute as String)?.nonEmptyTrimmed }
    }

    private func buttonTitles(in app: NSRunningApplication) -> [String] {
        descendants(of: app).filter { string($0, kAXRoleAttribute as String) == kAXButtonRole as String }
            .compactMap { (string($0, kAXTitleAttribute as String) ?? string($0, kAXDescriptionAttribute as String))?.nonEmptyTrimmed }
    }

    private func press(_ app: NSRunningApplication, title: String) {
        guard let button = descendants(of: app).first(where: {
            string($0, kAXRoleAttribute as String) == kAXButtonRole as String
                && (string($0, kAXTitleAttribute as String) ?? string($0, kAXDescriptionAttribute as String)) == title
        }) else { return }
        AXUIElementPerformAction(button, kAXPressAction as CFString)
    }

    /// True when a window containing Hira's text field is actually on screen.
    private func panelVisible(_ app: NSRunningApplication) -> Bool {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.contains {
            ($0[kCGWindowOwnerPID as String] as? pid_t) == app.processIdentifier
                && ($0[kCGWindowLayer as String] as? Int ?? 0) > 0
                && (($0[kCGWindowBounds as String] as? [String: Any])?["Height"] as? Double ?? 0) >= 80
        }
    }

    private func fieldIsFocused(_ app: NSRunningApplication) -> Bool {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(root, kAXFocusedUIElementAttribute as CFString, &value) == .success,
              let focused = value else { return false }
        let element = focused as! AXUIElement
        let role = string(element, kAXRoleAttribute as String)
        return role == kAXTextFieldRole as String || role == kAXTextAreaRole as String
    }

    private func row(_ name: String, _ first: [Double], _ response: [Double]? = nil, _ done: [Double]? = nil,
                     _ outcomes: [String] = []) -> String {
        func pct(_ values: [Double], _ p: Double) -> Double {
            let sorted = values.filter { !$0.isNaN }.sorted()
            guard !sorted.isEmpty else { return .nan }
            return sorted[min(sorted.count - 1, Int((Double(sorted.count - 1) * p).rounded()))]
        }
        var text = String(format: "%@: %@ P50 %.0f P95 %.0f", name, response == nil ? "focused" : "feedback", pct(first, 0.5), pct(first, 0.95))
        if let response { text += String(format: " | response P50 %.0f P95 %.0f", pct(response, 0.5), pct(response, 0.95)) }
        if let done { text += String(format: " | done P50 %.0f P95 %.0f", pct(done, 0.5), pct(done, 0.95)) }
        text += "\n"
        if !outcomes.isEmpty { text += "    outcomes: " + Set(outcomes).sorted().joined(separator: " || ") + "\n" }
        return text
    }
}

private extension String {
    var nonEmptyTrimmed: String? {
        let value = trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}
#endif
