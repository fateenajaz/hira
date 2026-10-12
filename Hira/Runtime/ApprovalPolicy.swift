import Foundation

/// Decides when Hira itself asks before acting. It never widens what `TaskPolicy` permits:
/// credential/OTP/payment text is rejected before a plan exists, secure fields and system security
/// UI are refused by the control layer, and macOS TCC prompts can never be approved by Hira.
enum ApprovalPolicy {
    /// Whether a validated plan needs the up-front "Hira wants to…" review.
    static func requiresPlanReview(_ plan: TaskPlan, mode: ApprovalMode) -> Bool {
        switch mode {
        case .ask: true
        // Smart and Auto run the plan; risky individual steps still pause at their own gate.
        case .smart, .auto: false
        }
    }

    /// Whether one step must stop for Allow Once before it executes.
    static func requiresStepApproval(_ step: TaskStep, mode: ApprovalMode, autoIrreversible: Bool) -> Bool {
        guard step.externalEffect != nil else { return false }
        switch mode {
        case .ask, .smart:
            return true
        case .auto:
            // Hira's own deletion is recoverable (moved to Hira recovery, restorable from History),
            // so Auto performs it. Truly irreversible or external effects follow the explicit setting.
            if isRecoverableDestruction(step) { return false }
            return !autoIrreversible
        }
    }

    /// A destructive step that Hira can fully restore (never a permanent erase or external effect).
    static func isRecoverableDestruction(_ step: TaskStep) -> Bool {
        step.capabilityIdentifier == CapabilityRegistry.delete.id
            && step.externalEffect?.hasPrefix("Destructive action") == true
    }
}
