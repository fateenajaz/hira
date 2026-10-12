import Foundation
import Observation

@MainActor @Observable
final class TransactionManager {
    private(set) var transactions: [FileTransaction] = []
    private(set) var isBusy = false
    let files: FileService
    let store: RuntimeStore?
    let recoveryStore: RecoveryStore

    init(files: FileService = FileService(), store: RuntimeStore? = nil, recoveryStore: RecoveryStore? = nil,
         retentionDays: Int = 30) {
        self.files = files
        self.store = store
        self.recoveryStore = recoveryStore ?? RecoveryStore(store: store, retentionDays: retentionDays)
        if let store {
            transactions = (try? store.load(FileTransaction.self, category: "transaction"))?.sorted { $0.timestamp > $1.timestamp } ?? []
            for index in transactions.indices where [.executing, .undoing].contains(transactions[index].status) {
                transactions[index].status = .interrupted
                transactions[index].executionError = "The app stopped during this operation. Its filesystem outcome is uncertain; inspect the paths. Automatic retry is disabled."
                try? persist(transactions[index])
            }
            let audit = self.recoveryStore.reconcile(transactions: transactions)
            for index in transactions.indices where audit.expiredTransactions.contains(transactions[index].id) {
                transactions[index].status = .expired
                try? persist(transactions[index])
            }
            pruneReleasedTransactions()
        }
    }

    func persist(_ transaction: FileTransaction) throws {
        try store?.save(transaction, key: "transaction-\(transaction.id)", category: "transaction")
    }

    func prepare(_ operation: FileMutation, permission: RuntimePermission) async throws -> PreparedMutation {
        try store?.checkHealth()
        return try await files.prepare(operation, permission: permission)
    }

    /// Persist intent before IO and completion afterwards. Interrupted writes are never replayed.
    func execute(_ prepared: PreparedMutation, groupID: UUID? = nil) async throws -> FileTransaction {
        guard !isBusy else { throw MutationError.busy }
        isBusy = true
        defer { isBusy = false }
        var transaction = FileTransaction(id: UUID(), timestamp: Date(), prepared: prepared, destinationFingerprint: nil,
                                          status: .executing, groupID: groupID)
        try persist(transaction)
        transactions.insert(transaction, at: 0)
        recoveryStore.registerActive(transaction)
        do {
            let receipt = try await PerformanceMonitor.shared.measure(.filesystem, operation: "file transaction") {
                try await files.perform(prepared)
            }
            transaction.prepared = receipt.prepared
            transaction.destinationFingerprint = receipt.fingerprint
            transaction.crossVolumeRecovery = receipt.crossVolumeRecovery
            transaction.status = .completed
            transactions[0] = transaction
            try persist(transaction)
            recoveryStore.register(transaction)
            return transaction
        } catch {
            if transaction.status == .executing { transaction.status = .failed }
            transaction.executionError = error.localizedDescription
            transactions[0] = transaction
            try? persist(transaction)
            recoveryStore.markFailed(transactionID: transaction.id)
            throw error
        }
    }

    func undo(id: UUID, permission: RuntimePermission) async throws -> FileTransaction {
        guard !isBusy else { throw MutationError.busy }
        guard let index = transactions.firstIndex(where: { $0.id == id }), transactions[index].canUndo else {
            throw MutationError.io("This transaction is no longer available for undo.")
        }
        isBusy = true
        defer { isBusy = false }
        do {
            transactions[index].status = .undoing
            try persist(transactions[index])
            try await PerformanceMonitor.shared.measure(.filesystem, operation: "file undo") {
                try await files.undo(transactions[index], permission: permission)
            }
            transactions[index].status = .undone
            transactions[index].undoError = nil
            try persist(transactions[index])
            recoveryStore.markUndone(transactionID: id)
            let result = transactions[index]
            pruneReleasedTransactions()
            return result
        } catch {
            if transactions[index].status == .undoing { transactions[index].status = .completed }
            transactions[index].undoError = error.localizedDescription
            try? persist(transactions[index])
            throw error
        }
    }

    @discardableResult
    func cleanExpiredRecovery(now: Date = Date()) -> Int {
        let count = recoveryStore.cleanExpired(transactions: transactions, now: now)
        for index in transactions.indices where recoveryStore.lastAudit.expiredTransactions.contains(transactions[index].id) {
            transactions[index].status = .expired
            try? persist(transactions[index])
        }
        pruneReleasedTransactions()
        return count
    }

    @discardableResult
    func clearAllUndoRecovery() -> Set<UUID> {
        let released = recoveryStore.clearAllUndoRecovery()
        for index in transactions.indices where released.contains(transactions[index].id) {
            transactions[index].status = .expired
            try? persist(transactions[index])
        }
        pruneReleasedTransactions()
        return released
    }

    /// Retain every record that can still be undone or needs interruption diagnostics. Only old
    /// terminal metadata is bounded; payloads contain paths/fingerprints, never resource bytes.
    private func pruneReleasedTransactions(limit: Int = 200) {
        let protected: Set<FileTransaction.Status> = [.executing, .completed, .undoing, .interrupted]
        var terminalKept = 0
        var kept: [FileTransaction] = []
        for transaction in transactions.sorted(by: { $0.timestamp > $1.timestamp }) {
            if protected.contains(transaction.status) || terminalKept < limit {
                kept.append(transaction)
                if !protected.contains(transaction.status) { terminalKept += 1 }
            } else {
                try? store?.remove(key: "transaction-\(transaction.id)")
            }
        }
        transactions = kept
    }
}
