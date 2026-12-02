import Foundation
import Observation
import os

@MainActor
protocol TaskCapabilityExecuting: AnyObject {
    func execute(step: TaskStep, memory: TaskMemory) async throws -> TaskStepResult
    func rollback(step: TaskStep, token: String) async throws
    func cancelActiveWork() async
}

extension TaskCapabilityExecuting {
    func rollback(step: TaskStep, token: String) async throws { throw TaskOrchestratorError.rollbackUnavailable }
    func cancelActiveWork() async {}
}

@MainActor
protocol TaskPlanRefining: AnyObject {
    func refine(plan: TaskPlan, memory: TaskMemory, afterStep: TaskStep) async throws -> [TaskStep]
}

struct TaskApprovalRequest: Identifiable, Sendable, Equatable {
    let id: UUID
    let planID: UUID
    let title: String
    let goal: String
    let review: String
    let highestRisk: ActionRisk
}

struct TaskEffectApprovalRequest: Identifiable, Sendable, Equatable {
    let id: UUID
    let planID: UUID
    let stepID: UUID
    let action: String
    let reason: String
}

struct TaskClarificationRequest: Identifiable, Sendable, Equatable {
    let id: UUID
    let prompt: String
    let options: [String]
}

enum TaskOrchestratorError: LocalizedError {
    case busy, rejected, timedOut, dependencyFailed, rollbackUnavailable, clarification(String, [String])
    var errorDescription: String? {
        switch self {
        case .busy: "Another task is already active."
        case .rejected: "The task was stopped by the user."
        case .timedOut: "The 30-minute foreground task limit was reached."
        case .dependencyFailed: "A required earlier step did not complete."
        case .rollbackUnavailable: "This action cannot be rolled back safely by Hira."
        case .clarification(let prompt, _): prompt
        }
    }
}

@MainActor @Observable
final class TaskOrchestrator {
    private let planner: any TaskPlanning
    private let executor: any TaskCapabilityExecuting
    private let refiner: (any TaskPlanRefining)?
    private let store: RuntimeStore?
    private let settings: HiraSettings?
    private var operation: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var planContinuation: CheckedContinuation<Bool, Never>?
    private var effectContinuation: CheckedContinuation<Bool, Never>?
    private var clarificationContinuation: CheckedContinuation<String?, Never>?
    private var rollbackTokens: [UUID: String] = [:]
    private var undoOnStop = false
    private var rootTaskID: UUID?
#if DEBUG
    private let acceptanceLog = Logger(subsystem: "com.fateen.Hira", category: "orchestrator")
    let trace = EndToEndTaskTrace()
#endif

    private(set) var activePlan: TaskPlan?
    private(set) var memory = TaskMemory()
    private(set) var pendingApproval: TaskApprovalRequest?
    private(set) var pendingEffectApproval: TaskEffectApprovalRequest?
    private(set) var pendingClarification: TaskClarificationRequest?
    private(set) var history: [TaskHistoryRecord] = []
    private(set) var errorMessage: String?
    private(set) var isPreparing = false
    /// Called once per finished task with the reversible steps' rollback tokens (for Undo records).
    var onTaskFinished: ((TaskPlan, [UUID: String]) -> Void)?

    /// Without injected settings (tests, embedded uses) Hira behaves as Ask: every plan is reviewed.
    private var approvalMode: ApprovalMode { settings?.approvalMode ?? .ask }
    private var autoIrreversible: Bool { settings?.approvalMode == .auto && settings?.autoIrreversibleActions == true }

    init(planner: any TaskPlanning, executor: any TaskCapabilityExecuting,
         refiner: (any TaskPlanRefining)? = nil, store: RuntimeStore?, settings: HiraSettings? = nil) {
        self.planner = planner
        self.executor = executor
        self.refiner = refiner
        self.store = store
        self.settings = settings
        history = (try? store?.load(TaskHistoryRecord.self, category: "task-history"))?
            .sorted { $0.startedAt > $1.startedAt } ?? []
        if let interrupted = (try? store?.load(TaskPlan.self, category: "active-task"))?.first,
           !interrupted.status.isTerminal {
            // Record the interruption in History only; a new session's command surface starts idle.
            var plan = interrupted
            plan.status = .interrupted
            plan.finishedAt = Date()
            recordHistory(for: plan, rollback: "Interrupted; UI automation was not resumed.")
            try? store?.remove(key: "active-task")
        }
    }

