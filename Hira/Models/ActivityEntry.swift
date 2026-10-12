import Foundation
struct ActivityEntry: Identifiable, Sendable, Codable {
    enum Status: String, Sendable, Codable { case allowed, denied, failed, cancelled, proposed, approved, rejected, executed, undone
        case planCreated = "plan created", planValidated = "plan validated", planRejected = "plan rejected", planApproved = "plan approved"
        case rollbackStarted = "rollback started", rollbackSucceeded = "rollback succeeded", rollbackFailed = "rollback failed"
        case fileDeletedToRecovery = "file deleted to recovery", fileRestored = "file restored" }
    var id = UUID()
    var timestamp = Date()
    let action: AgentAction
    let status: Status
    let summary: String
}
