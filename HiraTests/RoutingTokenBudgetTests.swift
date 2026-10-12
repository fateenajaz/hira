import FoundationModels
import XCTest
@testable import Hira

/// The on-device model has a small context window (4,096 tokens on this OS). Router instructions,
/// the structured-output schema, the largest allowed conversation context, the user's input, and
/// room for the answer must always fit, or long conversations fail with "exceeds context size".
/// Token counting does not run inference.
@MainActor
final class RoutingTokenBudgetTests: XCTestCase {
    func testRouterPromptAlwaysFitsTheModelContext() async throws {
        let model = SystemLanguageModel.default
        guard model.isAvailable else { throw XCTSkip("On-device model unavailable") }
        let instructions = try await model.tokenCount(for: Instructions(FoundationRoutingModel.instructions))
        let schema = try await model.tokenCount(for: FoundationRoutingModel.GeneratedRoute.generationSchema)
        let worstContext = String(repeating: "word ", count: ConversationSession.promptCharacters / 5)
        let worstInput = String(repeating: "word ", count: FoundationRoutingModel.maximumInputCharacters / 5)
        let prompt = try await model.tokenCount(for: Prompt("Now: 2026-01-01T00:00:00Z (Europe/London)\n\(worstContext)\nUser: \(worstInput)"))
        let reserve = FoundationRoutingModel.reservedResponseTokens
        let total = instructions + schema + prompt + reserve
        print("TOKENS instructions \(instructions) schema \(schema) worst-prompt \(prompt) reserve \(reserve) = \(total) / \(model.contextSize)")
        XCTAssertLessThanOrEqual(total, model.contextSize, "Router prompt can overflow the on-device context")
    }
}
