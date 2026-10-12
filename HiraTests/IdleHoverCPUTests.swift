#if DEBUG
import AppKit
import Darwin
import XCTest

/// Opt-in idle acceptance: measures a normally launched Hira's CPU while the pointer rests
/// (A) outside Hira, (B) on the capsule glass, and (C) over the text field. Launch Hira with
/// `open -n` and write its PID to /tmp/hira-hover-target. The test host only posts the pointer
/// events (it holds the Accessibility grant); it never launches the measured app, so that app
/// does not inherit the XCTest environment.
@MainActor
final class IdleHoverCPUTests: XCTestCase {
    private let marker = URL(fileURLWithPath: "/tmp/hira-hover-target")
    private let output = URL(fileURLWithPath: "/tmp/HiraHoverCPU", isDirectory: true)

    func testIdleCPUWithPointerOutsideOnCapsuleAndOnTextField() async throws {
        guard let raw = try? String(contentsOf: marker, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
              let pid = pid_t(raw), let app = NSRunningApplication(processIdentifier: pid),
              app.bundleIdentifier == "com.fateen.Hira" else {
            throw XCTSkip("Write a running Hira PID to /tmp/hira-hover-target to measure hover idle CPU.")
        }
        let path = app.bundleURL?.path ?? "?"
        guard AXIsProcessTrusted() else { throw XCTSkip("Posting pointer events needs the Accessibility grant.") }
        let original = NSEvent.mouseLocation
        defer { movePointer(to: topLeft(fromAppKit: original)) }
        let window = try XCTUnwrap(capsuleWindowBounds(pid: app.processIdentifier), "Hira's command window is not on screen")
        // The window is the capsule plus a 16 pt transparent margin; aim inside the visible glass.
        let margin: CGFloat = 16
        let capsuleMidY = window.minY + margin + 43
        let scenarios: [(String, CGPoint)] = [
            ("A pointer outside Hira", CGPoint(x: window.minX - 160, y: window.maxY + 220)),
            ("B pointer resting on capsule glass (near mic)", CGPoint(x: window.maxX - margin - 90, y: capsuleMidY)),
            ("C pointer resting over text field", CGPoint(x: window.minX + margin + 80, y: capsuleMidY))
        ]
        var report = "Target: \(path)\nHost window: \(window)\n"
        for (name, point) in scenarios {
            movePointer(to: point)
            try await Task.sleep(for: .seconds(2))          // let any hover transition finish
            let samples = try await cpuSamples(pid: app.processIdentifier, intervals: 10, seconds: 3)
            let line = "\(name): " + samples.map { String(format: "%.2f%%", $0) }.joined(separator: " ")
                + String(format: "  | mean %.2f%% max %.2f%%", samples.reduce(0, +) / Double(samples.count), samples.max() ?? 0)
            report += line + "\n"
            print("HOVER " + line)
            XCTAssertLessThanOrEqual(samples.reduce(0, +) / Double(samples.count), 1.0, name)
        }
        // Not idle, reported only: what the glass costs while the pointer travels across it (the
        // likely source of a transient verifier sample if someone moves the mouse during the run).
        let entry = try await cpuSamples(pid: app.processIdentifier, intervals: 1, seconds: 2) {
            self.movePointer(to: CGPoint(x: window.minX - 40, y: capsuleMidY))
            self.movePointer(to: CGPoint(x: window.midX, y: capsuleMidY))
        }
        let moving = try await cpuSamples(pid: app.processIdentifier, intervals: 5, seconds: 2) {
            for step in 0..<20 {
                let x = window.minX + margin + 40 + (window.width - 2 * margin - 80) * CGFloat(step) / 19
                self.movePointer(to: CGPoint(x: x, y: capsuleMidY))
                try? await Task.sleep(for: .milliseconds(70))
            }
        }
        for (name, samples) in [("D entry transition onto capsule (2 s)", entry),
                                ("E pointer moving across capsule (not idle)", moving)] {
            let line = "\(name): " + samples.map { String(format: "%.2f%%", $0) }.joined(separator: " ")
            report += line + "\n"
            print("HOVER " + line)
        }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try report.write(to: output.appendingPathComponent("results.txt"), atomically: true, encoding: .utf8)
    }

    // MARK: Helpers

    private func cpuSamples(pid: pid_t, intervals: Int, seconds: Double,
                            during activity: (() async -> Void)? = nil) async throws -> [Double] {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        func cpuNanoseconds() -> Double {
            var usage = rusage_info_v2()
            let result = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
            }
            guard result == 0 else { return .nan }
            return Double(usage.ri_user_time + usage.ri_system_time) * Double(info.numer) / Double(info.denom)
        }
        var samples: [Double] = []
        var previous = cpuNanoseconds()
        var start = Date()
        for _ in 0..<intervals {
            let deadline = Date().addingTimeInterval(seconds)
            if let activity { await activity() }
            let remaining = deadline.timeIntervalSinceNow
            if remaining > 0 { try await Task.sleep(for: .seconds(remaining)) }
            let now = cpuNanoseconds(), elapsed = Date().timeIntervalSince(start)
            samples.append((now - previous) / (elapsed * 1_000_000_000) * 100)
            previous = now
            start = Date()
        }
        return samples
    }

    private func capsuleWindowBounds(pid: pid_t) -> CGRect? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.first { ($0[kCGWindowOwnerPID as String] as? pid_t) == pid }
            .flatMap { $0[kCGWindowBounds as String] as! CFDictionary? }
            .flatMap { CGRect(dictionaryRepresentation: $0) }
    }

    /// Posts a short approach then rests, so tracking areas observe a genuine pointer entry.
    private func movePointer(to point: CGPoint) {
        let source = CGEventSource(stateID: .hidSystemState)
        for dx in [-8.0, -4.0, 0.0] {
            CGEvent(mouseEventSource: source, mouseType: .mouseMoved,
                    mouseCursorPosition: CGPoint(x: point.x + dx, y: point.y), mouseButton: .left)?
                .post(tap: .cghidEventTap)
            usleep(30_000)
        }
    }

    private func topLeft(fromAppKit point: CGPoint) -> CGPoint {
        CGPoint(x: point.x, y: (NSScreen.screens.first?.frame.height ?? 0) - point.y)
    }
}
#endif
