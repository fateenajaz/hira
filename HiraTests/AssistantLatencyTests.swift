#if DEBUG
import AppKit
import XCTest
@testable import Hira

/// Opt-in latency harness (create /tmp/hira-latency). Drives the real AgentController through its
/// public entry point, exactly as the command surface does, so the same definitions measure every
/// release. "First visible" is the first moment the user sees anything other than a pending spinner.
@MainActor
final class AssistantLatencyTests: XCTestCase {
    private let output = URL(fileURLWithPath: "/tmp/HiraLatency", isDirectory: true)
    private let scratch = URL(fileURLWithPath: "/tmp/HiraLatencyFiles", isDirectory: true)

    func testMeasureAssistantLatency() async throws {
        guard FileManager.default.fileExists(atPath: "/tmp/hira-latency") else {
            throw XCTSkip("Create /tmp/hira-latency to measure assistant latency.")
        }
        let controller = HiraAppModel.shared.controller
        guard controller.modelAvailable else { throw XCTSkip("Foundation Model unavailable.") }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        var report = "Hira \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") ?? "?") latency (ms)\n"

        // 1. Summon → text field focused.
        let window = CommandWindowController(controller: controller, settings: HiraAppModel.shared.settings)
        window.panel.alphaValue = 0
        var summon: [Double] = []
        for _ in 0..<20 {
            window.panel.orderOut(nil)
            let start = Date()
            window.show()
            while !(window.panel.firstResponder is NSTextView), Date().timeIntervalSince(start) < 2 {
                RunLoop.main.run(until: Date().addingTimeInterval(0.001))
            }
            summon.append(Date().timeIntervalSince(start) * 1000)
        }
        window.panel.orderOut(nil)
        report += line("summon → field focused", summon, nil)

        let calculatorWasRunning = NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == "com.apple.calculator" }
        defer {
            if !calculatorWasRunning {
                NSWorkspace.shared.runningApplications.filter { $0.bundleIdentifier == "com.apple.calculator" }.forEach { $0.terminate() }
            }
            try? FileManager.default.removeItem(at: scratch)
        }

        let scenarios: [(String, String, () throws -> Void)] = [
            ("Hira-owned command (\"undo\")", "undo", {}),
            ("conversation (\"what is recursion?\")", "What is recursion?", {}),
            ("simple app open (\"open Calculator\")", "Open Calculator", {}),
            ("small file move", "Move /tmp/HiraLatencyFiles/note.txt into /tmp/HiraLatencyFiles/Archive", {
                try? FileManager.default.removeItem(at: self.scratch)
                try FileManager.default.createDirectory(at: self.scratch.appendingPathComponent("Archive"),
                                                        withIntermediateDirectories: true)
                try Data("latency".utf8).write(to: self.scratch.appendingPathComponent("note.txt"))
            })
        ]
        for (name, prompt, prepare) in scenarios {
            var first: [Double] = [], done: [Double] = [], outcomes: [String] = []
            for _ in 0..<5 {
                try prepare()
                controller.dismissResult()
                controller.prompt = prompt
                let start = Date()
                await controller.run()
                var firstAt: Date?
                let deadline = start.addingTimeInterval(60)
                while Date() < deadline {
                    if firstAt == nil, Self.hasVisibleResponse(controller) { firstAt = Date() }
                    if let approval = controller.taskOrchestrator.pendingApproval {
                        controller.taskOrchestrator.resolvePlanApproval(id: approval.id, approved: true)
                    }
                    if let effect = controller.taskOrchestrator.pendingEffectApproval {
                        controller.taskOrchestrator.resolveEffectApproval(id: effect.id, approved: false)
                    }
                    // A clarification is a visible response; dismiss it as a user would, so the
                    // next measurement is not blocked behind an unanswered question.
                    if let question = controller.taskOrchestrator.pendingClarification {
                        controller.taskOrchestrator.resolveClarification(id: question.id, selection: nil)
                    }
                    if Self.isFinished(controller) { break }
                    try await Task.sleep(for: .milliseconds(5))
                }
                let end = Date()
                if controller.isRunning { controller.taskOrchestrator.stop() }
                first.append((firstAt ?? end).timeIntervalSince(start) * 1000)
                done.append(end.timeIntervalSince(start) * 1000)
                outcomes.append(Self.outcome(controller))
                await Self.waitUntilIdle(controller)
            }
            report += line(name, first, done) + "    outcomes: \(Set(outcomes).sorted().joined(separator: " | "))\n"
        }
        controller.dismissResult()
        controller.prompt = ""
        print(report)
        try report.write(to: output.appendingPathComponent("latency-\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") ?? "x").txt"),
                         atomically: true, encoding: .utf8)
    }

    // MARK: Observation (kept release-agnostic: only user-visible controller state)

    private static func hasVisibleResponse(_ controller: AgentController) -> Bool {
        let orchestrator = controller.taskOrchestrator
        return orchestrator.pendingApproval != nil || orchestrator.pendingClarification != nil
            || orchestrator.pendingEffectApproval != nil || controller.errorMessage != nil
            || orchestrator.errorMessage != nil || orchestrator.activePlan?.status.isTerminal == true
            || orchestrator.activePlan?.status == .running || !controller.visibleReply.isEmpty
    }

    private static func isFinished(_ controller: AgentController) -> Bool {
        let orchestrator = controller.taskOrchestrator
        if controller.errorMessage != nil || orchestrator.errorMessage != nil { return !controller.isRunning }
        if orchestrator.activePlan?.status.isTerminal == true { return !controller.isRunning }
        return !controller.isRunning && !controller.visibleReply.isEmpty
    }

    private static func outcome(_ controller: AgentController) -> String {
        if let error = controller.errorMessage ?? controller.taskOrchestrator.errorMessage { return "error: \(error.prefix(60))" }
        if let status = controller.taskOrchestrator.activePlan?.status { return "task \(status.rawValue)" }
        return controller.visibleReply.isEmpty ? "none" : "reply"
    }

    private static func waitUntilIdle(_ controller: AgentController) async {
        for _ in 0..<2000 where controller.isRunning { try? await Task.sleep(for: .milliseconds(5)) }
    }

    private func line(_ name: String, _ first: [Double], _ done: [Double]?) -> String {
        func pct(_ values: [Double], _ p: Double) -> Double {
            let sorted = values.sorted()
            return sorted[min(sorted.count - 1, Int((Double(sorted.count - 1) * p).rounded()))]
        }
        var text = String(format: "%@: first P50 %.0f P95 %.0f", name, pct(first, 0.5), pct(first, 0.95))
        if let done { text += String(format: " | done P50 %.0f P95 %.0f", pct(done, 0.5), pct(done, 0.95)) }
        return text + "\n"
    }
}
#endif
