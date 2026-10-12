import Foundation
import Observation
import Darwin

enum RecoveryLifecycle: String, Codable, Sendable {
    case active, undoable, undone, expired, permanentlyReleased, suspicious
}

/// Metadata owner for every filesystem resource retained solely for Undo. File bytes never enter
/// SwiftData; records contain only identity, paths, timestamps, and lifecycle state.
struct RecoveryItem: Codable, Identifiable, Sendable, Equatable {
    let id: UUID
    let transactionID: UUID
    let originalPath: String
    let recoveryPath: String
    let createdAt: Date
    var expiresAt: Date
    var state: RecoveryLifecycle
    let identity: FileIdentity?
    var verification: RecoveryVerification?
    var diagnostic: String?
}

struct RecoveryVerification: Codable, Sendable, Equatable {
    let size: Int64
    let modifiedSeconds: Int64
    let modifiedNanoseconds: Int64
}

struct RecoveryAudit: Sendable, Equatable {
    var missingResources = 0
    var orphanedResources = 0
    var interruptedItems = 0
    var expiredTransactions: Set<UUID> = []
}

@MainActor @Observable
final class RecoveryStore {
    private(set) var items: [RecoveryItem]
    private(set) var lastAudit = RecoveryAudit()
    private let store: RuntimeStore?
    private let calendar: Calendar
    var retentionDays: Int

    init(store: RuntimeStore?, retentionDays: Int = 30, calendar: Calendar = .current) {
        self.store = store
        self.retentionDays = retentionDays
        self.calendar = calendar
        items = ((try? store?.load(RecoveryItem.self, category: "recovery-item")) ?? [])
            .sorted { $0.createdAt > $1.createdAt }
        pruneReleasedMetadata()
    }

    var recoverySize: Int64 {
        items.filter { $0.state == .undoable || $0.state == .active || $0.state == .suspicious }
            .reduce(0) { $0 + Self.allocatedSize(URL(fileURLWithPath: $1.recoveryPath)) }
    }

    var suspiciousCount: Int { items.filter { $0.state == .suspicious }.count }

    func registerActive(_ transaction: FileTransaction) {
        guard transaction.operation.isDelete else { return }
        saveRecord(for: transaction, state: .active)
    }

    func register(_ transaction: FileTransaction) {
        guard transaction.operation.isDelete || transaction.crossVolumeRecovery != nil else { return }
        saveRecord(for: transaction, state: .undoable)
    }

    private func saveRecord(for transaction: FileTransaction, state: RecoveryLifecycle) {
        let recoveryURL: URL
        if transaction.operation.isDelete {
            guard let url = try? PermissionEngine().resolveRelative(transaction.operation.destination,
                permission: transaction.prepared.permission, recoveryDestination: true) else { return }
            recoveryURL = url
        } else {
            guard let sibling = transaction.crossVolumeRecovery,
                  let source = transaction.operation.source else { return }
            let sourceURL = (try? PermissionEngine().resolveRelative(source, permission: transaction.prepared.permission))
            guard let sourceURL else { return }
            recoveryURL = sourceURL.deletingLastPathComponent().appendingPathComponent(sibling)
        }
        let source = transaction.operation.source ?? ""
        let original = (try? PermissionEngine().resolveRelative(source, permission: transaction.prepared.permission).path) ?? source
        let previous = items.first { $0.transactionID == transaction.id }
        let item = RecoveryItem(id: previous?.id ?? UUID(), transactionID: transaction.id, originalPath: original,
            recoveryPath: recoveryURL.path, createdAt: transaction.timestamp,
            expiresAt: calendar.date(byAdding: .day, value: retentionDays, to: transaction.timestamp) ?? transaction.timestamp,
            state: state, identity: Self.identity(at: recoveryURL), verification: Self.verification(at: recoveryURL),
            diagnostic: nil)
        save(item)
    }

    func markFailed(transactionID: UUID) {
        for item in items where item.transactionID == transactionID && item.state == .active {
            if FileManager.default.fileExists(atPath: item.recoveryPath) {
                markSuspicious(item.id, "The operation failed after recovery data appeared; retained for review.")
            } else {
                update(id: item.id, state: .permanentlyReleased, diagnostic: nil)
            }
        }
    }

    func markUndone(transactionID: UUID) {
        update(transactionID: transactionID, state: .undone, diagnostic: nil)
        release(transactionID: transactionID, finalState: .permanentlyReleased, allowNonemptyDirectory: false)
    }

