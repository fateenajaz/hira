import Foundation
import FoundationModels

@MainActor
final class FoundationVisualDecisionProvider: MultimodalDecisionProviding {
    @Generable enum DecisionKind: String { case semanticAction, primaryClick, done, needsUser, blocked }
    @Generable enum SemanticKind: String { case press, setText, focus }
    @Generable struct GeneratedDecision {
        var decision: DecisionKind
        @Guide(description: "For semanticAction, copy an exact AX handle.") var handle: String?
        var semanticAction: SemanticKind?
        var text: String?
        @Guide(description: "For primaryClick only, normalized upper-left X from 0 through 1.") var x: Double?
        @Guide(description: "For primaryClick only, normalized upper-left Y from 0 through 1.") var y: Double?
        @Guide(description: "For primaryClick only, normalized width greater than zero.") var width: Double?
        @Guide(description: "For primaryClick only, normalized height greater than zero.") var height: Double?
        @Guide(description: "Confidence from 0 through 1.") var confidence: Double?
        var message: String
        var associatedText: String?
    }

    private let monitor: PerformanceMonitor
    init(monitor: PerformanceMonitor = .shared) { self.monitor = monitor }

    func decision(goal: String, observation: HybridUIObservation,
                  previousStepResult: String?) async throws -> HybridAgentDecision {
        let session = LanguageModelSession(model: SystemLanguageModel.default,
            instructions: """
            You are Hira's local visual fallback reasoner. Accessibility elements are authoritative and always
            preferred. Use primaryClick only when no reliable AX action can advance the goal. Never target
            permission, password, authentication, Keychain, Touch ID, purchase, send, delete, or security UI.
            Return exactly one action. Coordinates are normalized within the attached target window only.
            """)
        let text = """
        Goal: \(ModelContextLimits.boundedText(goal, limit: ModelContextLimits.promptCharacters))
        Previous result: \(previousStepResult ?? "None")
        Target: \(observation.semantic.targetApplication)
        AX observation (preferred):
        \(observation.semantic.agentDescription())
        Bounded local OCR:
        \(observation.visual.boundedOCRDescription())
        Visual observation ID: \(observation.visual.id.uuidString)
        """
        let attachment = Attachment(imageURL: observation.visual.imageURL).label("Authorised target window")
        let generated = try await monitor.measure(.model, operation: "visual_reasoning_step") {
            try await session.respond(generating: GeneratedDecision.self) {
                text
                attachment
            }.content
        }
        let message = String(generated.message.prefix(500))
        switch generated.decision {
        case .done: return .done(message)
        case .needsUser: return .needsUser(message)
        case .blocked: return .blocked(message)
        case .semanticAction:
            guard let handle = generated.handle, let action = generated.semanticAction else {
                return .blocked("The visual model returned an incomplete semantic action.")
            }
            let kind: UIControlActionDescriptor.Kind = switch action {
            case .press: .press
            case .setText: .setText
            case .focus: .focus
            }
            return .semantic(UIAgentAction(observationID: observation.semantic.id, kind: kind,
                handle: handle, text: generated.text, reason: message))
        case .primaryClick:
            guard let x = generated.x, let y = generated.y,
                  let width = generated.width, let height = generated.height else {
                return .blocked("The visual model returned an incomplete visual target.")
            }
            let bounds = NormalizedControlRect(x: x, y: y, width: width, height: height)
            guard bounds.isValid else { return .blocked("The visual model returned an out-of-range target.") }
            return .visualTarget(VisualTargetProposal(observationID: observation.visual.id,
                bounds: bounds, description: message, associatedText: generated.associatedText,
                confidence: min(max(generated.confidence ?? 0, 0), 1)))
        }
    }
}
