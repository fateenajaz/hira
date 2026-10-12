import Foundation
@testable import Hira

/// Deterministic data generators for optional local Instruments/benchmark experiments.
enum PerformanceBenchmarkFixtures {
    static func files(count: Int = 1_000) -> [FileItem] {
        (0..<count).map { index in
            FileItem(filename: "file-\(index).dat", relativePath: "folder-\(index % 20)/file-\(index).dat",
                     fileExtension: "dat", isDirectory: false, size: index * 1_024,
                     modificationDate: Date(timeIntervalSince1970: TimeInterval(index)))
        }
    }

    static func photos(count: Int = 10_000, duplicateGroupSize: Int = 4) -> [PhotoAssetItem] {
        (0..<count).map { index in
            let group = index / max(1, duplicateGroupSize)
            return PhotoAssetItem(localIdentifier: "asset-\(index)", mediaType: .image,
                pixelWidth: 2_000 + group % 3, pixelHeight: 1_500 + group % 3,
                creationDate: Date(timeIntervalSince1970: TimeInterval(index)), modificationDate: nil,
                isFavorite: false, isHidden: false, burstIdentifier: nil, filename: "asset-\(index).jpg",
                fileSize: Int64(2_000_000 + group), isEdited: false, isLivePhoto: false, isRAW: false,
                canonicalResourceType: "photo", canonicalContentType: "public.jpeg",
                contentHash: "hash-\(group)", hashState: .available)
        }
    }
}
