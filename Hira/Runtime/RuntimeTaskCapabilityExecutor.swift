import Foundation

@MainActor
final class RuntimeTaskCapabilityExecutor: TaskCapabilityExecuting {
    static let supportedCapabilityIdentifiers: Set<String> = [
        CapabilityRegistry.list.id, CapabilityRegistry.search.id,
        CapabilityRegistry.createFolder.id, CapabilityRegistry.copy.id,
        CapabilityRegistry.move.id, CapabilityRegistry.delete.id,
        CapabilityRegistry.rename.id, CapabilityRegistry.organize.id,
        CapabilityRegistry.findPhotoDuplicates.id, CapabilityRegistry.findSimilarPhotos.id,
        CapabilityRegistry.findCalendarEvents.id, CapabilityRegistry.findReminders.id,
        CapabilityRegistry.createReminder.id, CapabilityRegistry.launchApplication.id,
        CapabilityRegistry.activateApplication.id, CapabilityRegistry.openResource.id,
        CapabilityRegistry.openURL.id, CapabilityRegistry.runShortcut.id,
        CapabilityRegistry.performUITask.id
    ]
    /// Executed for the simple-action fast path only; the multi-step planner does not offer them.
    static let fastPathOnlyCapabilityIdentifiers: Set<String> = [CapabilityRegistry.rename.id, CapabilityRegistry.organize.id]
    private let files: HiraRuntime
    private let photos: PhotosRuntime
    private let productivity: ProductivityRuntime
    private let automation: AutomationRuntime
    private let uiAgent: AgentExecutionLoop
    /// The user's default for existing destinations; explicit per-request choices override it.
    private let defaultCollision: () -> CollisionPolicy

    init(files: HiraRuntime, photos: PhotosRuntime, productivity: ProductivityRuntime,
         automation: AutomationRuntime, uiAgent: AgentExecutionLoop,
         defaultCollision: @escaping () -> CollisionPolicy = { .keepBoth }) {
        self.defaultCollision = defaultCollision
        self.files = files
        self.photos = photos
        self.productivity = productivity
        self.automation = automation
        self.uiAgent = uiAgent
    }

    var runtimeFiles: HiraRuntime { files }
    var defaultCollisionPolicy: CollisionPolicy { defaultCollision() }

