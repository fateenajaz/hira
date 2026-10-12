import Foundation

struct PhotoSimilarityPair: Codable, Sendable, Equatable {
    let firstAssetID: String
    let secondAssetID: String
    let distance: Float
}

struct PhotoSimilarityGroup: Identifiable, Codable, Sendable, Equatable {
    enum Classification: String, Codable, Sendable { case similar }
    let id: UUID
    let members: [PhotoAssetItem]
    let classification: Classification
    let closestDistance: Float

    init(id: UUID = UUID(), members: [PhotoAssetItem], closestDistance: Float) {
        self.id = id
        self.members = members
        classification = .similar
        self.closestDistance = closestDistance
    }
}
