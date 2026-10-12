import AppKit
import Foundation
import Observation

@MainActor @Observable
final class PhotosRuntime {
    enum ScanKind: String { case exact = "Exact duplicates", similar = "Similar photos" }
    struct Progress: Equatable {
        let kind: ScanKind
        var completed: Int
        var total: Int
        var message: String
    }

    private let service: any PhotoLibraryServicing
    private let duplicateAnalyzer: PhotoDuplicateAnalyzer
    private let similarityAnalyzer: PhotoSimilarityAnalyzer
    private let store: RuntimeStore?
    private let logger: ActivityLogger
    private let resourcePolicy: ResourcePolicy
    private let monitor: PerformanceMonitor
    private let maximumSimilarityAssets = ModelContextLimits.photoSimilarityCandidates
    private var deletionDecision: CheckedContinuation<Bool, Never>?
    private var cancelRequested = false
    private var progressThrottler = ProgressThrottler()

    private(set) var authorization: PhotoAuthorizationState
    private(set) var assets: [PhotoAssetItem] = []
    private(set) var duplicateGroups: [PhotoDuplicateGroup] = []
    private(set) var similarityGroups: [PhotoSimilarityGroup] = []
    private(set) var history: [PhotoHistoryRecord] = []
    private(set) var progress: Progress?
    private(set) var errorMessage: String?
    private(set) var pendingDeletionPlan: PhotoDeletionPlan?
    private(set) var isDeleting = false
    private(set) var isLoadingLibrary = false
    private(set) var statusMessage: String?
    var keepBothGroupIDs = Set<UUID>()
    var chosenKeeperByGroup: [UUID: String] = [:]

    init(service: any PhotoLibraryServicing = PhotoService(), store: RuntimeStore? = nil, logger: ActivityLogger,
         resourcePolicy: ResourcePolicy = .shared, monitor: PerformanceMonitor = .shared) {
        self.service = service
        self.store = store
        self.logger = logger
        self.resourcePolicy = resourcePolicy
        self.monitor = monitor
        duplicateAnalyzer = PhotoDuplicateAnalyzer()
        similarityAnalyzer = PhotoSimilarityAnalyzer()
        authorization = service.authorizationStatus()
        if let store { history = (try? store.load(PhotoHistoryRecord.self, category: "photo-history"))?.sorted { $0.timestamp > $1.timestamp } ?? [] }
        for index in history.indices where history[index].status == .executing {
            history[index].status = .interrupted
            history[index].message = "Hira stopped while Photos was applying this deletion. Rescan the library before taking another action; the operation will not replay."
            try? persist(history[index])
        }
    }

    var isScanning: Bool { progress != nil }
    var isBusy: Bool { isScanning || isDeleting || isLoadingLibrary || pendingDeletionPlan != nil }
    var canScan: Bool { authorization.canReadWrite && !isBusy }

    func refreshAuthorization() { authorization = service.authorizationStatus() }

    func requestAuthorization() async {
        guard authorization == .notDetermined else { refreshAuthorization(); return }
        authorization = await service.requestAuthorization()
        if authorization.canReadWrite { await refreshLibraryStatus() }
    }