    func execute(step: TaskStep, memory: TaskMemory) async throws -> TaskStepResult {
        switch step.arguments {
        case .none where step.capabilityIdentifier == CapabilityRegistry.list.id:
            return try await files.executeTaskFileQuery(nil)
        case .fileQuery(let query):
            return try await files.executeTaskFileQuery(resolve(query, memory: memory))
        case .organize(let spec):
            return try await organize(spec, memory: memory, taskID: memory.rootTaskID ?? step.id)
        case .fileMutation(let mutation):
            var resolved = try resolve(mutation, memory: memory)
            // "Move X into Folder": an existing folder destination means inside it, never a new name.
            if step.capabilityIdentifier != CapabilityRegistry.rename.id {
                resolved = try await placingInsideExistingFolder(resolved)
            }
            var replaced: UUID?
            switch try await applyCollisionPolicy(to: resolved, policy: defaultCollision()) {
            case .proceed(let mutation, let setAside): resolved = mutation; replaced = setAside
            case .skip(let reason): return TaskStepResult(summary: reason)
            }
            var result = try await files.executeTaskFileMutation(resolved, taskID: memory.rootTaskID ?? step.id)
            if let replaced, let moved = result.rollbackToken.flatMap(UUID.init(uuidString:)) {
                // Undo must restore both: put the item back, then return the replaced original.
                result.rollbackToken = try String(decoding: JSONEncoder().encode(
                    OrganizeRollbackToken(transactions: [replaced, moved])), as: UTF8.self)
            }
            if case .createFolder(let created) = resolved {
                result.resolvedResources[CreatedResourceBinding.key(forCreatedPath: created)] = created
            }
            return TaskStepResult(summary: Self.resultSummary(for: resolved, renaming: step.capabilityIdentifier == CapabilityRegistry.rename.id),
                                  resolvedResources: result.resolvedResources, rollbackToken: result.rollbackToken)
        case .photoScan(let similar):
            let summary = similar ? await photos.findSimilarPhotos() : await photos.findExactDuplicates()
            return TaskStepResult(summary: summary.modelOutput())
        case .calendarQuery(let start, let end, let title):
            let output = await productivity.findEvents(start: start, end: end, titleContains: title)
            return TaskStepResult(summary: String(output.prefix(500)))
        case .reminderQuery(let start, let end, let title):
            let output = await productivity.findReminders(start: start, end: end, titleContains: title)
            return TaskStepResult(summary: String(output.prefix(500)))
        case .createReminder(let draft):
            let group = try await productivity.executeApprovedTask(title: "Task reminder", mutations: [.createReminder(draft)])
            try Self.requireCompleted(group)
            let due = draft.dueDate.map { " · " + $0.formatted(date: .abbreviated, time: draft.dueIsDateOnly ? .omitted : .shortened) } ?? ""
            return TaskStepResult(summary: "Added reminder “\(draft.title)”" + due, rollbackToken: group.id.uuidString)
        case .application(let name, let bundleIdentifier):
            let app = try automation.resolveApplicationItem(name: name, bundleIdentifier: bundleIdentifier)
            if step.capabilityIdentifier == CapabilityRegistry.launchApplication.id { try await automation.launch(app) }
            else { try automation.activate(app) }
            return TaskStepResult(summary: "\(step.capabilityIdentifier == CapabilityRegistry.launchApplication.id ? "Launched" : "Activated") \(app.displayName).")
        case .openResource(let path, let applicationName):
            let substituted = try resolve(path, memory: memory)
            let resolvedPath = CreatedResourceBinding.resolve(substituted, in: memory.resolvedResources) ?? substituted
            let appHandle = try applicationName.map { try automation.resolveApplicationHandle(name: $0) }
            let group = try await productivity.executeApprovedTask(title: "Open authorised resource",
                mutations: [.openResource(path: resolvedPath, applicationHandle: appHandle)])
            try Self.requireCompleted(group)
            let name = (FileService.trimmedFolder(resolvedPath) as NSString).lastPathComponent
            return TaskStepResult(summary: "Opened “\(name)”" + (applicationName.map { " in \($0)" } ?? ""))
        case .openURL(let address):
            let safe = try automation.safeWebAddress(address)
            try await automation.open(safe)
            return TaskStepResult(summary: "Opened \(safe.displayAddress).")
        case .shortcut(let name, let input):
            let dispatch = try automation.shortcut(named: name, textInput: input)
            try await automation.run(dispatch)
            return TaskStepResult(summary: "Dispatched Shortcut “\(dispatch.shortcut.name)”.")
        case .uiTask(let applicationName, let bundleIdentifier, let goal):
            var app = try automation.resolveApplicationItem(name: applicationName, bundleIdentifier: bundleIdentifier)
            if !app.isRunning {
                try await automation.launch(app)
                app = try automation.resolveApplicationItem(name: applicationName, bundleIdentifier: bundleIdentifier)
            }
            guard app.processIdentifier != nil else { throw AutomationError.applicationNotFound }
            let result = await uiAgent.start(request: goal, target: app, taskScopeApproved: true,
                                             externalEffectApproved: step.externalEffect != nil)
            if result.status == .needsUserInput {
                throw TaskOrchestratorError.clarification(result.summary, ["Continue after completing this securely"])
            }
            guard result.status == .completed else {
                throw TaskRuntimeExecutionError.uiTask(result.summary)
            }
            return TaskStepResult(summary: result.summary)
        default:
            throw TaskPolicyError.invalidArguments(step.capabilityIdentifier)
        }
    }

    /// The productivity runtime reports a failed (rolled-back) group instead of throwing; a task step
    /// must never be marked completed with a failure message as its result.
    static func requireCompleted(_ group: ProductivityHistoryGroup) throws {
        guard group.status == .completed else {
            throw TaskRuntimeExecutionError.actionFailed(group.actions.compactMap(\.error).first ?? group.message)
        }
    }