    /// One bounded, event-driven reconciliation pass. Unknown or changed data is only diagnosed.
    @discardableResult
    func reconcile(transactions: [FileTransaction], now: Date = Date(), scanLimit: Int = 500) -> RecoveryAudit {
        let known = Dictionary(uniqueKeysWithValues: transactions.map { ($0.id, $0) })
        var audit = RecoveryAudit()
        for item in items.prefix(scanLimit) where [.active, .undoable].contains(item.state) {
            guard let transaction = known[item.transactionID] else {
                markSuspicious(item.id, "Recovery metadata has no transaction record.")
                audit.orphanedResources += 1
                continue
            }
            guard FileManager.default.fileExists(atPath: item.recoveryPath) else {
                markSuspicious(item.id, "Recovery resource is missing.")
                audit.missingResources += 1
                audit.expiredTransactions.insert(transaction.id)
                continue
            }
            if [.executing, .undoing, .interrupted].contains(transaction.status) { audit.interruptedItems += 1 }
            if item.expiresAt <= now, transaction.status == .completed {
                if release(item: item, finalState: .expired, allowNonemptyDirectory: false) {
                    audit.expiredTransactions.insert(transaction.id)
                }
            }
        }
        detectInterruptedCrossVolumeRecovery(in: transactions, limit: scanLimit, audit: &audit)
        detectLegacyOrphans(knownTransactions: Set(known.keys), limit: scanLimit, audit: &audit)
        lastAudit = audit
        return audit
    }

    @discardableResult
    func cleanExpired(transactions: [FileTransaction], now: Date = Date()) -> Int {
        let before = items.filter { $0.state == .expired || $0.state == .permanentlyReleased }.count
        _ = reconcile(transactions: transactions, now: now)
        return items.filter { $0.state == .expired || $0.state == .permanentlyReleased }.count - before
    }

    /// Explicitly forfeits Undo. Suspicious/changed resources are retained for manual inspection.
    func clearAllUndoRecovery() -> Set<UUID> {
        var released: Set<UUID> = []
        for item in items where item.state == .undoable {
            if release(item: item, finalState: .permanentlyReleased, allowNonemptyDirectory: true) {
                released.insert(item.transactionID)
            }
        }
        return released
    }

    private func release(transactionID: UUID, finalState: RecoveryLifecycle, allowNonemptyDirectory: Bool) {
        for item in items where item.transactionID == transactionID && item.state != .permanentlyReleased {
            _ = release(item: item, finalState: finalState, allowNonemptyDirectory: allowNonemptyDirectory)
        }
    }

    private func release(item: RecoveryItem, finalState: RecoveryLifecycle, allowNonemptyDirectory: Bool) -> Bool {
        let url = URL(fileURLWithPath: item.recoveryPath)
        let exists = FileManager.default.fileExists(atPath: url.path)
        guard Self.isHiraOwned(url), !exists || (Self.identity(at: url) == item.identity
            && item.verification != nil && Self.verification(at: url) == item.verification) else {
            markSuspicious(item.id, "Recovery resource identity changed; it was not removed.")
            return false
        }
        if FileManager.default.fileExists(atPath: url.path) {
            var isDirectory: ObjCBool = false
            FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
            do { try FileManager.default.removeItem(at: url) }
            catch { markSuspicious(item.id, "Cleanup failed: \(error.localizedDescription)"); return false }
        }
        update(id: item.id, state: finalState, diagnostic: nil)
        let parent = url.deletingLastPathComponent()
        if parent.lastPathComponent.hasPrefix(".hira-recovery"),
           (try? FileManager.default.contentsOfDirectory(atPath: parent.path).isEmpty) == true {
            try? FileManager.default.removeItem(at: parent)
        }
        return true
    }