    var isActive: Bool { activePlan?.status.isTerminal == false }

    /// Settings → Privacy → Clear History. Does not touch files or recovery data.
    func clearHistory() {
        for record in history { try? store?.remove(key: "task-history-\(record.id)") }
        history.removeAll()
    }

    /// Clears a finished task's result or error from the command surface. History is unaffected.
    func dismissResult() {
        guard operation == nil, !isActive else { return }
        activePlan = nil
        errorMessage = nil
    }

    /// Runs an already-typed plan (the simple-action fast path), skipping the planner.
    func start(plan: TaskPlan) {
        begin(source: .plan(plan), goal: plan.userGoal)
    }

    func start(goal: String) {
        begin(source: .goal(goal), goal: goal)
    }

    private enum PlanSource { case goal(String), plan(TaskPlan) }

    private func begin(source: PlanSource, goal: String) {
        guard operation == nil, !isActive else { errorMessage = TaskOrchestratorError.busy.localizedDescription; return }
        let taskID = UUID()
        rootTaskID = taskID
#if DEBUG
        trace.begin(taskID: taskID, prompt: goal)
        trace.append(taskID: taskID, "PLANNER STARTED")
        acceptanceLog.info("Task planning started taskID=\(taskID.uuidString, privacy: .public)")
#endif
        errorMessage = nil
        isPreparing = true
        memory = TaskMemory(rootTaskID: taskID)
        rollbackTokens.removeAll()
        undoOnStop = false
        operation = Task { @MainActor in await self.run(source: source, taskID: taskID) }
    }

    func resolvePlanApproval(id: UUID, approved: Bool) {
        guard pendingApproval?.id == id, let continuation = planContinuation else { return }
#if DEBUG
        if let taskID = rootTaskID {
            trace.append(taskID: taskID, approved ? "PLAN APPROVED · execute(planID: \(pendingApproval!.planID.uuidString))" : "PLAN CANCELLED")
        }
#endif
        pendingApproval = nil
        planContinuation = nil
        continuation.resume(returning: approved)
    }

    func resolveEffectApproval(id: UUID, approved: Bool) {
        guard pendingEffectApproval?.id == id, let continuation = effectContinuation else { return }
#if DEBUG
        if let taskID = rootTaskID {
            trace.append(taskID: taskID, approved ? "HIGH-RISK ACTION APPROVED ONCE" : "HIGH-RISK ACTION STOPPED")
        }
#endif
        pendingEffectApproval = nil
        effectContinuation = nil
        continuation.resume(returning: approved)
    }

    func resolveClarification(id: UUID, selection: String?) {
        guard pendingClarification?.id == id, let continuation = clarificationContinuation else { return }
#if DEBUG
        if let taskID = rootTaskID {
            trace.append(taskID: taskID, selection == nil ? "CLARIFICATION CANCELLED" : "CLARIFICATION RESOLVED")
        }
#endif
        pendingClarification = nil
        clarificationContinuation = nil
        continuation.resume(returning: selection)
    }

    func waitForCurrentTask() async { await operation?.value }

    func stop(undoSafeChanges: Bool = false) {
        guard isPreparing || isActive else { return }
#if DEBUG
        if let taskID = rootTaskID {
            trace.append(taskID: taskID, undoSafeChanges ? "STOP REQUESTED · undo safe changes" : "STOP REQUESTED")
        }
#endif
        undoOnStop = undoSafeChanges
        if let value = pendingApproval { resolvePlanApproval(id: value.id, approved: false) }
        if let value = pendingEffectApproval { resolveEffectApproval(id: value.id, approved: false) }
        if let value = pendingClarification { resolveClarification(id: value.id, selection: nil) }
        operation?.cancel()
        Task { await executor.cancelActiveWork() }
    }

