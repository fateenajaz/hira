struct AgentCapability: Sendable, Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let description: String
    let risk: ActionRisk
}
