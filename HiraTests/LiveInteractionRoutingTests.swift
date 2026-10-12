#if DEBUG
import XCTest
@testable import Hira

/// Opt-in: the real on-device routing model classifies conversation, simple actions, file organisation,
/// and follow-ups. It only routes — nothing is executed — so it is safe to run on a real Mac.
/// Create /tmp/hira-v13-live-routing to run.
@MainActor
final class LiveInteractionRoutingTests: XCTestCase {
    func testRealModelRoutesConversationActionsAndFollowUps() async throws {
        guard FileManager.default.fileExists(atPath: "/tmp/hira-v13-live-routing") else {
            throw XCTSkip("Create /tmp/hira-v13-live-routing to run the real routing model.")
        }
        let model = FoundationRoutingModel()
        let router = InteractionRouter(model: model)
        model.prepare()
        var timings: [String] = []
        func route(_ input: String, context: String = "") async throws -> InteractionIntent {
            let start = Date()
            var firstPartial: Date?
            let intent = try await router.route(input, context: context) { _ in if firstPartial == nil { firstPartial = Date() } }
            timings.append(String(format: "%@: first %.0f ms, total %.0f ms", input,
                                  (firstPartial ?? Date()).timeIntervalSince(start) * 1000, Date().timeIntervalSince(start) * 1000))
            return intent
        }

        // Conversation is answered directly; no planner, no action.
        guard case .conversation(let answer) = try await route("What is recursion?") else {
            return XCTFail("A factual question must be answered as conversation")
        }
        XCTAssertGreaterThan(answer.count, 20)

        // Follow-up uses the bounded context.
        let context = "Earlier in this conversation (for reference only):\n- The user said: What is recursion?\n- You replied: \(answer.prefix(300))"
        guard case .conversation(let example) = try await route("Give me a Python example.", context: context) else {
            return XCTFail("A follow-up question must stay conversational")
        }
        // Context understanding: the follow-up stays on the discussed topic and is not a copy of the answer.
        let lowered = example.lowercased()
        XCTAssertTrue(["recurs", "factorial", "fibonacci", "def "].contains(where: lowered.contains), example)
        XCTAssertFalse(FoundationRoutingModel.repeatsContext(example, context: context), "Follow-up must not echo the previous answer")

        // Simple action fast path: one typed action, no TaskPlanner.
        guard case .simpleAction(let open, _) = try await route("Open Calculator") else {
            return XCTFail("Opening an app is a simple action")
        }
        XCTAssertEqual(open.kind, .openApplication)
        XCTAssertEqual(open.applicationName?.lowercased(), "calculator")

        // File organisation: semantic selection, deterministic execution later.
        guard case .simpleAction(let routedMove, _) = try await route("Move all the PDFs from Downloads into Documents/PDFs") else {
            return XCTFail("Moving files is a simple action")
        }
        // What executes is the routed action after the builder's deterministic normalisation.
        let move = SimpleActionBuilder.fillingFromPhrasing(routedMove, input: "Move all the PDFs from Downloads into Documents/PDFs")
        XCTAssertEqual(move.kind, .move)
        XCTAssertTrue((move.sourceFolder ?? "").localizedCaseInsensitiveContains("downloads"), "\(move)")
        XCTAssertEqual(move.fileExtension?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")), "pdf")
        XCTAssertTrue((move.destination ?? "").localizedCaseInsensitiveContains("pdfs"), "\(move)")

        // Referent: "open it" uses the context path.
        let fileContext = "Files the user just referred to (use these exact paths for “it/them/those”): Documents/CV_2026.pdf"
        guard case .simpleAction(let openIt, _) = try await route("Open it.", context: fileContext) else {
            return XCTFail("“Open it” with a known file is a simple action")
        }
        XCTAssertEqual(openIt.kind, .openFile)
        let builder = SimpleActionBuilder(files: HiraRuntime(folders: FolderAccessManager(), logger: ActivityLogger()),
                                          referents: ConversationReferents(lastFiles: ["Documents/CV_2026.pdf"]))
        XCTAssertEqual(builder.substitutingReferents(in: openIt, input: "Open it.").path, "Documents/CV_2026.pdf")

        // Hira-owned command never reaches the model.
        let undo = try await route("undo that")
        XCTAssertEqual(undo, .hiraCommand(.undoLast))
        print("ROUTING " + timings.joined(separator: " | "))
    }
}
#endif
