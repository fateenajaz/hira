import Foundation
import Observation

/// Everything one Hira task changed, with enough validated data to reverse it after a restart.
struct HiraTransaction: Codable, Identifiable, Sendable, Equatable {
    enum Reversibility: String, Codable, Sendable { case reversible, partial, notReversible }
    enum Status: String, Codable, Sendable { case active, undone, partiallyUndone, undoFailed, expired }

    struct Operation: Codable, Sendable, Equatable {
        let step: TaskStep
        let token: String
        var restored = false
        var error: String?
    }

    let id: UUID
    let title: String
    let summary: String
    let createdAt: Date
    /// Reversible operations in execution order; Undo walks them in reverse.
    var operations: [Operation]
    /// Effects Hira cannot take back (sent, submitted, arbitrary UI actions).
    var irreversibleEffects: [String]
    var reversibility: Reversibility
    var status: Status = .active
    var undoMessage: String?

    var canUndo: Bool {
        (status == .active || status == .partiallyUndone) && operations.contains { !$0.restored && $0.error == nil }
    }

    /// History badge: Undo Available · Partially Undoable · Not Reversible · Undone.
    var statusLabel: String {
        switch status {
        case .undone: return "Undone"
        case .expired: return "Undo Expired"
        case .partiallyUndone: return "Partially Undoable"
        case .undoFailed: return "Not Reversible"
        case .active:
            switch reversibility {
            case .reversible: return "Undo Available"
            case .partial: return "Partially Undoable"
            case .notReversible: return "Not Reversible"
            }
        }
    }

    /// True for changes that moved or renamed things ("put them back" means exactly these).
    var movesItems: Bool {
        operations.contains { operation in
            switch operation.step.arguments {
            case .organize(let spec): return spec.operation == .move
            case .fileMutation(.move): return true
            default: return false
            }
        }
    }

    /// Concise affected resources for History, e.g. ["report.pdf", "notes.txt", "→ University"].
    var affectedResources: [String] {
        var names: [String] = []
        for operation in operations {
            switch operation.step.arguments {
            case .fileMutation(let mutation):
                if let source = mutation.source { names.append((source as NSString).lastPathComponent) }
                else { names.append((mutation.destination as NSString).lastPathComponent) }
            case .organize(let spec):
                names += spec.sources.map { ($0 as NSString).lastPathComponent }
                if spec.sources.isEmpty { names.append(spec.summary) }
            case .createReminder(let draft): names.append("Reminder “\(draft.title)”")
            default: break
            }
        }
        var unique: [String] = []
        for name in names where !unique.contains(name) { unique.append(name) }
        return unique
    }

    /// What Undo did, in the same plain words as the result: "Moved 14 PDFs back".
    static func undoneDescription(forSummary summary: String) -> String {
        let text = summary.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        func between(_ prefix: String, _ separator: String) -> String? {
            guard text.hasPrefix(prefix), let range = text.range(of: separator, options: .backwards),
                  range.lowerBound > text.index(text.startIndex, offsetBy: prefix.count) else { return nil }
            return String(text[text.index(text.startIndex, offsetBy: prefix.count)..<range.lowerBound])
        }
        if text.hasSuffix(" to Hira recovery"), let item = between("Moved ", " to ") { return "Restored \(item)" }
        if text.hasPrefix("Renamed "), let range = text.range(of: " to ", options: .backwards) {
            let original = text[text.index(text.startIndex, offsetBy: "Renamed ".count)..<range.lowerBound]
            return "Renamed \(text[range.upperBound...]) back to \(original)"
        }
        if let items = between("Moved ", " to ") { return "Moved \(items) back" }
        if let items = between("Copied ", " to ") { return "Removed the copied \(items)" }
        if text.hasPrefix("Created folder ") {
            let body = String(text.dropFirst("Created folder ".count))
            if let range = body.range(of: "” in ") {
                return "Removed folder \(body[..<range.lowerBound])” from \(body[range.upperBound...])"
            }
            return "Removed folder " + body
        }
        if text.hasPrefix("Created ") || text.localizedCaseInsensitiveContains("reminder") { return "Removed: \(text)" }
        return "Undid: \(text)"
    }

