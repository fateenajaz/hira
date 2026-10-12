import Foundation
import Observation

/// Sequential, best-effort groups. This never treats a multi-file change as filesystem-atomic.
@MainActor @Observable
final class PlanCoordinator {
    private(set) var groups: [TransactionGroup] = []
    private(set) var isBusy = false
    let transactions: TransactionManager
    let logger: ActivityLogger
    private var store: RuntimeStore? { transactions.store }

    init(transactions: TransactionManager, logger: ActivityLogger) {
        self.transactions = transactions
        self.logger = logger
        if let store {
            groups = (try? store.load(TransactionGroup.self, category: "group"))?.sorted { $0.timestamp > $1.timestamp } ?? []
            for index in groups.indices where [.approved, .executing, .rollingBack].contains(groups[index].status) {
                groups[index].status = .interrupted
                groups[index].error = "The app stopped during this plan. Inspect individual transaction records; it will not resume automatically."
                try? persist(groups[index])
            }
        }
    }

    func validate(title: String, summary: String, operations: [FileMutation], permission: RuntimePermission) async -> PreparedPlan {
        let operations = canonicalizeNewFolderReferences(in: operations)
        var plan = ActionPlan(title: String(title.prefix(120)), summary: String(summary.prefix(500)), actions: operations.map { PlannedAction(operation: $0) })
        if operations.isEmpty || operations.count > 100 {
            plan.validation = .invalid
            plan.validationError = "A plan must contain between 1 and 100 concrete actions. Narrow your request."
            return PreparedPlan(plan: plan, permission: permission, steps: [])
        }
        var steps: [PreparedMutation?] = []
        var newFolders = Set<String>()
        var destinations = Set<String>()
        var removedSources = Set<String>()
        for index in plan.actions.indices {
            let operation = operations[index]
            do {
                try Task.checkCancellation()
                try transactions.store?.checkHealth()
                try PermissionEngine().authorize(operation, permission: permission)
                let destinationKey = operation.destination.precomposedStringWithCanonicalMapping.lowercased()
                guard !destinations.contains(destinationKey) else { throw MutationError.io("Another action already targets this destination.") }
                if let source = operation.source {
                    guard !removedSources.contains(source.lowercased()), !destinations.contains(source.lowercased()) else {
                        throw MutationError.io("This source is moved, removed or produced by an earlier action. Split dependent file rewrites into separate plans.")
                    }
                }
                let parent = (operation.destination as NSString).deletingLastPathComponent
                let prepared: PreparedMutation
                if !operation.isDelete && newFolders.contains(parent) {
                    prepared = try await transactions.files.prepareWithNewParent(operation, permission: permission)
                } else { prepared = try await transactions.prepare(operation, permission: permission) }
                plan.actions[index].validated = true
                steps.append(prepared)
                destinations.insert(destinationKey)
                if case .createFolder(let path) = operation { newFolders.insert(path) }
                if case .move(let source, _) = operation { removedSources.insert(source.lowercased()) }
                if case .delete(let source, _) = operation { removedSources.insert(source.lowercased()) }
            } catch {
                plan.actions[index].validationError = safeMessage(error)
                steps.append(nil)
            }
        }
        plan.validation = plan.actions.allSatisfy(\.validated) ? .valid : .invalid
        return PreparedPlan(plan: plan, permission: permission, steps: steps)
    }

