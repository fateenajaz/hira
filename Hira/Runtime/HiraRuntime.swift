import Foundation
import Observation

@MainActor @Observable
final class HiraRuntime {
    let folders: any FolderPermissionProviding
    private let logger: ActivityLogger
    private let permissions = PermissionEngine()
    let files = FileService()

    let transactions: TransactionManager
    let plans: PlanCoordinator
    let planProposals: PlanProposalManager
    private(set) var pendingAction: PendingAction?
    private(set) var isProposing = false
    private(set) var rejectionNotice: String?
    private var submittedRead = false
    private var submittedMutationProposal = false
    private var confirmation: CheckedContinuation<Bool, Never>?

    init(folders: any FolderPermissionProviding, logger: ActivityLogger, store: RuntimeStore? = nil,
         recoveryRetentionDays: Int = 30) {
        self.folders = folders
        self.logger = logger
        self.transactions = TransactionManager(files: files, store: store, retentionDays: recoveryRetentionDays)
        self.plans = PlanCoordinator(transactions: transactions, logger: logger)
        self.planProposals = PlanProposalManager(coordinator: plans, folders: folders, logger: logger)
    }

    func proposePlan(title: String, summary: String, operations: [FileMutation]) async -> String {
        guard !submittedMutationProposal else {
            return "No further modification can be proposed in this request. The first proposal is authoritative. Wait for a new user request."
        }
        guard !isProposing, !transactions.isBusy, !plans.isBusy, rejectionNotice == nil else { return "Not executed: another proposal is active or this request was cancelled." }
        submittedMutationProposal = true
        isProposing = true
        defer { isProposing = false }
        let outcome = await planProposals.propose(title: title, summary: summary, operations: operations)
        rejectionNotice = outcome.notice
        return outcome.response
    }

    func undoPlan(id: UUID) async throws -> TransactionGroup {
        guard !isProposing else { throw MutationError.busy }
        return try await plans.undo(groupID: id, permission: folders.permission())
    }

    func beginRequest() {
        guard !isProposing, !transactions.isBusy, !plans.isBusy else { return }
        rejectionNotice = nil
        submittedRead = false
        submittedMutationProposal = false
    }