    private func run(source: PlanSource, taskID: UUID) async {
        defer { deadline?.cancel(); deadline = nil; operation = nil; isPreparing = false }
        do {
            var plan: TaskPlan
            do {
                switch source {
                case .goal(let goal):
                    plan = try await PerformanceMonitor.shared.measure(.model, operation: "planner") {
                        try await planner.plan(goal: goal)
                    }
                case .plan(let prebuilt): plan = prebuilt
                }
            } catch {
#if DEBUG
                trace.append(taskID: taskID, "PLANNER FAILED · \(error.localizedDescription)")
#endif
                throw error
            }
            try Task.checkCancellation()
            plan.id = taskID
            if case .goal = source { plan.origin = .planned }
#if DEBUG
            trace.append(taskID: taskID, "PLANNER RESULT · \(plan.steps.count) steps · \(plan.steps.map(\.capabilityIdentifier).joined(separator: ", "))")
#endif
            do {
                plan = try TaskPolicy.validate(plan)
            } catch {
#if DEBUG
                trace.append(taskID: taskID, "PLAN VALIDATION FAILED · \(error.localizedDescription)")
#endif
                throw error
            }
#if DEBUG
            trace.append(taskID: taskID, "PLAN VALIDATION PASSED")
            acceptanceLog.info("Task plan validated steps=\(plan.steps.count, privacy: .public) risk=\(plan.highestRisk.rawValue, privacy: .public)")
#endif
            activePlan = plan
            let needsReview = ApprovalPolicy.requiresPlanReview(plan, mode: approvalMode)
            if needsReview {
                plan.status = .awaitingApproval
                activePlan = plan
            }
            persistActive()
            var approved = true
            if needsReview { approved = await awaitPlanApproval(plan) }
            guard approved else {
#if DEBUG
                acceptanceLog.info("Task plan was not approved")
#endif
                try await finish(.cancelled, message: "Cancelled before execution. Nothing changed.")
                return
            }
            activePlan?.status = .running
            persistActive()
#if DEBUG
            trace.append(taskID: taskID, "ORCHESTRATOR STARTED · planID: \(plan.id.uuidString)")
            trace.append(taskID: taskID, "STATE · running")
#endif
            deadline = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(TaskPolicy.maximumDuration))
                guard !Task.isCancelled, let self, self.isActive else { return }
                self.errorMessage = TaskOrchestratorError.timedOut.localizedDescription
                self.stop()
            }
            try await executeSteps()
            if Task.isCancelled { throw CancellationError() }
            try await finish(.completed, message: "All reviewed task steps completed.")
        } catch is CancellationError {
            if undoOnStop { await rollbackCompleted() }
            try? await finish(activePlan?.completedCount == 0 ? .cancelled : .partiallyCompleted,
                              message: undoOnStop ? "Stopped; safe Hira-owned changes were rolled back where possible." : "Stopped; completed effects remain.")
        } catch {
            errorMessage = error.localizedDescription
#if DEBUG
            trace.append(taskID: taskID, "TASK FAILED · \(error.localizedDescription)")
#endif
            try? await finish((activePlan?.completedCount ?? 0) == 0 ? .failed : .partiallyCompleted,
                              message: error.localizedDescription)
        }
    }

    private func executeSteps() async throws {
        guard var plan = activePlan else { return }
        var index = 0
        while index < plan.steps.count {
            try Task.checkCancellation()
            guard plan.steps[index].dependencies.allSatisfy({ id in
                plan.steps.first(where: { $0.id == id })?.status == .completed
            }) else {
                plan.steps[index].status = .blocked
                plan.steps[index].resultSummary = TaskOrchestratorError.dependencyFailed.localizedDescription
                activePlan = plan
                throw TaskOrchestratorError.dependencyFailed
            }
            if let effect = plan.steps[index].externalEffect,
               ApprovalPolicy.requiresStepApproval(plan.steps[index], mode: approvalMode, autoIrreversible: autoIrreversible) {
                plan.status = .awaitingHighRiskApproval
                plan.steps[index].status = .ready
                activePlan = plan
                persistActive()
#if DEBUG
                if let taskID = rootTaskID { trace.append(taskID: taskID, "STATE · awaiting high-risk approval") }
#endif
                guard await awaitEffectApproval(plan.steps[index], effect: effect) else {
                    plan.steps[index].status = .blocked
                    plan.steps[index].resultSummary = "The user did not allow this external effect."
                    activePlan = plan
                    throw CancellationError()
                }
                plan.status = .running
            }
            var result: TaskStepResult
            while true {
                plan.currentStep = index
                plan.steps[index].status = .running
                activePlan = plan
                persistActive()
                do {
#if DEBUG
                    if let taskID = rootTaskID {
                        trace.append(taskID: taskID, "STEP \(index + 1) START · \(plan.steps[index].capabilityIdentifier) · \(plan.steps[index].arguments.historySummary)")
                    }
                    acceptanceLog.info("Executing step order=\(index, privacy: .public) capability=\(plan.steps[index].capabilityIdentifier, privacy: .public)")
#endif
                    let step = plan.steps[index], memory = memory
                    result = try await PerformanceMonitor.shared.measure(.automation, operation: "tool execution") {
                        try await executor.execute(step: step, memory: memory)
                    }
                    break
                } catch let TaskOrchestratorError.clarification(prompt, options) {
                    plan.status = .awaitingUser
                    plan.steps[index].status = .resolving
                    activePlan = plan
                    persistActive()
#if DEBUG
                    if let taskID = rootTaskID { trace.append(taskID: taskID, "STATE · awaiting user clarification") }
#endif
                    guard let selected = await awaitClarification(prompt: prompt, options: options) else {
                        throw TaskOrchestratorError.rejected
                    }
                    memory.resolvedResources["userSelection"] = String(selected.prefix(500))
                    plan.status = .running
                    plan.steps[index].status = .ready
                    activePlan = plan
                    persistActive()
                } catch {
                    plan.steps[index].status = .failed
                    plan.steps[index].resultSummary = String(error.localizedDescription.prefix(500))
                    for later in plan.steps.indices where later > index && plan.steps[later].dependencies.contains(plan.steps[index].id) {
                        plan.steps[later].status = .blocked
                    }
                    activePlan = plan
                    persistActive()
#if DEBUG
                    if let taskID = rootTaskID {
                        trace.append(taskID: taskID, "STEP \(index + 1) FAILED · domain=\(plan.steps[index].domain.rawValue) capability=\(plan.steps[index].capabilityIdentifier) stepID=\(plan.steps[index].id.uuidString) · \(error.localizedDescription)")
                    }
#endif
                    throw error
                }
            }

            plan.steps[index].status = .completed
            plan.steps[index].resultSummary = String(result.summary.prefix(500))
            memory.merge(result.resolvedResources, summary: result.summary)
            if let token = result.rollbackToken, plan.steps[index].reversible {
                rollbackTokens[plan.steps[index].id] = token
            }
            activePlan = plan
            persistActive()
#if DEBUG
            if let taskID = rootTaskID {
                trace.append(taskID: taskID, "STEP \(index + 1) SUCCEEDED · \(String(result.summary.prefix(300)))")
            }
#endif
            if let refiner, index < plan.steps.count - 1,
               result.resolvedResources["requiresRefinement"] == "true",
               !remainingSteps(in: plan, after: index).contains(where: {
                   $0.arguments.referencesResolvedResource(in: Set(result.resolvedResources.keys).subtracting(["requiresRefinement"]))
               }) {
                let originalCapabilities = Set(plan.estimatedCapabilities)
                let replacement = try await refiner.refine(plan: plan, memory: memory, afterStep: plan.steps[index])
                if !replacement.isEmpty {
                    var candidate = plan
                    candidate.steps = Array(plan.steps.prefix(index + 1)) + replacement
                    candidate.steps = candidate.steps.enumerated().map { offset, value in
                        var copy = value; copy.order = offset; return copy
                    }
                    candidate.revision += 1
                    plan = try TaskPolicy.validate(candidate, allowingCapabilities: originalCapabilities)
                    activePlan = plan
                    persistActive()
                }
            }
            index += 1
        }
    }

    private func awaitPlanApproval(_ plan: TaskPlan) async -> Bool {
        let value = TaskApprovalRequest(id: UUID(), planID: plan.id, title: plan.title,
            goal: plan.userGoal, review: plan.reviewSummary, highestRisk: plan.highestRisk)
#if DEBUG
        trace.append(taskID: plan.id, "PLAN REVIEW PRESENTED · planID: \(plan.id.uuidString)")
        trace.append(taskID: plan.id, "STATE · awaiting approval")
#endif
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                pendingApproval = value; planContinuation = continuation
            }
        } onCancel: { Task { @MainActor in self.resolvePlanApproval(id: value.id, approved: false) } }
    }

    private func awaitEffectApproval(_ step: TaskStep, effect: String) async -> Bool {
        let value = TaskEffectApprovalRequest(id: UUID(), planID: activePlan!.id, stepID: step.id,
            action: step.arguments.historySummary, reason: effect)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                pendingEffectApproval = value; effectContinuation = continuation
            }
        } onCancel: { Task { @MainActor in self.resolveEffectApproval(id: value.id, approved: false) } }
    }

    private func awaitClarification(prompt: String, options: [String]) async -> String? {
        let value = TaskClarificationRequest(id: UUID(), prompt: String(prompt.prefix(500)),
            options: Array(options.prefix(10)).map { String($0.prefix(300)) })
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                pendingClarification = value; clarificationContinuation = continuation
            }
        } onCancel: { Task { @MainActor in self.resolveClarification(id: value.id, selection: nil) } }
    }

    private func rollbackCompleted() async {
        guard var plan = activePlan else { return }
        for index in plan.steps.indices.reversed() where plan.steps[index].status == .completed && plan.steps[index].reversible {
            guard let token = rollbackTokens[plan.steps[index].id] else { continue }
            do {
                try await executor.rollback(step: plan.steps[index], token: token)
                plan.steps[index].status = .rolledBack
            } catch { plan.steps[index].status = .rollbackFailed }
            activePlan = plan
            persistActive()
        }
    }

    private func finish(_ status: TaskPlanStatus, message: String) async throws {
        guard var plan = activePlan else { return }
        plan.status = status
        plan.finishedAt = Date()
        memory.pendingSummary = String(message.prefix(500))
        activePlan = plan
#if DEBUG
        trace.append(taskID: plan.id, "TASK \(status.rawValue.uppercased()) · \(String(message.prefix(300)))")
        acceptanceLog.info("Task finished status=\(status.rawValue, privacy: .public) completed=\(plan.completedCount, privacy: .public) total=\(plan.steps.count, privacy: .public)")
#endif
        recordHistory(for: plan, rollback: status == .partiallyCompleted ? message : nil)
        onTaskFinished?(plan, rollbackTokens)
        do {
            try store?.remove(key: "active-task")
        } catch {
#if DEBUG
            trace.append(taskID: plan.id, "PERSISTENCE CLEANUP FAILED · \(error.localizedDescription)")
#endif
        }
    }

    private func persistActive() {
        guard let activePlan else { return }
        do {
            try store?.save(activePlan, key: "active-task", category: "active-task")
        } catch {
#if DEBUG
            trace.append(taskID: activePlan.id, "PERSISTENCE SNAPSHOT FAILED · \(error.localizedDescription)")
#endif
        }
    }

    private func remainingSteps(in plan: TaskPlan, after index: Int) -> ArraySlice<TaskStep> {
        guard index + 1 < plan.steps.count else { return [] }
        return plan.steps[(index + 1)...]
    }
    private func recordHistory(for plan: TaskPlan, rollback: String?) {
        guard settings?.historyEnabled ?? true else { return }
        let record = TaskHistoryRecord(id: plan.id, title: String(plan.title.prefix(120)),
            originalGoal: TaskHistoryPrivacy.redactedGoal(plan.userGoal), domains: Array(Set(plan.steps.map(\.domain))).sorted { $0.rawValue < $1.rawValue },
            startedAt: plan.createdAt, endedAt: plan.finishedAt ?? Date(), finalStatus: plan.status,
            stepSummaries: (settings?.actionSummariesEnabled ?? true)
                ? plan.steps.compactMap { $0.resultSummary.map { String($0.prefix(500)) } } : [],
            externalEffects: plan.steps.compactMap(\.externalEffect).map { String($0.prefix(200)) },
            rollbackSummary: rollback.map { String($0.prefix(500)) }, origin: plan.origin ?? .planned)
        try? store?.save(record, key: "task-history-\(record.id)", category: "task-history")
        history.removeAll { $0.id == record.id }
        history.insert(record, at: 0)
    }
}