    /// A plan may refer to a folder it creates using different letter case. Preserve the spelling
    /// of the create step so review and execution behave consistently on every filesystem.
    private func canonicalizeNewFolderReferences(in operations: [FileMutation]) -> [FileMutation] {
        var foldersByFoldedPath: [String: String] = [:]
        var mostRecentFolder: String?
        func destinationUsingKnownParent(_ path: String) -> String {
            let parent = (path as NSString).deletingLastPathComponent
            guard !parent.isEmpty, let canonicalParent = foldersByFoldedPath[parent.precomposedStringWithCanonicalMapping.lowercased()] else {
                return path
            }
            return (canonicalParent as NSString).appendingPathComponent((path as NSString).lastPathComponent)
        }
        func concreteFileDestination(source: String, destination: String) -> String {
            let canonical = destinationUsingKnownParent(destination)
            let hasNoParent = (canonical as NSString).deletingLastPathComponent.isEmpty
            let repeatsSourceName = (canonical as NSString).lastPathComponent.caseInsensitiveCompare(
                (source as NSString).lastPathComponent) == .orderedSame
            if hasNoParent, repeatsSourceName, let mostRecentFolder {
                return (mostRecentFolder as NSString).appendingPathComponent((source as NSString).lastPathComponent)
            }
            return canonical
        }
        return operations.map { operation in
            switch operation {
            case .createFolder(let path):
                let canonicalPath = destinationUsingKnownParent(path)
                foldersByFoldedPath[canonicalPath.precomposedStringWithCanonicalMapping.lowercased()] = canonicalPath
                mostRecentFolder = canonicalPath
                return .createFolder(path: canonicalPath)
            case .copy(let source, let destination):
                return .copy(source: source, destination: concreteFileDestination(source: source, destination: destination))
            case .move(let source, let destination):
                return .move(source: source, destination: concreteFileDestination(source: source, destination: destination))
            case .delete:
                return operation
            }
        }
    }

    func execute(_ prepared: PreparedPlan) async throws -> TransactionGroup {
        guard !isBusy, !transactions.isBusy else { throw MutationError.busy }
        guard prepared.plan.validation == .valid, prepared.steps.count == prepared.plan.actions.count,
              prepared.steps.allSatisfy({ $0 != nil }) else { throw MutationError.io("The entire plan must pass validation before execution.") }
        try store?.checkHealth()
        isBusy = true
        defer { isBusy = false }
        let group = TransactionGroup(id: prepared.plan.id, plan: prepared.plan, permission: prepared.permission,
                                     actions: prepared.plan.actions.map { GroupAction(action: $0) })
        try persist(group)
        groups.insert(group, at: 0)
        var createdFolders: [String: FileIdentity] = [:]
        for index in group.actions.indices {
            groups[0].status = .executing
            groups[0].actions[index].execution = .executing
            try persist(groups[0])
            do {
                var step = prepared.steps[index]!
                if step.destinationParent == nil && !step.operation.isDelete {
                    let parent = (step.operation.destination as NSString).deletingLastPathComponent
                    guard let expectedParent = createdFolders[parent] else { throw MutationError.changed }
                    let actual = try await transactions.prepare(step.operation, permission: prepared.permission)
                    guard actual.rootIdentity == step.rootIdentity, actual.sourceParent == step.sourceParent,
                          actual.sourceFingerprint == step.sourceFingerprint, actual.destinationParent == expectedParent else { throw MutationError.changed }
                    step = actual
                }
                let transaction = try await transactions.execute(step, groupID: group.id)
                groups[0].actions[index].transactionID = transaction.id
                groups[0].actions[index].execution = .executed
                if case .createFolder(let path) = step.operation { createdFolders[path] = transaction.destinationFingerprint?.identity }
                event(step.operation, permission: prepared.permission, status: step.operation.isDelete ? .fileDeletedToRecovery : .executed, message: step.operation.summary)
                try persist(groups[0])
            } catch {
                groups[0].actions[index].execution = .failed
                groups[0].actions[index].error = safeMessage(error)
                groups[0].actions[index].transactionID = transactions.transactions.first(where: { $0.groupID == group.id && $0.operation == group.actions[index].action.operation })?.id
                groups[0].status = .failed
                groups[0].error = "Action \(index + 1) failed: \(safeMessage(error)). Later actions were not executed."
                event(group.actions[index].action.operation, permission: prepared.permission, status: .failed, message: groups[0].error!)
                try persist(groups[0])
                return try await rollback(index: 0, permission: prepared.permission, automatic: true)
            }
        }
        groups[0].status = .completed
        try persist(groups[0])
        return groups[0]
    }

