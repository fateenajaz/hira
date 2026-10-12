#if DEBUG
import XCTest
@testable import Hira

/// Opt-in (create /tmp/hira-v131-live-conversation): the real on-device model holds a multi-turn
/// conversation, keeps answers concise, moves naturally from conversation to action, and routes
/// unusual phrasings to a simple action rather than the planner. Routing only; nothing executes.
@MainActor
final class LiveConversationFlowTests: XCTestCase {
    private func words(_ text: String) -> Int { text.split(whereSeparator: \.isWhitespace).count }

    func testRealModelConversationFollowUpsAndActionTransition() async throws {
        guard FileManager.default.fileExists(atPath: "/tmp/hira-v131-live-conversation") else {
            throw XCTSkip("Create /tmp/hira-v131-live-conversation to run the real conversation flow.")
        }
        let model = FoundationRoutingModel()
        model.prepare()
        let router = InteractionRouter(model: model)
        let session = ConversationSession(settings: HiraSettings(defaults: UserDefaults(suiteName: "LiveConversation.\(UUID())")!))
        var timings: [String] = []
        func turn(_ input: String) async throws -> InteractionIntent {
            let context = session.promptContext()
            session.recordUser(input)
            let start = Date()
            var first: Date?
            let intent = try await router.route(input, context: context) { _ in if first == nil { first = Date() } }
            timings.append(String(format: "%@: first %.0f ms, total %.0f ms", input,
                                  ((first ?? Date()).timeIntervalSince(start)) * 1000, Date().timeIntervalSince(start) * 1000))
            if case .conversation(let text) = intent { session.recordAssistant(text) }
            return intent
        }

        guard case .conversation(let definition) = try await turn("what's polymorphism?") else {
            return XCTFail("A question is answered as conversation")
        }
        XCTAssertLessThanOrEqual(words(definition), 130, "Concise by default: \(definition)")
        XCTAssertTrue(definition.lowercased().contains("polymorph") || definition.lowercased().contains("form"), definition)

        let simplerContext = session.promptContext()
        guard case .conversation(let simpler) = try await turn("explain it more simply") else {
            return XCTFail("“explain it more simply” continues the conversation")
        }
        XCTAssertFalse(FoundationRoutingModel.repeatsContext(simpler, context: simplerContext), "Not an echo: \(simpler)")
        XCTAssertLessThanOrEqual(words(simpler), 130, simpler)

        guard case .conversation(let example) = try await turn("give me an example in Java") else {
            return XCTFail("A language example stays conversational")
        }
        let lowered = example.lowercased()
        XCTAssertTrue(["{", "class ", "public ", "extends ", "implements "].contains(where: lowered.contains)
                      && !FoundationRoutingModel.isDegenerate(example),
                      "A Java example is real code: \(example)")

        let action = try await turn("now open my OOP notes")
        guard case .simpleAction(let open, _) = action else { return XCTFail("Conversation → action: \(action)") }
        XCTAssertTrue([.openFile, .findFile].contains(open.kind), "\(open)")
        let target = (open.path ?? open.nameContains ?? "").lowercased()
        XCTAssertTrue(target.contains("oop"), "\(open)")
        XCTAssertNil(open.applicationName, "No app the user did not ask for")

        // Unusual phrasings the fast path does not claim still become one simple action, not a plan.
        let phrasings: [(String, RoutedAction.Kind)] = [("I need Safari open", .openApplication),
                                                        ("shove the budget spreadsheet into Finance", .move),
                                                        ("get Calculator going", .openApplication)]
        for (input, kind) in phrasings {
            let intent = try await router.route(input, context: "")
            guard case .simpleAction(let routed, _) = intent else { return XCTFail("\(input) → \(intent)") }
            XCTAssertEqual(routed.kind, kind, input)
        }
        print("CONVERSATION " + timings.joined(separator: " | "))
    }
}
#endif
