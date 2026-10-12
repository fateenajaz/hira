import Foundation

struct PendingAction: Identifiable, Sendable {
    let id: UUID
    let timestamp: Date
    let operation: FileMutation
    let folderName: String
    var capability: AgentCapability { operation.capability }
    var title: String { capability.name }
    var risk: ActionRisk { capability.risk }
}
