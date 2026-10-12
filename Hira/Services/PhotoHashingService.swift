import CryptoKit
import Foundation
import Photos

private final class LockedPhotoHasher: @unchecked Sendable {
    private let lock = NSLock()
    private var hasher = SHA256()
    func update(_ data: Data) { lock.withLock { hasher.update(data: data) } }
    func finish() -> String { lock.withLock { hasher.finalize().map { String(format: "%02x", $0) }.joined() } }
}

private final class PhotoDataRequestBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: PHAssetResourceDataRequestID = PHInvalidAssetResourceDataRequestID
    func set(_ requestID: PHAssetResourceDataRequestID) { lock.withLock { value = requestID } }
    func cancel() {
        let requestID = lock.withLock { value }
        if requestID != PHInvalidAssetResourceDataRequestID { PHAssetResourceManager.default().cancelDataRequest(requestID) }
    }
}

/// Streams local canonical resource bytes through incremental SHA-256. Network access is always disabled.
final class PhotoHashingService: @unchecked Sendable {
    func hash(resource: PHAssetResource) async -> (hash: String?, state: PhotoHashState) {
        let hasher = LockedPhotoHasher()
        let requestBox = PhotoDataRequestBox()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let options = PHAssetResourceRequestOptions()
                options.isNetworkAccessAllowed = false
                let requestID = PHAssetResourceManager.default().requestData(for: resource, options: options) { data in
                    hasher.update(data)
                } completionHandler: { error in
                    if Task.isCancelled { continuation.resume(returning: (nil, .failed)); return }
                    if error != nil { continuation.resume(returning: (nil, .requiresDownload)); return }
                    continuation.resume(returning: (hasher.finish(), .available))
                }
                requestBox.set(requestID)
            }
        } onCancel: {
            requestBox.cancel()
        }
    }
}
