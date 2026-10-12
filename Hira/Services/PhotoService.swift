import AppKit
import Foundation
import Photos
import UniformTypeIdentifiers

private final class PhotoImageRequestBox: @unchecked Sendable {
    private let lock = NSLock()
    private let manager: PHImageManager
    private var value = PHInvalidImageRequestID
    private var cancelled = false
    init(manager: PHImageManager) { self.manager = manager }
    func set(_ requestID: PHImageRequestID) {
        let shouldCancel = lock.withLock { value = requestID; return cancelled }
        if shouldCancel { manager.cancelImageRequest(requestID) }
    }
    func cancel() {
        let requestID = lock.withLock { cancelled = true; return value }
        if requestID != PHInvalidImageRequestID { manager.cancelImageRequest(requestID) }
    }
}

enum PhotoAuthorizationState: String, Codable, Sendable {
    case notDetermined, authorized, limited, denied, restricted
    var canReadWrite: Bool { self == .authorized || self == .limited }
}

enum PhotoServiceError: LocalizedError {
    case notAuthorized
    case unknownAssets
    case thumbnailUnavailable
    case deletionFailed
    var errorDescription: String? {
        switch self {
        case .notAuthorized: "Photos access is not authorised."
        case .unknownAssets: "The deletion plan contains an asset that is no longer available. Rescan Photos."
        case .thumbnailUnavailable: "A local thumbnail is unavailable."
        case .deletionFailed: "Photos could not complete the deletion change."
        }
    }
}

@MainActor
protocol PhotoLibraryServicing: AnyObject, Sendable {
    func authorizationStatus() -> PhotoAuthorizationState
    func requestAuthorization() async -> PhotoAuthorizationState
    func fetchImageAssets() async throws -> [PhotoAssetItem]
    func hashLocalCanonicalResource(for assetID: String) async -> (hash: String?, state: PhotoHashState)
    func similarityPairs(for assets: [PhotoAssetItem], maximumConcurrency: Int,
                         progress: @escaping @MainActor (Int, Int) -> Bool) async throws -> [PhotoSimilarityPair]
    func thumbnail(for assetID: String, targetSize: CGSize) async throws -> NSImage
    func releaseCachedImages()
    func releaseScanResources()
    func deleteAssets(with identifiers: [String]) async throws
}

extension PhotoLibraryServicing {
    func releaseCachedImages() {}
    func releaseScanResources() {}
}

/// The only type that fetches and mutates the PhotoKit library.
@MainActor
final class PhotoService: PhotoLibraryServicing {
    private struct HashCacheKey: Hashable {
        let assetID: String
        let modified: Date?
        let size: Int64?
        let filename: String
        let resourceType: String
        let contentType: String
    }
    private let resourceHasher: PhotoHashingService
    private let similarityService: PhotoSimilarityService
    private let resourcePolicy: ResourcePolicy
    private let imageManager = PHCachingImageManager()
    private var resourcesByID: [String: PHAssetResource] = [:]
    private var hashKeysByID: [String: HashCacheKey] = [:]
    private var hashCache = BoundedCache<HashCacheKey, String>(capacity: 2_000)

    init(resourceHasher: PhotoHashingService = .init(), similarityService: PhotoSimilarityService = .init(),
         resourcePolicy: ResourcePolicy = .shared) {
        self.resourceHasher = resourceHasher
        self.similarityService = similarityService
        self.resourcePolicy = resourcePolicy
    }

    func authorizationStatus() -> PhotoAuthorizationState {
        Self.map(PHPhotoLibrary.authorizationStatus(for: .readWrite))
    }

    func requestAuthorization() async -> PhotoAuthorizationState {
        let current = authorizationStatus()
        guard current == .notDetermined else { return current }
        return Self.map(await PHPhotoLibrary.requestAuthorization(for: .readWrite))
    }

    func fetchImageAssets() async throws -> [PhotoAssetItem] {
        guard authorizationStatus().canReadWrite else { throw PhotoServiceError.notAuthorized }
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        let result = PHAsset.fetchAssets(with: .image, options: options)
        var items: [PhotoAssetItem] = []
        var fetchedResources: [String: PHAssetResource] = [:]
        var fetchedHashKeys: [String: HashCacheKey] = [:]
        for index in 0..<result.count {
            if index.isMultiple(of: 100) {
                try Task.checkCancellation()
                await Task.yield()
            }
            let asset = result.object(at: index)
            let resources = PHAssetResource.assetResources(for: asset)
            let live = asset.mediaSubtypes.contains(.photoLive)
            let edited = asset.hasAdjustments || resources.contains { $0.type == .adjustmentData || $0.type == .adjustmentBasePhoto }
            let raw = resources.contains { $0.contentType.conforms(to: .rawImage) || $0.type == .alternatePhoto }
            let canonical = Self.canonicalResource(resources: resources, isSpecial: live || edited || raw)
            let identifier = asset.localIdentifier
            if let canonical {
                fetchedResources[identifier] = canonical
                fetchedHashKeys[identifier] = HashCacheKey(assetID: identifier, modified: asset.modificationDate,
                    size: canonical.dataSize.map(Int64.init), filename: canonical.filename ?? "",
                    resourceType: Self.resourceName(canonical.type), contentType: canonical.contentType.identifier)
            }
            items.append(PhotoAssetItem(
                localIdentifier: identifier,
                mediaType: .image,
                pixelWidth: asset.pixelWidth,
                pixelHeight: asset.pixelHeight,
                creationDate: asset.creationDate,
                modificationDate: asset.modificationDate,
                isFavorite: asset.isFavorite,
                isHidden: asset.isHidden,
                burstIdentifier: asset.burstIdentifier,
                filename: canonical?.filename,
                fileSize: canonical?.dataSize.map(Int64.init),
                isEdited: edited,
                isLivePhoto: live,
                isRAW: raw,
                canonicalResourceType: canonical.map { Self.resourceName($0.type) },
                canonicalContentType: canonical?.contentType.identifier,
                contentHash: nil,
                hashState: canonical == nil ? .unsupported : .pending
            ))
        }
        resourcesByID = fetchedResources
        hashKeysByID = fetchedHashKeys
        return items
    }