    /// Builds a record from a finished task, or nil when nothing changed (searches, opening apps/files).
    static func make(plan: TaskPlan, tokens: [UUID: String]) -> HiraTransaction? {
        let completed = plan.steps.sorted { $0.order < $1.order }.filter { $0.status == .completed }
        let operations = completed.compactMap { step in
            step.reversible ? tokens[step.id].map { Operation(step: step, token: $0) } : nil
        }
        let irreversible = completed.filter { !$0.reversible && Self.changesSomething($0) }
            .map { $0.externalEffect ?? $0.arguments.historySummary }
        guard !operations.isEmpty || !irreversible.isEmpty else { return nil }
        let reversibility: Reversibility = irreversible.isEmpty ? .reversible
            : operations.isEmpty ? .notReversible : .partial
        let summary = operations.last?.step.resultSummary ?? completed.last?.resultSummary ?? plan.title
        return HiraTransaction(id: plan.id, title: String(plan.title.prefix(120)), summary: String(summary.prefix(300)),
                               createdAt: plan.finishedAt ?? Date(), operations: operations,
                               irreversibleEffects: irreversible.map { String($0.prefix(200)) },
                               reversibility: reversibility)
    }

    /// Steps that change the outside world but have no Hira rollback.
    private static func changesSomething(_ step: TaskStep) -> Bool {
        ["ui.performTask", "shortcut.run"].contains(step.capabilityIdentifier) || step.externalEffect != nil
    }
}

struct UndoOutcome: Equatable {
    let succeeded: Bool
    let message: String
}

/// Undo as a first-class action: the most recent undoable task can always be reversed with "undo",
/// Cmd+Z, or the Undo button. Each operation re-verifies current state before reversing (identity and
/// fingerprint checks in FileService), so newer user data is never overwritten.
@MainActor @Observable
final class UndoService {
    private(set) var transactions: [HiraTransaction] = []
    private(set) var isUndoing = false
    private let store: RuntimeStore?
    private let executor: any TaskCapabilityExecuting

    init(store: RuntimeStore?, executor: any TaskCapabilityExecuting) {
        self.store = store
        self.executor = executor
        transactions = ((try? store?.load(HiraTransaction.self, category: "hira-transaction")) ?? [])
            .sorted { $0.createdAt > $1.createdAt }
        pruneReleasedRecords()
    }

    var lastUndoable: HiraTransaction? { transactions.first(where: \.canUndo) }

    /// Forgets change records (Settings → Privacy → Clear History). Files and Hira recovery folders
    /// are untouched; only the ability to undo from Hira is removed.
    func clearRecords() {
        for transaction in transactions { try? store?.remove(key: "hira-transaction-\(transaction.id)") }
        transactions.removeAll()
    }

    func expire(before cutoff: Date) {
        let expiring = transactions.filter { $0.createdAt < cutoff && $0.canUndo }
        for var transaction in expiring {
            transaction.status = .expired
            save(transaction)
        }
    }

    func expireAllFileChanges() {
        let expiring = transactions.filter { $0.canUndo
            && $0.operations.contains(where: { operation in
                switch operation.step.arguments { case .fileMutation, .organize: true; default: false }
            }) }
        for var transaction in expiring {
            transaction.status = .expired
            save(transaction)
        }
    }

    func expire(fileTransactionIDs: Set<UUID>) {
        guard !fileTransactionIDs.isEmpty else { return }
        let expiring = transactions.filter { transaction in
            transaction.canUndo && transaction.operations.contains { operation in
                if let id = UUID(uuidString: operation.token) { return fileTransactionIDs.contains(id) }
                guard let data = operation.token.data(using: .utf8),
                      let group = try? JSONDecoder().decode(OrganizeRollbackToken.self, from: data) else { return false }
                return !fileTransactionIDs.isDisjoint(with: group.transactions)
            }
        }
        for var transaction in expiring { transaction.status = .expired; save(transaction) }
    }

    func transaction(id: UUID) -> HiraTransaction? { transactions.first { $0.id == id } }

    func record(plan: TaskPlan, tokens: [UUID: String]) {
        guard let transaction = HiraTransaction.make(plan: plan, tokens: tokens) else { return }
        save(transaction)
    }

