import Foundation
struct AgentAction: Identifiable, Sendable, Codable {
    var id = UUID()
    var timestamp = Date()
    let capability: AgentCapability
    let query: String?
    let resource: String
}
