#if DEBUG
import XCTest
@testable import Hira

/// Opt-in diagnostic (create /tmp/hira-routing-probe): prints how the real on-device router classifies
/// a list of phrasings from /tmp/hira-routing-probe (one per line). Routing only; nothing executes.
@MainActor
final class LiveRoutingProbeTests: XCTestCase {
    func testPrintRoutes() async throws {
        guard let raw = try? String(contentsOfFile: "/tmp/hira-routing-probe", encoding: .utf8) else {
            throw XCTSkip("Create /tmp/hira-routing-probe with one phrasing per line.")
        }
        let model = FoundationRoutingModel()
        model.prepare()
        let router = InteractionRouter(model: model)
        for line in raw.split(separator: "\n").map(String.init) where !line.isEmpty {
            for run in 1...2 {
                let start = Date()
                let context = (try? String(contentsOfFile: "/tmp/hira-routing-context", encoding: .utf8)) ?? ""
                let intent = try await router.route(line, context: context)
                print(String(format: "PROBE %@ #%d (%.0f ms): %@", line, run, Date().timeIntervalSince(start) * 1000, "\(intent)"))
            }
        }
    }
}
#endif

#if DEBUG
/// Opt-in diagnostic (create /tmp/hira-planner-probe with one goal per line): prints real planner output.
@MainActor
final class LivePlannerProbeTests: XCTestCase {
    func testPrintPlans() async throws {
        guard let raw = try? String(contentsOfFile: "/tmp/hira-planner-probe", encoding: .utf8) else {
            throw XCTSkip("Create /tmp/hira-planner-probe with one goal per line.")
        }
        for goal in raw.split(separator: "\n").map(String.init) where !goal.isEmpty {
            for run in 1...5 {
                do {
                    let plan = try await FoundationTaskPlanner().plan(goal: goal)
                    print("PLAN #\(run): " + plan.steps.map { "\($0.capabilityIdentifier)[\($0.arguments.historySummary)]" }.joined(separator: " → "))
                } catch { print("PLAN #\(run) failed: \(error.localizedDescription)") }
            }
        }
    }
}
#endif

#if DEBUG
import FoundationModels

/// Opt-in diagnostic (create /tmp/hira-ttft-probe): where conversational first-text time goes.
@MainActor
final class LiveFirstTokenProbeTests: XCTestCase {
    func testPrintFirstTokenBreakdown() async throws {
        guard FileManager.default.fileExists(atPath: "/tmp/hira-ttft-probe") else { throw XCTSkip("Create /tmp/hira-ttft-probe.") }
        let prompt = "Now: 2026-09-25T10:00:00Z (Asia/Dubai)\nLatest message to answer: What is recursion?"
        for variant in ["prewarmed+schema", "cold+schema", "prewarmed+noschema", "prewarmed-prefix+schema"] {
            for run in 1...3 {
                let session = LanguageModelSession(model: .default, instructions: FoundationRoutingModel.instructions)
                if variant.hasPrefix("prewarmed-prefix") { session.prewarm(promptPrefix: Prompt("Now: 2026-09-25")) }
                else if variant.hasPrefix("prewarmed") { session.prewarm() }
                if variant.hasPrefix("prewarmed") { try await Task.sleep(for: .seconds(2)) }
                let start = Date()
                var firstSnapshot: Double?, firstReply: Double?
                let stream = session.streamResponse(to: prompt, generating: FoundationRoutingModel.GeneratedRoute.self,
                    includeSchemaInPrompt: !variant.contains("noschema"),
                    options: GenerationOptions(temperature: 0.2, maximumResponseTokens: 600))
                var last = ""
                for try await snapshot in stream {
                    let t = Date().timeIntervalSince(start) * 1000
                    if firstSnapshot == nil { firstSnapshot = t }
                    if firstReply == nil, let reply = snapshot.content.reply, !reply.isEmpty { firstReply = t }
                    last = snapshot.content.reply ?? ""
                }
                print(String(format: "TTFT %@ #%d: first snapshot %.0f ms, first reply %.0f ms, total %.0f ms, words %d",
                             variant, run, firstSnapshot ?? -1, firstReply ?? -1, Date().timeIntervalSince(start) * 1000,
                             last.split(separator: " ").count))
            }
        }
    }
}
#endif

#if DEBUG
/// Opt-in diagnostic (create /tmp/hira-temperature-probe): answer quality per sampling temperature.
@MainActor
final class LiveTemperatureProbeTests: XCTestCase {
    func testPrintAnswersPerTemperature() async throws {
        guard FileManager.default.fileExists(atPath: "/tmp/hira-temperature-probe") else { throw XCTSkip("Create /tmp/hira-temperature-probe.") }
        let context = "Earlier in this conversation (for reference only):\n- The user said: what's polymorphism?\n- You replied: Polymorphism lets objects of different classes respond to the same method call in their own way.\n- The user said: explain it more simply\n- You replied: One action, many forms: the same call does different things for different objects."
        defer { FoundationRoutingModel.temperature = 0.2 }
        for temperature in [0.2, 0.5, 0.8] {
            FoundationRoutingModel.temperature = temperature
            for run in 1...4 {
                let intent = try await InteractionRouter(model: FoundationRoutingModel()).route("give me an example in Java", context: context)
                print("TEMP \(temperature) #\(run): \(String("\(intent)".prefix(220)).replacingOccurrences(of: "\n", with: "⏎"))")
            }
        }
    }
}
#endif
