import Foundation
import Observation

@MainActor @Observable
final class PlanProposalManager {
    private(set) var pendingPlan: ActionPlan?
    private var decision: CheckedContinuation<Bool, Never>?
    let coordinator: PlanCoordinator
    private let folders: any FolderPermissionProviding
    private let logger: ActivityLogger

    init(coordinator: PlanCoordinator, folders: any FolderPermissionProviding, logger: ActivityLogger) {
        self.coordinator = coordinator
        self.folders = folders
        self.logger = logger
    }

    struct Outcome {
        let response: String
        var notice: String?
    }

    func propose(title: String, summary: String, operations: [FileMutation]) async -> Outcome {
        do {
            try coordinator.transactions.store?.checkHealth()
            let permission = try folders.permission()
            let prepared = await coordinator.validate(title: title, summary: summary, operations: operations, permission: permission)
            let plan = prepared.plan
            let capability = plan.actions.max(by: { $0.capability.risk.rank < $1.capability.risk.rank })?.capability ?? CapabilityRegistry.list
            let audit = AgentAction(capability: capability, query: nil, resource: permission.root.lastPathComponent)
            logger.record(ActivityEntry(action: audit, status: .planCreated, summary: "\(plan.title): \(plan.actions.count) actions"))
            logger.record(ActivityEntry(action: audit, status: plan.validation == .valid ? .planValidated : .planRejected,
                summary: plan.validation == .valid ? plan.riskSummary : validationFailure(plan)))
            guard try folders.permission().id == permission.id else { throw MutationError.wrongScope }
            let approved = await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    guard !Task.isCancelled else { continuation.resume(returning: false); return }
                    decision = continuation
                    pendingPlan = plan
                }
            } onCancel: {
                Task { @MainActor in self.resolve(id: plan.id, approved: false) }
            }
            guard plan.validation == .valid else {
                let message = "Plan rejected. No actions executed. " + validationFailure(plan)
                return Outcome(response: message, notice: message)
            }
            guard approved else {
                let message = "Plan cancelled: \(plan.title). None of its actions executed."
                logger.record(ActivityEntry(action: audit, status: .planRejected, summary: message))
                return Outcome(response: message, notice: message)
            }
            logger.record(ActivityEntry(action: audit, status: .planApproved, summary: plan.title + " · " + plan.riskSummary))
            try coordinator.transactions.store?.checkHealth()
            guard try folders.permission().id == permission.id else { throw MutationError.wrongScope }
            let group = try await coordinator.execute(prepared)
            if group.status == .completed {
                return Outcome(response: "Plan completed after user approval: \(plan.title), \(group.actions.count) actions. History contains the group and Undo Plan. Deleted files remain recoverable.")
            }
            let message = "Plan \(group.status.rawValue). \(group.error ?? "") Check History for each execution and rollback result; do not assume every change was undone."
            return Outcome(response: message, notice: message)
        } catch {
            let message = "Plan could not complete. Inspect History before retrying. \(error.localizedDescription)"
            return Outcome(response: message, notice: message)
        }
    }

    func resolve(id: UUID, approved: Bool) {
        guard let pending = pendingPlan, pending.id == id, let decision else { return }
        self.decision = nil
        pendingPlan = nil
        decision.resume(returning: approved && pending.validation == .valid)
    }

    func cancel() { if let id = pendingPlan?.id { resolve(id: id, approved: false) } }

    private func validationFailure(_ plan: ActionPlan) -> String {
        if let error = plan.validationError { return error }
        return plan.actions.enumerated().compactMap { index, action in
            action.validationError.map { "Action \(index + 1) (\(action.operation.summary)): \($0)" }
        }.joined(separator: "\n")
    }
}