    /// Plain-language outcome: "Moved “report.pdf” to University", not a transaction log line.
    static func resultSummary(for mutation: FileMutation, renaming: Bool) -> String {
        func name(_ path: String) -> String { (path as NSString).lastPathComponent }
        func folder(_ path: String) -> String { displayFolder(FileService.split(path).parent) }
        switch mutation {
        case .createFolder(let path):
            let parent = FileService.split(path).parent
            return "Created folder “\(name(path))”" + (parent.isEmpty ? "" : " in \(displayFolder(parent))")
        case .move(let source, let destination):
            return renaming ? "Renamed “\(name(source))” to “\(name(destination))”"
                            : "Moved “\(name(source))” to \(folder(destination))"
        case .copy(let source, let destination):
            return "Copied “\(name(source))” to \(folder(destination))"
        case .delete(let source, _):
            return "Moved “\(name(source))” to Hira recovery"
        }
    }

    /// "Documents/University" → "University"; the home folder reads as "Home".
    static func displayFolder(_ path: String) -> String {
        let trimmed = FileService.trimmedFolder(path)
        if trimmed.isEmpty || trimmed == "~" || trimmed == NSHomeDirectory() { return "Home" }
        return (trimmed as NSString).lastPathComponent
    }

    func rollback(step: TaskStep, token: String) async throws {
        switch step.arguments {
        case .organize where token.hasPrefix("{"), .fileMutation where token.hasPrefix("{"):
            // Reverse every item in reverse order; report accurately if any could not be restored.
            guard let data = token.data(using: .utf8),
                  let record = try? JSONDecoder().decode(OrganizeRollbackToken.self, from: data) else {
                throw TaskOrchestratorError.rollbackUnavailable
            }
            var failures: [String] = []
            for id in record.transactions.reversed() {
                do { try await files.rollbackTaskFileMutation(token: id.uuidString) }
                catch { failures.append(error.localizedDescription) }
            }
            if !failures.isEmpty {
                throw TaskRuntimeExecutionError.partialRollback(record.transactions.count - failures.count,
                                                                record.transactions.count, failures.first ?? "")
            }
        case .fileMutation: try await files.rollbackTaskFileMutation(token: token)
        case .createReminder:
            guard let id = UUID(uuidString: token) else { throw TaskOrchestratorError.rollbackUnavailable }
            try await productivity.undo(groupID: id)
        default: throw TaskOrchestratorError.rollbackUnavailable
        }
    }

    func cancelActiveWork() async {
        uiAgent.stop()
        photos.cancelScan()
    }

    private func resolve(_ value: String, memory: TaskMemory) throws -> String {
        var result = value
        for (key, replacement) in memory.resolvedResources {
            result = result.replacingOccurrences(of: "{{\(key)}}", with: replacement)
        }
        guard !result.contains("{{"), !result.contains("}}") else {
            throw TaskRuntimeExecutionError.unresolvedResource
        }
        return result
    }

    private func resolve(_ mutation: FileMutation, memory: TaskMemory) throws -> FileMutation {
        switch mutation {
        case .createFolder(let path): .createFolder(path: try resolve(path, memory: memory))
        case .copy(let source, let destination):
            .copy(source: try resolve(source, memory: memory), destination: try resolve(destination, memory: memory))
        case .move(let source, let destination):
            .move(source: try resolve(source, memory: memory), destination: try resolve(destination, memory: memory))
        case .delete(let source, let id): .delete(source: try resolve(source, memory: memory), recoveryID: id)
        }
    }
}

enum TaskRuntimeExecutionError: LocalizedError {
    case uiTask(String), unresolvedResource, notFound(String), partialRollback(Int, Int, String), actionFailed(String)
    var errorDescription: String? {
        switch self {
        case .uiTask(let message), .actionFailed(let message): message
        case .notFound(let name): "Couldn’t find “\(name)”."
        case .partialRollback(let done, let total, let reason):
            "Restored \(done) of \(total) items. \(reason)"
        case .unresolvedResource:
            "A required result from an earlier task step was unavailable. The unresolved value was not sent to the runtime."
        }
    }
}
