import Foundation

struct PlannedAction: Identifiable, Codable, Sendable {
    var id = UUID()
    let operation: FileMutation
    var validationError: String?
    var validated = false
    var capability: AgentCapability { operation.capability }
}

struct ActionPlan: Identifiable, Codable, Sendable {
    enum Validation: String, Codable, Sendable { case pending, valid, invalid }
    var id = UUID()
    var createdAt = Date()
    let title: String
    let summary: String
    var actions: [PlannedAction]
    var validation: Validation = .pending
    var validationError: String?
    var highestRisk: ActionRisk { actions.map(\.capability.risk).max(by: { $0.rank < $1.rank }) ?? .safe }
    var riskSummary: String {
        let counts = Dictionary(grouping: actions, by: { $0.capability.name })
        return counts.keys.sorted().map { "\(counts[$0]!.count) \($0)" }.joined(separator: " · ")
    }
}

struct PreparedPlan: Sendable {
    var plan: ActionPlan
    let permission: RuntimePermission
    let steps: [PreparedMutation?]
}

extension ActionRisk {
    var rank: Int { switch self { case .safe: 0; case .sensitive: 1; case .destructive, .externalEffect: 2 } }
}
