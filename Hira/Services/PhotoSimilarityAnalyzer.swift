import Foundation

struct PhotoSimilarityConfiguration: Sendable, Equatable {
    /// Conservative initial Vision revision-2 distance. It is internal and testable, not a universal claim.
    var maximumDistance: Float = 0.12
}

struct PhotoSimilarityAnalyzer: Sendable {
    let configuration: PhotoSimilarityConfiguration
    init(configuration: PhotoSimilarityConfiguration = .init()) { self.configuration = configuration }

    func groups(assets: [PhotoAssetItem], pairs: [PhotoSimilarityPair]) -> [PhotoSimilarityGroup] {
        let known = Dictionary(uniqueKeysWithValues: assets.map { ($0.localIdentifier, $0) })
        let accepted = pairs.filter {
            $0.distance <= configuration.maximumDistance && $0.firstAssetID != $0.secondAssetID
                && known[$0.firstAssetID] != nil && known[$0.secondAssetID] != nil
        }
        var adjacency: [String: Set<String>] = [:]
        for pair in accepted {
            adjacency[pair.firstAssetID, default: []].insert(pair.secondAssetID)
            adjacency[pair.secondAssetID, default: []].insert(pair.firstAssetID)
        }
        var visited = Set<String>()
        var result: [PhotoSimilarityGroup] = []
        for start in adjacency.keys.sorted() where !visited.contains(start) {
            var stack = [start]
            var identifiers = Set<String>()
            while let current = stack.popLast(), visited.insert(current).inserted {
                identifiers.insert(current)
                stack.append(contentsOf: adjacency[current, default: []].filter { !visited.contains($0) })
            }
            let members = identifiers.compactMap { known[$0] }.sorted { $0.localIdentifier < $1.localIdentifier }
            guard members.count > 1 else { continue }
            let distances = accepted.filter { identifiers.contains($0.firstAssetID) && identifiers.contains($0.secondAssetID) }.map(\.distance)
            result.append(PhotoSimilarityGroup(members: members, closestDistance: distances.min() ?? configuration.maximumDistance))
        }
        return result
    }
}