    func hashLocalCanonicalResource(for assetID: String) async -> (hash: String?, state: PhotoHashState) {
        guard let resource = resourcesByID[assetID], let key = hashKeysByID[assetID] else { return (nil, .unsupported) }
        if let cached = hashCache.value(for: key) { return (cached, .available) }
        let result = await resourceHasher.hash(resource: resource)
        if result.state == .available, let hash = result.hash { hashCache.insert(hash, for: key) }
        return result
    }

    func similarityPairs(for assets: [PhotoAssetItem], maximumConcurrency: Int,
                         progress: @escaping @MainActor (Int, Int) -> Bool) async throws -> [PhotoSimilarityPair] {
        try await similarityService.pairs(for: assets, imageProvider: { [weak self] identifier, size in
            guard let self else { throw CancellationError() }
            let image = try await self.thumbnail(for: identifier, targetSize: size)
            var proposed = CGRect(origin: .zero, size: image.size)
            return image.cgImage(forProposedRect: &proposed, context: nil, hints: nil)
        }, maximumConcurrency: maximumConcurrency,
           concurrencyProvider: { [resourcePolicy] in resourcePolicy.decision(for: .utility).recommendedConcurrency },
           progress: progress)
    }

    func thumbnail(for assetID: String, targetSize: CGSize) async throws -> NSImage {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: nil).firstObject else {
            throw PhotoServiceError.thumbnailUnavailable
        }
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = false
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .exact
        let requestBox = PhotoImageRequestBox(manager: imageManager)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let requestID = imageManager.requestImage(for: asset, targetSize: targetSize, contentMode: .aspectFill, options: options) { image, info in
                    if info?[PHImageResultIsDegradedKey] as? Bool == true { return }
                    if info?[PHImageCancelledKey] as? Bool == true { continuation.resume(throwing: CancellationError()) }
                    else if let image { continuation.resume(returning: image) }
                    else { continuation.resume(throwing: (info?[PHImageErrorKey] as? Error) ?? PhotoServiceError.thumbnailUnavailable) }
                }
                requestBox.set(requestID)
            }
        } onCancel: {
            requestBox.cancel()
        }
    }

    func releaseCachedImages() { imageManager.stopCachingImagesForAllAssets() }
    func releaseScanResources() {
        resourcesByID.removeAll(keepingCapacity: false)
        hashKeysByID.removeAll(keepingCapacity: false)
    }

    func deleteAssets(with identifiers: [String]) async throws {
        guard authorizationStatus().canReadWrite else { throw PhotoServiceError.notAuthorized }
        let unique = Array(Set(identifiers)).sorted()
        guard !unique.isEmpty else { return }
        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: unique, options: nil)
        guard fetched.count == unique.count else { throw PhotoServiceError.unknownAssets }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.deleteAssets(fetched)
            }
        } catch { throw PhotoServiceError.deletionFailed }
        for id in unique { resourcesByID[id] = nil; hashKeysByID[id] = nil }
    }

    private static func map(_ status: PHAuthorizationStatus) -> PhotoAuthorizationState {
        switch status {
        case .notDetermined: .notDetermined
        case .restricted: .restricted
        case .denied: .denied
        case .authorized: .authorized
        case .limited: .limited
        @unknown default: .denied
        }
    }

    private static func canonicalResource(resources: [PHAssetResource], isSpecial: Bool) -> PHAssetResource? {
        guard !isSpecial else { return nil }
        let originals = resources.filter { $0.type == .photo }
        if originals.count == 1 { return originals[0] }
        let fullSize = resources.filter { $0.type == .fullSizePhoto }
        return fullSize.count == 1 && resources.allSatisfy { $0.type != .alternatePhoto && $0.type != .pairedVideo } ? fullSize[0] : nil
    }

    private static func resourceName(_ type: PHAssetResourceType) -> String {
        switch type {
        case .photo: "photo"
        case .fullSizePhoto: "fullSizePhoto"
        default: "unsupported"
        }
    }
}
