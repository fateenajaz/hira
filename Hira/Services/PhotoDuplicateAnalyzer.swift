import Foundation

struct PhotoDuplicateAnalyzer: Sendable {
    func groups(from assets: [PhotoAssetItem]) -> [PhotoDuplicateGroup] {
        struct Key: Hashable { let hash: String; let resourceType: String; let contentType: String }
        let candidates = assets.compactMap { asset -> (Key, PhotoAssetItem)? in
            guard asset.hashState == .available, let hash = asset.contentHash,
                  let resourceType = asset.canonicalResourceType,
                  let contentType = asset.canonicalContentType else { return nil }
            return (Key(hash: hash, resourceType: resourceType, contentType: contentType), asset)
        }
        return Dictionary(grouping: candidates, by: \.0).values.compactMap { values in
            let members = values.map(\.1)
            guard members.count > 1 else { return nil }
            let keeper = preferredAsset(in: members)
            let removable = members.filter { $0.localIdentifier != keeper.localIdentifier && !$0.isSpecial }
            return PhotoDuplicateGroup(
                members: members.sorted { $0.localIdentifier < $1.localIdentifier },
                recommendedAssetID: keeper.localIdentifier,
                recommendationReasons: reasons(for: keeper, among: members),
                removableAssetIDs: removable.map(\.localIdentifier).sorted(),
                estimatedReclaimableBytes: removable.compactMap(\.fileSize).reduce(0, +),
                specialAssetsExcluded: members.filter { $0.localIdentifier != keeper.localIdentifier && $0.isSpecial }.count
            )
        }.sorted { $0.members.map(\.localIdentifier).joined() < $1.members.map(\.localIdentifier).joined() }
    }

    func preferredAsset(in assets: [PhotoAssetItem]) -> PhotoAssetItem {
        precondition(!assets.isEmpty)
        return assets.sorted(by: isPreferred).first!
    }

    private func isPreferred(_ lhs: PhotoAssetItem, _ rhs: PhotoAssetItem) -> Bool {
        if lhs.isFavorite != rhs.isFavorite { return lhs.isFavorite }
        if lhs.isEdited != rhs.isEdited { return lhs.isEdited }
        if lhs.isRAW != rhs.isRAW { return lhs.isRAW }
        if lhs.isLivePhoto != rhs.isLivePhoto { return lhs.isLivePhoto }
        if lhs.pixelCount != rhs.pixelCount { return lhs.pixelCount > rhs.pixelCount }
        if (lhs.fileSize ?? 0) != (rhs.fileSize ?? 0) { return (lhs.fileSize ?? 0) > (rhs.fileSize ?? 0) }
        if lhs.creationDate != rhs.creationDate {
            return (lhs.creationDate ?? .distantFuture) < (rhs.creationDate ?? .distantFuture)
        }
        return lhs.localIdentifier < rhs.localIdentifier
    }

    private func reasons(for asset: PhotoAssetItem, among members: [PhotoAssetItem]) -> [String] {
        var reasons: [String] = ["Exact canonical-resource SHA-256 match"]
        if asset.isFavorite { reasons.append("Favourite is protected") }
        if asset.isEdited { reasons.append("Edited version is preserved") }
        if asset.isRAW { reasons.append("RAW original is preserved") }
        if asset.isLivePhoto { reasons.append("Live Photo is preserved") }
        if asset.pixelCount == members.map(\.pixelCount).max() { reasons.append("Highest resolution") }
        if asset.fileSize == members.compactMap(\.fileSize).max() { reasons.append("Richest known resource") }
        return reasons
    }
}
