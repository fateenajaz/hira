import AppKit
import XCTest
@testable import Hira

@MainActor
final class PhotoRuntimeTests: XCTestCase {
    func testDeletionPlanContainsOnlyConcreteKnownIDsAndDestructiveRisk() async {
        let (runtime, _) = makeRuntime()
        _ = await runtime.findExactDuplicates()
        let plan = runtime.makeDeletionPlan()
        XCTAssertEqual(plan.assetIDsToDelete, ["b"])
        XCTAssertEqual(plan.assetIDsToKeep, ["a"])
        XCTAssertTrue(runtime.validateDeletionPlan(plan))
        XCTAssertEqual(plan.risk, .destructive)
    }

    func testUnknownIdentifierIsRejected() async {
        let (runtime, _) = makeRuntime()
        _ = await runtime.findExactDuplicates()
        let valid = runtime.makeDeletionPlan()
        let unknown = PhotoDeletionPlan(title: valid.title, groupIDs: valid.groupIDs,
            assetIDsToDelete: ["invented-by-model"], assetIDsToKeep: valid.assetIDsToKeep,
            estimatedBytes: valid.estimatedBytes, specialAssetsExcluded: 0,
            risk: .destructive, validation: .valid, validationError: nil)
        XCTAssertFalse(runtime.validateDeletionPlan(unknown))

        let knownButNotDuplicate = PhotoDeletionPlan(title: valid.title, groupIDs: valid.groupIDs,
            assetIDsToDelete: ["c"], assetIDsToKeep: valid.assetIDsToKeep,
            estimatedBytes: valid.estimatedBytes, specialAssetsExcluded: 0,
            risk: .destructive, validation: .valid, validationError: nil)
        XCTAssertFalse(runtime.validateDeletionPlan(knownButNotDuplicate))
    }

    func testNoExecutionBeforeApprovalAndCancellationDoesNotMutate() async {
        let (runtime, service) = makeRuntime()
        _ = await runtime.findExactDuplicates()
        let task = Task { await runtime.proposeDeletion() }
        await waitForProposal(runtime)
        XCTAssertTrue(service.deletedIDs.isEmpty)
        let id = try! XCTUnwrap(runtime.pendingDeletionPlan?.id)
        runtime.resolveDeletion(id: id, approved: false)
        let message = await task.value
        XCTAssertTrue(service.deletedIDs.isEmpty)
        XCTAssertTrue(message.contains("cancelled"))
    }

    func testApprovalDeletesExactlyReviewedIdentifiersAndRecordsHistory() async {
        let (runtime, service) = makeRuntime()
        _ = await runtime.findExactDuplicates()
        let task = Task { await runtime.proposeDeletion() }
        await waitForProposal(runtime)
        let id = try! XCTUnwrap(runtime.pendingDeletionPlan?.id)
        runtime.resolveDeletion(id: id, approved: true)
        _ = await task.value
        XCTAssertEqual(service.deletedIDs, ["b"])
        XCTAssertEqual(runtime.history.first?.kind, .duplicateCleanup)
        XCTAssertEqual(runtime.history.first?.status, .completed)
        XCTAssertTrue(runtime.history.first?.message.contains("no Hira Undo") == true)
    }

    func testDeniedPermissionDoesNotFetchOrMutate() async {
        let service = FakePhotoService(authorization: .denied, assets: Self.fixtures())
        let runtime = PhotosRuntime(service: service, logger: ActivityLogger())
        let summary = await runtime.findExactDuplicates()
        XCTAssertEqual(summary.scannedAssets, 0)
        XCTAssertEqual(service.fetchCount, 0)
        XCTAssertTrue(service.deletedIDs.isEmpty)
    }

    func testCompactModelOutputContainsCountsWithoutAssetIdentifiers() async {
        let (runtime, _) = makeRuntime()
        let output = await runtime.findExactDuplicates().modelOutput()
        XCTAssertTrue(output.contains("\"exactDuplicateGroups\":1"))
        XCTAssertFalse(output.contains("a.jpg"))
        XCTAssertFalse(output.contains("localIdentifier"))
    }

    func testExactScanHashesOnlyPlausibleMetadataCandidates() async {
        let candidates = [Self.item("a"), Self.item("b"), Self.item("unique", size: 9_999)]
        let service = FakePhotoService(authorization: .authorized, assets: candidates)
        service.hashes = ["a": ("same", .available), "b": ("same", .available), "unique": ("other", .available)]
        let runtime = PhotosRuntime(service: service, logger: ActivityLogger(), resourcePolicy: fixedPolicy())
        let summary = await runtime.findExactDuplicates()
        XCTAssertEqual(Set(service.hashRequests), ["a", "b"])
        XCTAssertEqual(summary.exactDuplicateGroups, 1)
    }

