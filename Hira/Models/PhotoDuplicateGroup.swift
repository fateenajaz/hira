import Foundation

struct PhotoDuplicateGroup: Identifiable, Codable, Sendable, Equatable {
    enum Classification: String, Codable, Sendable { case exact }
    let id: UUID
    let members: [PhotoAssetItem]
    let classification: Classification
    let recommendedAssetID: String
    let recommendationReasons: [String]
    let removableAssetIDs: [String]
    let estimatedReclaimableBytes: Int64
    let specialAssetsExcluded: Int

    init(id: UUID = UUID(), members: [PhotoAssetItem], recommendedAssetID: String,
         recommendationReasons: [String], removableAssetIDs: [String],
         estimatedReclaimableBytes: Int64, specialAssetsExcluded: Int) {
        self.id = id
        self.members = members
        classification = .exact
        self.recommendedAssetID = recommendedAssetID
        self.recommendationReasons = recommendationReasons
        self.removableAssetIDs = removableAssetIDs
        self.estimatedReclaimableBytes = estimatedReclaimableBytes
        self.specialAssetsExcluded = specialAssetsExcluded
    }
}
