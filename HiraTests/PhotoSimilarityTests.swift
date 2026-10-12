import XCTest
@testable import Hira

final class PhotoSimilarityTests: XCTestCase {
    func testStrongPairGroupsAndWeakPairDoesNot() {
        let analyzer = PhotoSimilarityAnalyzer(configuration: .init(maximumDistance: 0.10))
        let assets = [asset("a"), asset("b"), asset("c")]
        let groups = analyzer.groups(assets: assets, pairs: [
            .init(firstAssetID: "a", secondAssetID: "b", distance: 0.04),
            .init(firstAssetID: "b", secondAssetID: "c", distance: 0.40)
        ])
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(Set(groups[0].members.map(\.localIdentifier)), ["a", "b"])
    }

    func testConnectedStrongPairsCreateOneReviewGroup() {
        let assets = [asset("a"), asset("b"), asset("c")]
        let groups = PhotoSimilarityAnalyzer().groups(assets: assets, pairs: [
            .init(firstAssetID: "a", secondAssetID: "b", distance: 0.05),
            .init(firstAssetID: "b", secondAssetID: "c", distance: 0.06)
        ])
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].members.count, 3)
        XCTAssertEqual(groups[0].classification, .similar)
    }

    func testThresholdIsConfigurableAndSimilarIsNeverExact() {
        let assets = [asset("a"), asset("b")]
        let pair = PhotoSimilarityPair(firstAssetID: "a", secondAssetID: "b", distance: 0.2)
        XCTAssertTrue(PhotoSimilarityAnalyzer().groups(assets: assets, pairs: [pair]).isEmpty)
        let relaxed = PhotoSimilarityAnalyzer(configuration: .init(maximumDistance: 0.21)).groups(assets: assets, pairs: [pair])
        XCTAssertEqual(relaxed.first?.classification.rawValue, "similar")
        XCTAssertNotEqual(relaxed.first?.classification.rawValue, "exact")
    }

    private func asset(_ id: String) -> PhotoAssetItem {
        PhotoAssetItem(localIdentifier: id, mediaType: .image, pixelWidth: 100, pixelHeight: 100,
            creationDate: nil, modificationDate: nil, isFavorite: false, isHidden: false,
            burstIdentifier: nil, filename: "\(id).jpg", fileSize: 100, isEdited: false,
            isLivePhoto: false, isRAW: false, canonicalResourceType: "photo",
            canonicalContentType: "public.jpeg", contentHash: nil, hashState: .pending)
    }
}
