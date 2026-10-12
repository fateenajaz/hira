import XCTest
@testable import Hira

final class PhotoDuplicateTests: XCTestCase {
    private let analyzer = PhotoDuplicateAnalyzer()

    func testSameHashGroupsTogetherAndDifferentHashDoesNot() {
        let groups = analyzer.groups(from: [asset("a", hash: "same"), asset("b", hash: "same"), asset("c", hash: "different")])
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(Set(groups[0].members.map(\.localIdentifier)), ["a", "b"])
        XCTAssertEqual(groups[0].classification, .exact)
    }

    func testThreeIdenticalAssetsCreateOneGroup() {
        let groups = analyzer.groups(from: [asset("a"), asset("b"), asset("c")])
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].members.count, 3)
        XCTAssertEqual(groups[0].removableAssetIDs.count, 2)
    }

    func testResourceOrContentTypeMismatchDoesNotGroup() {
        let groups = analyzer.groups(from: [
            asset("a", resource: "photo", contentType: "public.jpeg"),
            asset("b", resource: "fullSizePhoto", contentType: "public.jpeg"),
            asset("c", resource: "photo", contentType: "public.heic")
        ])
        XCTAssertTrue(groups.isEmpty)
    }

    func testFavoriteIsPreferredAndProtectedFromRemoval() {
        let favorite = asset("favorite", favorite: true)
        let groups = analyzer.groups(from: [asset("ordinary"), favorite])
        XCTAssertEqual(groups[0].recommendedAssetID, "favorite")
        XCTAssertEqual(groups[0].removableAssetIDs, ["ordinary"])
        XCTAssertTrue(groups[0].recommendationReasons.contains("Favourite is protected"))
    }

    func testHigherQualityWinsThenTieBreakIsStable() {
        let high = asset("z-high", width: 4000, height: 3000, size: 8_000)
        let low = asset("a-low", width: 1000, height: 800, size: 2_000)
        XCTAssertEqual(analyzer.preferredAsset(in: [low, high]).localIdentifier, "z-high")
        XCTAssertEqual(analyzer.preferredAsset(in: [asset("b"), asset("a")]).localIdentifier, "a")
    }

    func testEditedRawAndLiveAssetsAreNeverRemovalCandidates() {
        for special in [asset("edited", edited: true), asset("raw", raw: true), asset("live", live: true)] {
            let ordinary = asset("ordinary-(special.localIdentifier)")
            let group = analyzer.groups(from: [ordinary, special])[0]
            XCTAssertEqual(group.recommendedAssetID, special.localIdentifier)
            XCTAssertFalse(group.removableAssetIDs.contains(special.localIdentifier))
        }
    }

    func testNonKeeperSpecialAssetIsExcluded() {
        let special = asset("special", edited: true, width: 100, height: 100)
        let favorite = asset("favorite", favorite: true, width: 4000, height: 3000)
        let group = analyzer.groups(from: [special, favorite])[0]
        XCTAssertEqual(group.recommendedAssetID, "favorite")
        XCTAssertEqual(group.specialAssetsExcluded, 1)
        XCTAssertTrue(group.removableAssetIDs.isEmpty)
    }

    private func asset(_ id: String, hash: String = "hash", resource: String = "photo",
                       contentType: String = "public.jpeg", favorite: Bool = false,
                       edited: Bool = false, raw: Bool = false, live: Bool = false,
                       width: Int = 2000, height: Int = 1500, size: Int64 = 4_000) -> PhotoAssetItem {
        PhotoAssetItem(localIdentifier: id, mediaType: .image, pixelWidth: width, pixelHeight: height,
            creationDate: Date(timeIntervalSince1970: 100), modificationDate: nil,
            isFavorite: favorite, isHidden: false, burstIdentifier: nil, filename: "\(id).jpg", fileSize: size,
            isEdited: edited, isLivePhoto: live, isRAW: raw, canonicalResourceType: resource,
            canonicalContentType: contentType, contentHash: hash, hashState: .available)
    }
}
