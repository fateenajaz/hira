import CoreGraphics
import Foundation
import Vision

private struct PhotoFeatureKey: Hashable, Sendable {
    let identifier: String
    let width: Int
    let height: Int
    let modificationDate: Date?
    let creationDate: Date?
    let fileSize: Int64?
    let filename: String?
    let resourceType: String?
    let contentType: String?
}

private final class PhotoFeaturePrint: @unchecked Sendable {
    let observation: VNFeaturePrintObservation
    init(_ observation: VNFeaturePrintObservation) { self.observation = observation }
}

private actor PhotoFeaturePrintCache {
    private var cache = BoundedCache<PhotoFeatureKey, PhotoFeaturePrint>(capacity: 750)
    func value(for key: PhotoFeatureKey) -> PhotoFeaturePrint? { cache.value(for: key) }
    func insert(_ value: PhotoFeaturePrint, for key: PhotoFeatureKey) { cache.insert(value, for: key) }
}

/// Generates local Vision revision-2 feature prints with bounded concurrency and never retains thumbnails.
final class PhotoSimilarityService: @unchecked Sendable {
    private let targetSize = CGSize(width: 256, height: 256)
    private let cache = PhotoFeaturePrintCache()

    @MainActor
    func pairs(for assets: [PhotoAssetItem],
               imageProvider: @escaping @MainActor @Sendable (String, CGSize) async throws -> CGImage?,
               maximumConcurrency: Int,
               concurrencyProvider: @escaping @Sendable () async -> Int,
               progress: @escaping @MainActor (Int, Int) -> Bool) async throws -> [PhotoSimilarityPair] {
        let candidates = assets.filter { $0.pixelWidth > 0 && $0.pixelHeight > 0 }
        let prints = try await BoundedConcurrency.map(candidates, limit: maximumConcurrency,
            limitProvider: concurrencyProvider,
            progress: { completed, total in
                let shouldContinue = await MainActor.run { progress(completed, total) }
                if !shouldContinue { throw CancellationError() }
            }, operation: { [cache, targetSize] asset in
                try Task.checkCancellation()
                let key = PhotoFeatureKey(identifier: asset.localIdentifier, width: asset.pixelWidth,
                    height: asset.pixelHeight, modificationDate: asset.modificationDate,
                    creationDate: asset.creationDate, fileSize: asset.fileSize, filename: asset.filename,
                    resourceType: asset.canonicalResourceType, contentType: asset.canonicalContentType)
                if let cached = await cache.value(for: key) { return (asset.localIdentifier, Optional(cached)) }
                guard let image = try await imageProvider(asset.localIdentifier, targetSize) else {
                    return (asset.localIdentifier, nil as PhotoFeaturePrint?)
                }
                try Task.checkCancellation()
                let request = VNGenerateImageFeaturePrintRequest()
                request.revision = VNGenerateImageFeaturePrintRequestRevision2
                request.imageCropAndScaleOption = .scaleFit
                try VNImageRequestHandler(cgImage: image).perform([request])
                guard let observation = request.results?.first else { return (asset.localIdentifier, nil as PhotoFeaturePrint?) }
                let result = PhotoFeaturePrint(observation)
                await cache.insert(result, for: key)
                return (asset.localIdentifier, result)
            })
        let available = prints.compactMap { identifier, value in value.map { (identifier, $0) } }
        return try await Task.detached(priority: .utility) { try Self.computePairs(available) }.value
    }

    private static func computePairs(_ prints: [(String, PhotoFeaturePrint)]) throws -> [PhotoSimilarityPair] {
        var pairs: [PhotoSimilarityPair] = []
        for first in prints.indices {
            for second in prints.indices where second > first {
                try Task.checkCancellation()
                var distance: Float = 0
                try prints[first].1.observation.computeDistance(&distance, to: prints[second].1.observation)
                pairs.append(PhotoSimilarityPair(firstAssetID: prints[first].0, secondAssetID: prints[second].0, distance: distance))
            }
        }
        return pairs
    }
}