    func refreshLibraryStatus() async {
        refreshAuthorization()
        guard authorization.canReadWrite, !isBusy else { return }
        isLoadingLibrary = true
        defer { isLoadingLibrary = false }
        do {
            assets = try await service.fetchImageAssets()
            statusMessage = nil
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func findExactDuplicates() async -> PhotoScanSummary {
        guard authorization.canReadWrite else { return unavailableSummary(message: "Photos access is required before scanning.") }
        guard !isBusy else { return unavailableSummary(message: "Another Photos operation is active.") }
        cancelRequested = false
        errorMessage = nil
        do {
            try store?.checkHealth()
            var fetched = try await monitor.measure(.photos, operation: "photo metadata scan") {
                try await service.fetchImageAssets()
            }
            defer { service.releaseScanResources() }
            let candidateIndices = exactCandidateIndices(in: fetched)
            let decision = resourcePolicy.decision(for: .utility)
            statusMessage = decision.recommendedConcurrency < 4
                ? "Photo hashing is using \(decision.recommendedConcurrency) worker\(decision.recommendedConcurrency == 1 ? "" : "s") to respect current power or thermal conditions."
                : nil
            progressThrottler = ProgressThrottler()
            progress = Progress(kind: .exact, completed: 0, total: candidateIndices.count,
                message: "Hashing \(candidateIndices.count) plausible duplicate originals…")
            let inputs = candidateIndices.map { ($0, fetched[$0].localIdentifier) }
            let outcomes = try await monitor.measure(.photos, operation: "exact duplicate hashing", items: inputs.count) {
                try await BoundedConcurrency.map(inputs, limit: decision.recommendedConcurrency,
                    limitProvider: { [resourcePolicy] in resourcePolicy.decision(for: .utility).recommendedConcurrency },
                    progress: { [weak self] completed, total in
                        guard let self, await self.reportProgress(completed: completed, total: total) else { throw CancellationError() }
                    }, operation: { [service] input in
                        try Task.checkCancellation()
                        let result = await service.hashLocalCanonicalResource(for: input.1)
                        try Task.checkCancellation()
                        return (input.0, result.hash, result.state)
                    })
            }
            for (index, hash, state) in outcomes {
                fetched[index].contentHash = hash
                fetched[index].hashState = state
            }
            assets = fetched
            duplicateGroups = duplicateAnalyzer.groups(from: fetched)
            keepBothGroupIDs = []
            chosenKeeperByGroup = [:]
            let summary = summary(scanned: fetched.count)
            progress = nil
            statusMessage = nil
            recordScan(kind: .exactScan, title: "Duplicate Photo Scan", summary: summary)
            return summary
        } catch is CancellationError {
            progress = nil
            statusMessage = nil
            recordFailure(kind: .exactScan, title: "Duplicate Photo Scan", status: .cancelled, message: "Scan cancelled. No Photos assets changed.")
            return summary(scanned: assets.count)
        } catch {
            progress = nil
            statusMessage = nil
            errorMessage = error.localizedDescription
            recordFailure(kind: .exactScan, title: "Duplicate Photo Scan", status: .failed, message: error.localizedDescription)
            return summary(scanned: assets.count)
        }
    }

    func findSimilarPhotos(since: Date? = nil) async -> PhotoScanSummary {
        guard authorization.canReadWrite else { return unavailableSummary(message: "Photos access is required before scanning.") }
        guard !isBusy else { return unavailableSummary(message: "Another Photos operation is active.") }
        cancelRequested = false
        errorMessage = nil
        do {
            try store?.checkHealth()
            let fetched = try await monitor.measure(.photos, operation: "photo metadata scan") {
                try await service.fetchImageAssets()
            }
            defer { service.releaseScanResources() }
            assets = fetched
            let eligible = fetched.filter { since == nil || ($0.creationDate ?? .distantPast) >= since! }
                .sorted { ($0.creationDate ?? .distantPast) > ($1.creationDate ?? .distantPast) }
            let candidates = Array(eligible.prefix(maximumSimilarityAssets))
            statusMessage = eligible.count > candidates.count
                ? "Similar-photo review is limited to the (maximumSimilarityAssets) most recent matching images per scan."
                : nil
            let decision = resourcePolicy.decision(for: .utility)
            if decision.recommendedConcurrency < 4 {
                statusMessage = "Vision analysis is using \(decision.recommendedConcurrency) worker\(decision.recommendedConcurrency == 1 ? "" : "s") to respect current power or thermal conditions."
            }
            progressThrottler = ProgressThrottler()
            progress = Progress(kind: .similar, completed: 0, total: candidates.count, message: "Generating local Vision feature prints…")
            let pairs = try await monitor.measure(.vision, operation: "photo similarity", items: candidates.count) {
                try await service.similarityPairs(for: candidates, maximumConcurrency: decision.recommendedConcurrency) { [weak self] completed, total in
                    guard let self else { return false }
                    return self.reportProgress(completed: completed, total: total)
                }
            }
            if cancelRequested { throw CancellationError() }
            similarityGroups = similarityAnalyzer.groups(assets: candidates, pairs: pairs)
            let summary = summary(scanned: candidates.count)
            progress = nil
            statusMessage = eligible.count > candidates.count
                ? "Similar-photo review is limited to the \(maximumSimilarityAssets) most recent matching images per scan."
                : nil
            recordScan(kind: .similarityScan, title: "Similar Photo Scan", summary: summary)
            return summary
        } catch is CancellationError {
            progress = nil
            statusMessage = nil
            recordFailure(kind: .similarityScan, title: "Similar Photo Scan", status: .cancelled, message: "Scan cancelled. No Photos assets changed.")
            return summary(scanned: assets.count)
        } catch {
            progress = nil
            statusMessage = nil
            errorMessage = error.localizedDescription
            recordFailure(kind: .similarityScan, title: "Similar Photo Scan", status: .failed, message: error.localizedDescription)
            return summary(scanned: assets.count)
        }
    }

    func cancelScan() { cancelRequested = true }

    func releaseReviewResources() { service.releaseCachedImages() }

    func setKeepBoth(_ keepBoth: Bool, groupID: UUID) {
        if keepBoth { keepBothGroupIDs.insert(groupID) } else { keepBothGroupIDs.remove(groupID) }
    }

    func chooseKeeper(_ assetID: String, groupID: UUID) {
        guard duplicateGroups.first(where: { $0.id == groupID })?.members.contains(where: { $0.localIdentifier == assetID }) == true else { return }
        keepBothGroupIDs.remove(groupID)
        chosenKeeperByGroup[groupID] = assetID
    }

    func makeDeletionPlan() -> PhotoDeletionPlan {
        let knownIDs = Set(assets.map(\.localIdentifier))
        var deleteIDs: [String] = []
        var keepIDs: [String] = []
        var groupIDs: [UUID] = []
        var estimated: Int64 = 0
        var excluded = 0
        for group in duplicateGroups where !keepBothGroupIDs.contains(group.id) {
            let keeperID = chosenKeeperByGroup[group.id] ?? group.recommendedAssetID
            guard group.members.contains(where: { $0.localIdentifier == keeperID }) else { continue }
            keepIDs.append(keeperID)
            groupIDs.append(group.id)
            for member in group.members where member.localIdentifier != keeperID {
                if member.isSpecial { excluded += 1; continue }
                deleteIDs.append(member.localIdentifier)
                estimated += member.fileSize ?? 0
            }
        }
        let uniqueDelete = Array(Set(deleteIDs)).sorted()
        let valid = !uniqueDelete.isEmpty && Set(uniqueDelete).isSubset(of: knownIDs)
            && Set(uniqueDelete).isDisjoint(with: Set(keepIDs))
        return PhotoDeletionPlan(title: "Duplicate Photo Cleanup", groupIDs: groupIDs,
            assetIDsToDelete: uniqueDelete, assetIDsToKeep: Array(Set(keepIDs)).sorted(),
            estimatedBytes: estimated, specialAssetsExcluded: excluded,
            risk: .destructive, validation: valid ? .valid : .invalid,
            validationError: valid ? nil : "No safe, concrete duplicate assets are selected. Rescan or review the keeper choices.")
    }

    func validateDeletionPlan(_ plan: PhotoDeletionPlan) -> Bool {
        let knownIDs = Set(assets.map(\.localIdentifier))
        let deleteIDs = Set(plan.assetIDsToDelete)
        let expected = makeDeletionPlan()
        return plan.validation == .valid && !deleteIDs.isEmpty
            && deleteIDs.count == plan.assetIDsToDelete.count
            && deleteIDs.isSubset(of: knownIDs)
            && deleteIDs.isDisjoint(with: Set(plan.assetIDsToKeep))
            && plan.risk == .destructive
            && deleteIDs == Set(expected.assetIDsToDelete)
            && Set(plan.assetIDsToKeep) == Set(expected.assetIDsToKeep)
            && Set(plan.groupIDs) == Set(expected.groupIDs)
    }

    func proposeDeletion() async -> String {
        guard !isBusy else { return "Another Photos operation is active." }
        let plan = makeDeletionPlan()
        guard validateDeletionPlan(plan) else { return plan.validationError ?? "The deletion plan contains unknown or unsafe assets. Rescan Photos." }
        let action = AgentAction(capability: CapabilityRegistry.deletePhotoAssets, query: nil, resource: "Photos Library")
        logger.record(ActivityEntry(action: action, status: .proposed, summary: "\(plan.assetIDsToDelete.count) concrete assets across \(plan.groupIDs.count) exact groups"))
        let approved = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                deletionDecision = continuation
                pendingDeletionPlan = plan
            }
        } onCancel: {
            Task { @MainActor in self.resolveDeletion(id: plan.id, approved: false) }
        }
        guard approved else {
            logger.record(ActivityEntry(action: action, status: .rejected, summary: "Photo cleanup cancelled. No assets changed."))
            recordCleanup(plan: plan, status: .cancelled, affected: [], message: "Cancelled before PhotoKit changes.")
            return "Photo cleanup cancelled. No assets changed."
        }
        isDeleting = true
        defer { isDeleting = false }
        var record = PhotoHistoryRecord(kind: .duplicateCleanup, title: plan.title, status: .executing,
            risk: .destructive, scannedAssets: assets.count, exactGroups: plan.groupIDs.count, similarGroups: 0,
            affectedAssetIDs: plan.assetIDsToDelete, estimatedBytes: plan.estimatedBytes,
            message: "Approved deletion submitted to Photos. Photos manages Recently Deleted recovery; Hira cannot undo it.")
        do {
            try store?.checkHealth()
            try persistAndInsert(record)
            logger.record(ActivityEntry(action: action, status: .approved, summary: "User approved \(plan.assetIDsToDelete.count) Photos deletions."))
            try await service.deleteAssets(with: plan.assetIDsToDelete)
            record.status = .completed
            record.message = "Photos deleted \(plan.assetIDsToDelete.count) reviewed assets. Recovery follows Photos/system Recently Deleted semantics; no Hira Undo is available."
            try replace(record)
            logger.record(ActivityEntry(action: action, status: .executed, summary: record.message))
            let deleted = Set(plan.assetIDsToDelete)
            assets.removeAll { deleted.contains($0.localIdentifier) }
            duplicateGroups.removeAll { !$0.members.allSatisfy { !deleted.contains($0.localIdentifier) } }
            return record.message
        } catch {
            record.status = .failed
            record.message = "Photos deletion failed or its final state could not be confirmed. Rescan Photos before retrying."
            try? replace(record)
            logger.record(ActivityEntry(action: action, status: .failed, summary: record.message))
            errorMessage = error.localizedDescription
            return record.message
        }
    }