    /// Tools can only propose. They have no reference to the UI approval mechanism.
    func propose(_ operation: FileMutation) async -> String {
        let action = AgentAction(capability: operation.capability, query: nil,
                                 resource: folders.selectedURL?.lastPathComponent ?? "No authorised folder")
        guard rejectionNotice == nil else {
            record(action, .rejected, "Further proposals stopped after user cancellation.")
            return "Cancelled. Do not retry: the user rejected a change in this request. A new user request is required."
        }
        guard !submittedMutationProposal else {
            record(action, .rejected, "A modification proposal was already handled in this request. No additional proposal was accepted.")
            return "No further modification can be proposed in this request. The first proposal is authoritative. Wait for a new user request."
        }
        guard !isProposing, !transactions.isBusy, !plans.isBusy else {
            record(action, .rejected, MutationError.busy.localizedDescription)
            return "Not executed: another modification is pending."
        }
        submittedMutationProposal = true
        isProposing = true
        defer { isProposing = false }
        do {
            try Task.checkCancellation()
            try transactions.store?.checkHealth()
            let permission = try folders.permission()
            try permissions.authorize(operation, permission: permission)
            let prepared = try await transactions.prepare(operation, permission: permission)
            guard try folders.permission().id == permission.id else { throw MutationError.wrongScope }
            let pending = PendingAction(id: action.id, timestamp: Date(), operation: operation, folderName: action.resource)
            record(action, .proposed, operation.summary)
            let approved = await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    guard !Task.isCancelled else { continuation.resume(returning: false); return }
                    confirmation = continuation
                    pendingAction = pending
                }
            } onCancel: {
                Task { @MainActor in self.resolveConfirmation(id: pending.id, approved: false) }
            }
            guard approved else {
                rejectionNotice = "Cancelled \(operation.capability.name): \(operation.summary). No change was made for this proposal. Any earlier completed actions remain visible in Activity."
                record(action, .rejected, "User declined or cancelled. Nothing changed. " + operation.summary)
                return "Rejected. The user did not approve this proposal. Nothing was changed. Do not propose it again without a new user request."
            }
            record(action, .approved, operation.summary)
            try Task.checkCancellation()
            guard try folders.permission().id == permission.id else { throw MutationError.wrongScope }
            let transaction = try await transactions.execute(prepared)
            record(action, operation.isDelete ? .fileDeletedToRecovery : .executed, operation.summary + " · Undo/Restore available in History.")
            return "Executed successfully after explicit user approval: \(operation.capability.name), \(operation.summary). Transaction: \(transaction.id)."
        } catch {
            let status: ActivityEntry.Status = error is PermissionError ? .denied : error is CancellationError ? .cancelled : .failed
            let message = mutationMessage(error)
            record(action, status, operation.summary + " · " + message)
            return "Operation did not complete. Inspect History before retrying: " + message
        }
    }

    /// Invoked only by native UI controls. Stale or repeated button clicks cannot approve another action.
    func resolveConfirmation(id: UUID, approved: Bool) {
        guard pendingAction?.id == id, let continuation = confirmation else { return }
        confirmation = nil
        pendingAction = nil
        continuation.resume(returning: approved)
    }

    func cancelPendingAction() {
        planProposals.cancel()
        if let id = pendingAction?.id { resolveConfirmation(id: id, approved: false) }
    }

    func undo(transactionID: UUID) async throws {
        guard !isProposing else { throw MutationError.busy }
        guard let transaction = transactions.transactions.first(where: { $0.id == transactionID }) else {
            throw MutationError.io("Transaction not found.")
        }
        let action = AgentAction(capability: transaction.operation.capability, query: nil,
                                 resource: folders.selectedURL?.lastPathComponent ?? "No authorised folder")
        do {
            try transactions.store?.checkHealth()
            let permission = try folders.permission()
            _ = try await transactions.undo(id: transactionID, permission: permission)
            try plans.recordIndividualUndo(transactionID: transactionID)
            record(action, transaction.operation.isDelete ? .fileRestored : .undone, transaction.operation.summary)
        } catch {
            record(action, .failed, "Undo refused: " + mutationMessage(error))
            throw error
        }
    }

    private func record(_ action: AgentAction, _ status: ActivityEntry.Status, _ summary: String) {
        logger.record(ActivityEntry(action: action, status: status, summary: summary))
    }

    private func mutationMessage(_ error: Error) -> String {
        if error is PermissionError || error is MutationError || error is PersistenceError { return error.localizedDescription }
        if error is CancellationError { return "Operation cancelled." }
        return "The filesystem operation failed. Check folder access and inspect the activity log."
    }

    enum Request: Sendable {
        case list
        case search(query: String)
        var capability: AgentCapability {
            switch self { case .list: CapabilityRegistry.list; case .search: CapabilityRegistry.search }
        }
        var query: String? {
            switch self { case .list: nil; case .search(let query): query }
        }
    }

    func execute(_ request: Request) async -> String {
        guard !submittedRead else {
            return "No further file lookup is available in this request. Use the concrete relative paths from the first result."
        }
        submittedRead = true
        let action = AgentAction(capability: request.capability, query: request.query,
                                 resource: folders.selectedURL?.lastPathComponent ?? "No authorised folder")
        do {
            try Task.checkCancellation()
            try transactions.store?.checkHealth()
            let permission = try folders.permission()
            try permissions.authorize(permission.root, permission: permission)
            let result: ActionResult
            switch request {
            case .list: result = try await files.listFiles(permission: permission)
            case .search(let query):
                guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, query.count <= 200 else {
                    throw RuntimeError.invalidQuery
                }
                result = try await files.searchFiles(permission: permission, query: query)
            }
            let output = try result.toolOutput()
            logger.record(ActivityEntry(action: action, status: .allowed,
                summary: "\(result.totalMatchCount) matches; \(result.items.count) returned."
                    + (result.scanIncomplete ? " Scan incomplete; count is a lower bound." : "")
                    + (result.skippedCount > 0 ? " \(result.skippedCount) items skipped." : "")))
            return output
        } catch {
            let status: ActivityEntry.Status = error is PermissionError ? .denied : error is CancellationError ? .cancelled : .failed
            // Do not send OS error strings containing absolute paths into the model.
            let message = error is PermissionError || error is RuntimeError ? error.localizedDescription
                : error is CancellationError ? "Operation cancelled." : "Could not list this folder. Check folder access and try again."
            logger.record(ActivityEntry(action: action, status: status, summary: message))
            return "Capability \(status.rawValue): \(message) No results are available from this invocation."
        }
    }

    func executeTaskFileQuery(_ query: String?) async throws -> TaskStepResult {
        try transactions.store?.checkHealth()
        let permission = try folders.permission()
        try permissions.authorize(permission.root, permission: permission)
        let result: ActionResult
        if let query { result = try await files.searchFiles(permission: permission, query: query) }
        else { result = try await files.listFiles(permission: permission) }
        let sorted = result.items.sorted {
            ($0.modificationDate ?? .distantPast) > ($1.modificationDate ?? .distantPast)
        }
        var resources: [String: String] = [:]
        if let first = sorted.first { resources["latestFile"] = first.relativePath }
        for (index, item) in sorted.prefix(20).enumerated() { resources["file\(index + 1)"] = item.relativePath }
        let deterministicLatest = query.map {
            let value = $0.lowercased()
            return value.contains("latest") || value.contains("newest")
        } ?? false
        if result.totalMatchCount > 1, !deterministicLatest { resources["requiresRefinement"] = "true" }
        let summary = "Found \(result.totalMatchCount) matching item\(result.totalMatchCount == 1 ? "" : "s")."
        logger.record(ActivityEntry(action: AgentAction(capability: query == nil ? CapabilityRegistry.list : CapabilityRegistry.search,
            query: query, resource: folders.selectedURL?.lastPathComponent ?? "Authorised folder"),
            status: .allowed, summary: summary))
        return TaskStepResult(summary: summary, resolvedResources: resources)
    }

    func executeTaskFileMutation(_ mutation: FileMutation, taskID: UUID) async throws -> TaskStepResult {
        try transactions.store?.checkHealth()
        let permission = try folders.permission()
        try permissions.authorize(mutation, permission: permission)
        let prepared = try await transactions.prepare(mutation, permission: permission)
        guard try folders.permission().id == permission.id else { throw MutationError.wrongScope }
        let transaction = try await transactions.execute(prepared, groupID: taskID)
        logger.record(ActivityEntry(action: AgentAction(capability: mutation.capability, query: nil,
            resource: folders.selectedURL?.lastPathComponent ?? "Authorised folder"), status: .executed,
            summary: mutation.summary + " · Task rollback available."))
        return TaskStepResult(summary: mutation.summary, rollbackToken: transaction.id.uuidString)
    }

    func rollbackTaskFileMutation(token: String) async throws {
        guard let id = UUID(uuidString: token) else { throw MutationError.changed }
        _ = try await transactions.undo(id: id, permission: folders.permission())
    }
}

private enum RuntimeError: LocalizedError {
    case invalidQuery
    var errorDescription: String? { "Use a filename or extension query between 1 and 200 characters." }
}