    func testCancellationStopsSchedulingNewPhotoHashes() async {
        let fixtures = (0..<20).map { Self.item("item-\($0)") }
        let service = FakePhotoService(authorization: .authorized, assets: fixtures)
        service.hashDelay = .milliseconds(30)
        let runtime = PhotosRuntime(service: service, logger: ActivityLogger(), resourcePolicy: fixedPolicy())
        let task = Task { await runtime.findExactDuplicates() }
        for _ in 0..<1_000 where service.hashRequests.count < 4 { await Task.yield() }
        runtime.cancelScan()
        _ = await task.value
        XCTAssertLessThanOrEqual(service.hashRequests.count, 4)
        XCTAssertEqual(runtime.history.first?.status, .cancelled)
    }

    func testPhotoHistoryPersistsAndExecutingIntentBecomesInterruptedWithoutReplay() throws {
        let store = try RuntimeStore(inMemory: true)
        let record = PhotoHistoryRecord(kind: .duplicateCleanup, title: "Cleanup", status: .executing,
            risk: .destructive, scannedAssets: 2, exactGroups: 1, similarGroups: 0,
            affectedAssetIDs: ["b"], estimatedBytes: 1_000, message: "Executing")
        try store.save(record, key: "photo-history-\(record.id)", category: "photo-history")
        let service = FakePhotoService(authorization: .authorized, assets: Self.fixtures())
        let runtime = PhotosRuntime(service: service, store: store, logger: ActivityLogger(store: store))
        let reloaded = try XCTUnwrap(runtime.history.first)
        XCTAssertEqual(reloaded.status, PhotoHistoryRecord.Status.interrupted)
        XCTAssertTrue(service.deletedIDs.isEmpty)
    }

    private func makeRuntime() -> (PhotosRuntime, FakePhotoService) {
        let service = FakePhotoService(authorization: .authorized, assets: Self.fixtures())
        service.hashes = ["a": ("same", .available), "b": ("same", .available), "c": ("other", .available)]
        return (PhotosRuntime(service: service, logger: ActivityLogger()), service)
    }

    private func waitForProposal(_ runtime: PhotosRuntime) async {
        for _ in 0..<100 where runtime.pendingDeletionPlan == nil { await Task.yield() }
        XCTAssertNotNil(runtime.pendingDeletionPlan)
    }

    private static func fixtures() -> [PhotoAssetItem] {
        [item("a", favorite: true), item("b"), item("c")]
    }
    private func fixedPolicy() -> ResourcePolicy {
        ResourcePolicy(center: nil, reader: { .init(lowPowerMode: false, thermalState: .nominal) })
    }

    private static func item(_ id: String, favorite: Bool = false, size: Int64 = 1_000) -> PhotoAssetItem {
        PhotoAssetItem(localIdentifier: id, mediaType: .image, pixelWidth: 2000, pixelHeight: 1500,
            creationDate: Date(timeIntervalSince1970: id == "a" ? 1 : 2), modificationDate: nil,
            isFavorite: favorite, isHidden: false, burstIdentifier: nil, filename: "\(id).jpg", fileSize: size,
            isEdited: false, isLivePhoto: false, isRAW: false, canonicalResourceType: "photo",
            canonicalContentType: "public.jpeg", contentHash: nil, hashState: .pending)
    }
}

@MainActor
private final class FakePhotoService: PhotoLibraryServicing {
    var authorization: PhotoAuthorizationState
    var assets: [PhotoAssetItem]
    var hashes: [String: (String?, PhotoHashState)] = [:]
    var pairs: [PhotoSimilarityPair] = []
    var deletedIDs: [String] = []
    var fetchCount = 0
    var hashRequests: [String] = []
    var hashDelay: Duration?

    init(authorization: PhotoAuthorizationState, assets: [PhotoAssetItem]) {
        self.authorization = authorization
        self.assets = assets
    }
    func authorizationStatus() -> PhotoAuthorizationState { authorization }
    func requestAuthorization() async -> PhotoAuthorizationState { authorization }
    func fetchImageAssets() async throws -> [PhotoAssetItem] { fetchCount += 1; return assets }
    func hashLocalCanonicalResource(for assetID: String) async -> (hash: String?, state: PhotoHashState) {
        hashRequests.append(assetID)
        if let hashDelay { try? await Task.sleep(for: hashDelay) }
        return hashes[assetID] ?? (nil, .failed)
    }
    func similarityPairs(for assets: [PhotoAssetItem], maximumConcurrency: Int,
                         progress: @escaping @MainActor (Int, Int) -> Bool) async throws -> [PhotoSimilarityPair] {
        for index in assets.indices where !progress(index + 1, assets.count) { throw CancellationError() }
        return pairs
    }
    func thumbnail(for assetID: String, targetSize: CGSize) async throws -> NSImage { NSImage(size: targetSize) }
    func deleteAssets(with identifiers: [String]) async throws { deletedIDs = identifiers }
}
