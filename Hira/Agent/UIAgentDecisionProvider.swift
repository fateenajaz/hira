import Foundation
import FoundationModels

@MainActor
protocol UIAgentDecisionProviding: AnyObject {
    func decision(for context: UIAgentStepContext) async throws -> UIAgentDecision
}

@MainActor
final class FoundationUIAgentDecisionProvider: UIAgentDecisionProviding {
    @Generable enum DecisionKind: String { case action, visualFallback, done, needsUser, blocked }
    @Generable enum ActionKind: String { case press, setText, focus }
    @Generable struct GeneratedDecision {
        @Guide(description: "Choose done when the latest observation already satisfies the goal; otherwise choose action, needsUser, or blocked.")
        var decision: DecisionKind
        @Guide(description: "For action only: exactly one supported semantic action.")
        var action: ActionKind?
        @Guide(description: "For action only: copy the observation UUID exactly.")
        var observationID: String?
        @Guide(description: "For action only: copy exactly one handle from the latest observation.")
        var handle: String?
        @Guide(description: "Text for setText only; otherwise omit.")
        var text: String?
        @Guide(description: "A short user-visible reason, completion summary, question, or blocker.")
        var message: String
    }

    private let monitor: PerformanceMonitor
    init(monitor: PerformanceMonitor = .shared) { self.monitor = monitor }

    func decision(for context: UIAgentStepContext) async throws -> UIAgentDecision {
        let prompt = """
        Original user goal: \(ModelContextLimits.boundedText(context.userGoal, limit: ModelContextLimits.promptCharacters))
        Target application: \(context.targetApplication)
        Step: \(context.stepNumber) of \(context.maximumSteps)
        Previous step result: \(ModelContextLimits.boundedText(context.previousStepResult ?? "Initial observation", limit: 400))
        Available actions: press, setText, focus

        Accessibility is primary. Choose visualFallback only when the goal cannot continue from any reliable
        semantic control or visible AX state in this observation. Never request it speculatively.

        Mandatory completion check before choosing an action:
        - Compare the latest visible control values and state with the original goal.
        - If requested text is already the visible value of the writable control, choose done.
        - If exact quoted text is requested and an enabled control advertises setText with a different value,
          choose action/setText using that exact handle and exact quoted text. Existing content may be replaced.
        - Never propose setText with the same text already visible in that control.

        Latest bounded observation:
        \(context.observation.agentDescription())
        """
        var generated = try await generate(prompt, context: context)
        for _ in 0..<2 {
            guard let correction = correctionPrompt(for: generated, context: context) else { break }
            generated = try await generate("\(prompt)\n\nCorrection required:\n\(correction)", context: context)
        }
        return decode(generated)
    }

    private func makeSession() -> LanguageModelSession {
        LanguageModelSession(model: SystemLanguageModel.default, instructions: AgentInstructions.uiAgent)
    }

    private func generate(_ prompt: String, context: UIAgentStepContext) async throws -> GeneratedDecision {
        let options = GenerationOptions(maximumResponseTokens: min(2_048, 384 + context.userGoal.utf8.count))
        return try await monitor.measure(.model, operation: "ui_reasoning_step") {
            do {
                return try await makeSession().respond(to: prompt, generating: GeneratedDecision.self,
                    options: options).content
            } catch LanguageModelError.contextSizeExceeded {
                try Task.checkCancellation()
                // Retry reasoning only. The execution loop still validates each action against the same observation.
                let compact = """
                    Goal: \(context.userGoal)
                    Previous result: \(String((context.previousStepResult ?? "").prefix(240)))
                    Latest state: \(String(context.observation.agentDescription().prefix(1_200)))
                    """
                return try await makeSession().respond(to: compact, generating: GeneratedDecision.self,
                    options: options, contextOptions: ContextOptions(includeSchemaInPrompt: false)).content
            }
        }
    }

    private func correctionPrompt(for generated: GeneratedDecision,
                                  context: UIAgentStepContext) -> String? {
        if generated.decision == .action, generated.action == .setText,
           let handle = generated.handle, let text = generated.text,
           context.observation.elements.first(where: { $0.id == handle })?.value == text {
            return """
            Re-evaluate your proposed action against the same latest observation. The selected control's
            visible value already exactly equals the proposed text. Do not repeat setText. Choose done if
            that visible value satisfies the original goal; otherwise choose needsUser or blocked.
            """
        }
        let actionable = context.observation.elements.filter { !$0.actions.isEmpty }
        if generated.decision == .blocked, !actionable.isEmpty {
            let writable = actionable.first(where: { $0.enabled && $0.actions.contains(.setText) })
            let writableInstruction = writable.map {
                "The preferred enabled writable control is observationID=\(context.observation.id.uuidString), handle=\($0.id), role=\($0.role)."
            } ?? ""
            return """
            Re-evaluate the blocked decision against the same latest observation. It contains the following
            actionable semantic controls shown above. Use one of them when it can advance the original goal; remain
            blocked only when none can do so. The runtime-provided enabled and actions fields are authoritative;
            do not claim an enabled control is disabled or that an advertised action is unavailable. Do not
            invent a handle.
            \(writableInstruction)
            For an exact quoted-text goal, choose action/setText with the exact quoted text when this writable
            control's visible value differs. Existing different content is not a blocker.
            """
        }
        if generated.decision == .action,
           (generated.action == nil || generated.observationID == nil || generated.handle?.isEmpty != false) {
            return """
            The proposed action was incomplete. Re-evaluate the same latest observation and either return
            one complete action using its exact observation UUID and handle, or choose done, needsUser, or blocked.
            """
        }
        return nil
    }

    private func decode(_ generated: GeneratedDecision) -> UIAgentDecision {
        let message = String(generated.message.prefix(500))
        switch generated.decision {
        case .done: return .done(summary: message)
        case .needsUser: return .needsUser(question: message)
        case .blocked: return .blocked(explanation: message)
        case .visualFallback: return .visualFallback(reason: message)
        case .action:
            guard let rawObservation = generated.observationID,
                  let observationID = UUID(uuidString: rawObservation),
                  let kind = generated.action,
                  let handle = generated.handle, !handle.isEmpty else {
                return .blocked(explanation: "The model returned an incomplete typed UI action.")
            }
            let actionKind: UIControlActionDescriptor.Kind = switch kind {
            case .press: .press
            case .setText: .setText
            case .focus: .focus
            }
            return .action(UIAgentAction(observationID: observationID, kind: actionKind,
                handle: handle, text: generated.text, reason: message))
        }
    }
}