    func resolveDeletion(id: UUID, approved: Bool) {
        guard pendingDeletionPlan?.id == id, let deletionDecision else { return }
        self.deletionDecision = nil
        pendingDeletionPlan = nil
        deletionDecision.resume(returning: approved)
    }

    func cancelPendingDeletion() {
        if let id = pendingDeletionPlan?.id { resolveDeletion(id: id, approved: false) }
    }

    func thumbnail(for assetID: String, size: CGSize = CGSize(width: 180, height: 180)) async -> NSImage? {
        try? await service.thumbnail(for: assetID, targetSize: size)
    }

    private func summary(scanned: Int) -> PhotoScanSummary {
        PhotoScanSummary(scannedAssets: scanned, exactDuplicateGroups: duplicateGroups.count,
            removableCandidates: duplicateGroups.reduce(0) { $0 + $1.removableAssetIDs.count },
            estimatedBytes: duplicateGroups.reduce(0) { $0 + $1.estimatedReclaimableBytes },
            similarGroups: similarityGroups.count,
            specialAssetsExcluded: duplicateGroups.reduce(0) { $0 + $1.specialAssetsExcluded },
            requiresDownload: assets.filter { $0.hashState == .requiresDownload }.count)
    }

    private func exactCandidateIndices(in assets: [PhotoAssetItem]) -> [Int] {
        struct Key: Hashable {
            let size: Int64?
            let width: Int
            let height: Int
            let resourceType: String
            let contentType: String
        }
        var groups: [Key: [Int]] = [:]
        for index in assets.indices where assets[index].hashState == .pending {
            let asset = assets[index]
            guard let resource = asset.canonicalResourceType, let content = asset.canonicalContentType else { continue }
            groups[Key(size: asset.fileSize, width: asset.pixelWidth, height: asset.pixelHeight,
                       resourceType: resource, contentType: content), default: []].append(index)
        }
        return groups.values.filter { $0.count > 1 }.flatMap { $0 }.sorted()
    }