    private func detectLegacyOrphans(knownTransactions: Set<UUID>, limit: Int, audit: inout RecoveryAudit) {
        var roots = Set(items.map { URL(fileURLWithPath: $0.recoveryPath).deletingLastPathComponent() })
        roots.insert(Self.defaultRecoveryRoot())
        let knownPaths = Set(items.map(\.recoveryPath))
        var remaining = limit
        for root in roots where remaining > 0 {
            guard root.lastPathComponent == ".hira-recovery",
                  let children = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { continue }
            for child in children.prefix(remaining) where !knownPaths.contains(child.path) {
                let record = RecoveryItem(id: UUID(), transactionID: UUID(), originalPath: "", recoveryPath: child.path,
                    createdAt: (try? child.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date(),
                    expiresAt: .distantFuture, state: .suspicious, identity: Self.identity(at: child),
                    verification: Self.verification(at: child),
                    diagnostic: "Legacy or orphaned recovery item; retained for manual review.")
                save(record); audit.orphanedResources += 1; remaining -= 1
            }
        }
    }

    private func detectInterruptedCrossVolumeRecovery(in transactions: [FileTransaction], limit: Int,
                                                       audit: inout RecoveryAudit) {
        var remaining = limit
        let knownPaths = Set(items.map(\.recoveryPath))
        for transaction in transactions where remaining > 0 && transaction.status == .interrupted
            && transaction.crossVolumeRecovery == nil {
            guard let source = transaction.operation.source,
                  let sourceURL = try? PermissionEngine().resolveRelative(source, permission: transaction.prepared.permission),
                  let children = try? FileManager.default.contentsOfDirectory(at: sourceURL.deletingLastPathComponent(),
                      includingPropertiesForKeys: nil, options: [.skipsSubdirectoryDescendants]) else { continue }
            for child in children.prefix(remaining) where child.lastPathComponent.hasPrefix(".hira-recovery-")
                && !knownPaths.contains(child.path) {
                let item = RecoveryItem(id: UUID(), transactionID: transaction.id, originalPath: sourceURL.path,
                    recoveryPath: child.path, createdAt: transaction.timestamp, expiresAt: .distantFuture,
                    state: .suspicious, identity: Self.identity(at: child), verification: Self.verification(at: child),
                    diagnostic: "Possible interrupted cross-volume move; retained for manual review.")
                save(item); audit.interruptedItems += 1; remaining -= 1
            }
        }
    }

    private func save(_ item: RecoveryItem) {
        try? store?.save(item, key: "recovery-item-\(item.id)", category: "recovery-item")
        items.removeAll { $0.id == item.id }
        items.append(item)
        items.sort { $0.createdAt > $1.createdAt }
        pruneReleasedMetadata()
    }

    /// Active, undoable, and suspicious records are never evicted. Terminal records are small but
    /// still bounded so repeated cleanup does not turn SwiftData into an indefinite lifecycle log.
    private func pruneReleasedMetadata(limit: Int = 200) {
        let terminal: Set<RecoveryLifecycle> = [.undone, .expired, .permanentlyReleased]
        let released = items.filter { terminal.contains($0.state) }
        guard released.count > limit else { return }
        let ids = Set(released.dropFirst(limit).map(\.id))
        for id in ids { try? store?.remove(key: "recovery-item-\(id)") }
        items.removeAll { ids.contains($0.id) }
    }

    private func update(transactionID: UUID, state: RecoveryLifecycle, diagnostic: String?) {
        for item in items.filter({ $0.transactionID == transactionID }) { update(id: item.id, state: state, diagnostic: diagnostic) }
    }

    private func update(id: UUID, state: RecoveryLifecycle, diagnostic: String?) {
        guard var item = items.first(where: { $0.id == id }) else { return }
        item.state = state; item.diagnostic = diagnostic; save(item)
    }

    private func markSuspicious(_ id: UUID, _ message: String) { update(id: id, state: .suspicious, diagnostic: message) }

    private static func isHiraOwned(_ url: URL) -> Bool {
        let parent = url.deletingLastPathComponent()
        return parent.lastPathComponent.hasPrefix(".hira-recovery") && UUID(uuidString: url.lastPathComponent) != nil
            || url.lastPathComponent.hasPrefix(".hira-recovery-")
    }

    private static func defaultRecoveryRoot() -> URL {
        if let override = ProcessInfo.processInfo.environment["HIRA_RECOVERY_ROOT"] {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || ProcessInfo.processInfo.environment["XCTestBundlePath"] != nil {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent(".hira-recovery-tests-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".hira-recovery", isDirectory: true)
    }

    private static func identity(at url: URL) -> FileIdentity? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        return FileIdentity(device: UInt64(UInt32(bitPattern: info.st_dev)), inode: UInt64(info.st_ino))
    }

    private static func verification(at url: URL) -> RecoveryVerification? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        return RecoveryVerification(size: Int64(info.st_size), modifiedSeconds: Int64(info.st_mtimespec.tv_sec),
                                    modifiedNanoseconds: Int64(info.st_mtimespec.tv_nsec))
    }

    private static func allocatedSize(_ url: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey],
            options: [.skipsHiddenFiles]) else {
            return (try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize).map(Int64.init) ?? 0
        }
        var total: Int64 = 0
        if let size = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize { total += Int64(size) }
        while let item = enumerator.nextObject() as? URL {
            if let size = try? item.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize { total += Int64(size) }
        }
        return total
    }
}
