import Foundation

struct GroupAction: Identifiable, Codable, Sendable {
    enum Execution: String, Codable, Sendable { case notExecuted = "not executed", executing, executed, failed, interrupted }
    enum Rollback: String, Codable, Sendable { case notAttempted = "not attempted", started, succeeded, failed }
    var id: UUID { action.id }
    let action: PlannedAction
    var execution: Execution = .notExecuted
    var transactionID: UUID?
    var error: String?
    var rollback: Rollback = .notAttempted
    var rollbackError: String?
}

struct TransactionGroup: Identifiable, Codable, Sendable {
    enum Status: String, Codable, Sendable {
        case approved, executing, completed, failed, rollingBack = "rolling back"
        case rolledBack = "rolled back", partiallyRolledBack = "partially rolled back", undone, interrupted
    }
    let id: UUID
    let plan: ActionPlan
    let permission: RuntimePermission
    var timestamp = Date()
    var actions: [GroupAction]
    var status: Status = .approved
    var error: String?
    var canUndo: Bool { [.completed, .partiallyRolledBack, .failed].contains(status) && actions.contains { $0.execution == .executed && $0.rollback != .succeeded } }
}