    private func reportProgress(completed: Int, total: Int) -> Bool {
        guard !cancelRequested else { return false }
        if progressThrottler.shouldPublish(completed: completed, total: total) {
            progress?.completed = completed
            progress?.total = total
        }
        return true
    }

    private func unavailableSummary(message: String) -> PhotoScanSummary {
        errorMessage = message
        return PhotoScanSummary(scannedAssets: 0, exactDuplicateGroups: 0, removableCandidates: 0,
            estimatedBytes: 0, similarGroups: 0, specialAssetsExcluded: 0, requiresDownload: 0)
    }

    private func recordScan(kind: PhotoHistoryRecord.Kind, title: String, summary: PhotoScanSummary) {
        let record = PhotoHistoryRecord(kind: kind, title: title, status: .completed, risk: .safe,
            scannedAssets: summary.scannedAssets, exactGroups: summary.exactDuplicateGroups,
            similarGroups: summary.similarGroups, affectedAssetIDs: [], estimatedBytes: summary.estimatedBytes,
            message: kind == .exactScan ? "\(summary.exactDuplicateGroups) exact groups; \(summary.removableCandidates) safe removal candidates." : "\(summary.similarGroups) review-only similar groups; no deletion proposed.")
        try? persistAndInsert(record)
        let capability = kind == .exactScan ? CapabilityRegistry.findPhotoDuplicates : CapabilityRegistry.findSimilarPhotos
        logger.record(ActivityEntry(action: AgentAction(capability: capability, query: nil, resource: "Photos Library"), status: .executed, summary: record.message))
    }