    func undo(groupID: UUID, permission: RuntimePermission) async throws -> TransactionGroup {
        guard !isBusy, !transactions.isBusy else { throw MutationError.busy }
        guard let index = groups.firstIndex(where: { $0.id == groupID }), groups[index].canUndo else {
            throw MutationError.io("This plan cannot currently be undone.")
        }
        guard groups[index].permission.id == permission.id else { throw MutationError.wrongScope }
        isBusy = true
        defer { isBusy = false }
        return try await rollback(index: index, permission: permission, automatic: false)
    }

    func recordIndividualUndo(transactionID: UUID) throws {
        for groupIndex in groups.indices {
            if let actionIndex = groups[groupIndex].actions.firstIndex(where: { $0.transactionID == transactionID }) {
                groups[groupIndex].actions[actionIndex].rollback = .succeeded
                groups[groupIndex].actions[actionIndex].rollbackError = nil
                if groups[groupIndex].actions.filter({ $0.execution == .executed }).allSatisfy({ $0.rollback == .succeeded }) {
                    groups[groupIndex].status = groups[groupIndex].actions.contains(where: { $0.execution == .failed }) ? .rolledBack : .undone
                }
                try persist(groups[groupIndex])
            }
        }
    }

    private func rollback(index: Int, permission: RuntimePermission, automatic: Bool) async throws -> TransactionGroup {
        try store?.checkHealth()
        groups[index].status = .rollingBack
        try persist(groups[index])
        for stepIndex in groups[index].actions.indices.reversed() {
            let step = groups[index].actions[stepIndex]
            guard step.rollback != .succeeded, let transactionID = step.transactionID,
                  let transaction = transactions.transactions.first(where: { $0.id == transactionID }), transaction.canUndo else { continue }
            groups[index].actions[stepIndex].rollback = .started
            try persist(groups[index])
            event(step.action.operation, permission: permission, status: .rollbackStarted, message: "Undo: " + step.action.operation.summary)
            do {
                _ = try await transactions.undo(id: transactionID, permission: permission)
                groups[index].actions[stepIndex].rollback = .succeeded
                groups[index].actions[stepIndex].rollbackError = nil
                event(step.action.operation, permission: permission, status: step.action.operation.isDelete ? .fileRestored : .rollbackSucceeded, message: step.action.operation.summary)
                try persist(groups[index])
            } catch {
                groups[index].actions[stepIndex].rollback = .failed
                groups[index].actions[stepIndex].rollbackError = safeMessage(error)
                groups[index].status = .partiallyRolledBack
                event(step.action.operation, permission: permission, status: .rollbackFailed, message: safeMessage(error))
                try persist(groups[index])
                return groups[index] // Stop at the first unsafe undo; never force dependent cleanup.
            }
        }
        let unresolved = groups[index].actions.contains { $0.execution == .executed && $0.rollback != .succeeded }
        groups[index].status = unresolved ? .partiallyRolledBack : automatic ? .rolledBack : .undone
        try persist(groups[index])
        return groups[index]
    }

    private func persist(_ group: TransactionGroup) throws { try store?.save(group, key: "group-\(group.id)", category: "group") }

    private func event(_ operation: FileMutation, permission: RuntimePermission, status: ActivityEntry.Status, message: String) {
        logger.record(ActivityEntry(action: AgentAction(capability: operation.capability, query: nil, resource: permission.root.lastPathComponent), status: status, summary: message))
    }
    private func safeMessage(_ error: Error) -> String {
        if error is MutationError || error is PermissionError || error is PersistenceError { return error.localizedDescription }
        if error is CancellationError { return "Cancelled" }
        return "Filesystem validation or persistence failed. Inspect History and reauthorise if necessary."
    }
}
