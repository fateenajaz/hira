import Foundation

struct PhotoDeletionPlan: Identifiable, Codable, Sendable, Equatable {
    enum Validation: String, Codable, Sendable { case valid, invalid }
    var id = UUID()
    var createdAt = Date()
    let title: String
    let groupIDs: [UUID]
    let assetIDsToDelete: [String]
    let assetIDsToKeep: [String]
    let estimatedBytes: Int64
    let specialAssetsExcluded: Int
    let risk: ActionRisk
    let validation: Validation
    let validationError: String?
}