    private func recordFailure(kind: PhotoHistoryRecord.Kind, title: String, status: PhotoHistoryRecord.Status, message: String) {
        let capability = kind == .exactScan ? CapabilityRegistry.findPhotoDuplicates : CapabilityRegistry.findSimilarPhotos
        let record = PhotoHistoryRecord(kind: kind, title: title, status: status, risk: .safe,
            scannedAssets: assets.count, exactGroups: duplicateGroups.count, similarGroups: similarityGroups.count,
            affectedAssetIDs: [], estimatedBytes: 0, message: message)
        try? persistAndInsert(record)
        logger.record(ActivityEntry(action: AgentAction(capability: capability, query: nil, resource: "Photos Library"), status: status == .cancelled ? .cancelled : .failed, summary: message))
    }

    private func recordCleanup(plan: PhotoDeletionPlan, status: PhotoHistoryRecord.Status, affected: [String], message: String) {
        let record = PhotoHistoryRecord(kind: .duplicateCleanup, title: plan.title, status: status, risk: .destructive,
            scannedAssets: assets.count, exactGroups: plan.groupIDs.count, similarGroups: 0,
            affectedAssetIDs: affected, estimatedBytes: plan.estimatedBytes, message: message)
        try? persistAndInsert(record)
    }

    private func persist(_ record: PhotoHistoryRecord) throws {
        try store?.save(record, key: "photo-history-\(record.id)", category: "photo-history")
    }
    private func persistAndInsert(_ record: PhotoHistoryRecord) throws {
        try persist(record)
        history.insert(record, at: 0)
    }
    private func replace(_ record: PhotoHistoryRecord) throws {
        try persist(record)
        if let index = history.firstIndex(where: { $0.id == record.id }) { history[index] = record }
        else { history.insert(record, at: 0) }
    }
}
