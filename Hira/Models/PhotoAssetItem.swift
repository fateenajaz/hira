import Foundation

enum PhotoAssetKind: String, Codable, Sendable { case image }
enum PhotoHashState: String, Codable, Sendable { case pending, available, requiresDownload, unsupported, failed }

/// Lightweight PhotoKit metadata. Image bytes and thumbnails are never persisted in this model.
struct PhotoAssetItem: Identifiable, Codable, Sendable, Hashable {
    var id: String { localIdentifier }
    let localIdentifier: String
    let mediaType: PhotoAssetKind
    let pixelWidth: Int
    let pixelHeight: Int
    let creationDate: Date?
    let modificationDate: Date?
    let isFavorite: Bool
    let isHidden: Bool
    let burstIdentifier: String?
    let filename: String?
    let fileSize: Int64?
    let isEdited: Bool
    let isLivePhoto: Bool
    let isRAW: Bool
    let canonicalResourceType: String?
    let canonicalContentType: String?
    var contentHash: String?
    var hashState: PhotoHashState

    var pixelCount: Int64 { Int64(pixelWidth) * Int64(pixelHeight) }
    var isSpecial: Bool { isFavorite || isEdited || isLivePhoto || isRAW }
}

struct PhotoScanSummary: Codable, Sendable, Equatable {
    let scannedAssets: Int
    let exactDuplicateGroups: Int
    let removableCandidates: Int
    let estimatedBytes: Int64
    let similarGroups: Int
    let specialAssetsExcluded: Int
    let requiresDownload: Int

    func modelOutput() -> String {
        "{\"scannedAssets\":\(scannedAssets),\"exactDuplicateGroups\":\(exactDuplicateGroups),\"removableCandidates\":\(removableCandidates),\"estimatedBytes\":\(estimatedBytes),\"similarGroups\":\(similarGroups),\"specialAssetsExcluded\":\(specialAssetsExcluded),\"requiresDownload\":\(requiresDownload)}"
    }
}