    enum PutBackCandidate: Equatable {
        /// The most recent change moved things and can be undone: undo it.
        case undo(HiraTransaction)
        /// Something undoable exists but "put it back" might not mean it: confirm first.
        case confirm(HiraTransaction)
        case nothing
    }

    /// "put them back" / "move it back" only undoes without asking when the most recent change is an
    /// undoable move; otherwise it might be an ordinary move request, so Hira confirms.
    func putBackCandidate() -> PutBackCandidate {
        guard let last = lastUndoable else { return .nothing }
        return transactions.first?.id == last.id && last.movesItems ? .undo(last) : .confirm(last)
    }

    func undoLast() async -> UndoOutcome {
        guard let last = lastUndoable else {
            return UndoOutcome(succeeded: false, message: "There’s nothing of Hira’s to undo.")
        }
        return await undo(id: last.id)
    }

    func undo(id: UUID) async -> UndoOutcome {
        guard !isUndoing else { return UndoOutcome(succeeded: false, message: "Hira is already undoing something.") }
        guard var transaction = transaction(id: id), transaction.canUndo else {
            return UndoOutcome(succeeded: false, message: "That can’t be undone.")
        }
        isUndoing = true
        defer { isUndoing = false }
        var restored = 0, failed: [String] = []
        for index in transaction.operations.indices.reversed() where !transaction.operations[index].restored {
            let operation = transaction.operations[index]
            do {
                try await PerformanceMonitor.shared.measure(.runtime, operation: "undo") {
                    try await executor.rollback(step: operation.step, token: operation.token)
                }
                transaction.operations[index].restored = true
                restored += 1
            } catch {
                transaction.operations[index].error = String(error.localizedDescription.prefix(300))
                failed.append(error.localizedDescription)
            }
        }
        let remaining = transaction.operations.contains { !$0.restored }
        transaction.status = !remaining ? .undone : restored > 0 ? .partiallyUndone : .undoFailed
        let message: String
        if failed.isEmpty {
            let restoredSummaries = transaction.operations.reversed().compactMap(\.step.resultSummary)
                .map(HiraTransaction.undoneDescription(forSummary:))
            message = "↶ " + (restoredSummaries.isEmpty ? HiraTransaction.undoneDescription(forSummary: transaction.summary)
                                                         : restoredSummaries.prefix(2).joined(separator: " · "))
                + (restoredSummaries.count > 2 ? " · +\(restoredSummaries.count - 2) more" : "")
            transaction.undoMessage = nil
        } else if restored > 0 {
            message = "Partly undone. \(failed[0])"
            transaction.undoMessage = message
        } else {
            message = "Couldn’t undo. \(failed[0])"
            transaction.undoMessage = message
        }
        if !transaction.irreversibleEffects.isEmpty, failed.isEmpty {
            transaction.undoMessage = "Local changes undone. Not reversible: \(transaction.irreversibleEffects.joined(separator: ", "))"
        }
        save(transaction)
        return UndoOutcome(succeeded: failed.isEmpty, message: String(message.prefix(300)))
    }

    private func save(_ transaction: HiraTransaction) {
        try? store?.save(transaction, key: "hira-transaction-\(transaction.id)", category: "hira-transaction")
        transactions.removeAll { $0.id == transaction.id }
        transactions.insert(transaction, at: 0)
        transactions.sort { $0.createdAt > $1.createdAt }
        pruneReleasedRecords()
    }

    /// Bounds visual/audit metadata without ever evicting a transaction that still backs Undo.
    /// The list may intentionally exceed the limit when more than 200 actions remain undoable;
    /// retention expiry will make old entries eligible on a later event-driven pass.
    private func pruneReleasedRecords(limit: Int = 200) {
        guard transactions.count > limit else { return }
        let removable = transactions.reversed().filter { !$0.canUndo }
        let excess = min(transactions.count - limit, removable.count)
        guard excess > 0 else { return }
        let ids = Set(removable.prefix(excess).map(\.id))
        for id in ids { try? store?.remove(key: "hira-transaction-\(id)") }
        transactions.removeAll { ids.contains($0.id) }
    }
}
