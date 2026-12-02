import Foundation
import Observation

@MainActor @Observable
final class AgentController {
    let voice = VoiceInput()
    let settings: HiraSettings
    var prompt = ""
    private(set) var response = ""
    private(set) var errorMessage: String?
    private(set) var isChoosingFolder = false
    private(set) var isUndoing = false
    private(set) var modelAvailable = false
    private(set) var modelStatus = "Checking availability…"
    let folders: FolderAccessManager
    let activity: ActivityLogger
    let store: RuntimeStore?
    private(set) var startupError: String?
    let runtime: HiraRuntime
    let photos: PhotosRuntime
    let automation: AutomationRuntime
    let control: ControlRuntime
    let uiAgent: AgentExecutionLoop
    let productivity: ProductivityRuntime
    let taskOrchestrator: TaskOrchestrator
    let conversation: ConversationSession
    let router: InteractionRouter
    let undoService: UndoService
    private let session: AgentSession

    // Assistant-experience state (what the command surface shows).
    /// Conversational answer currently shown (streams in while it is generated).
    private(set) var reply = ""
    /// Minimal live status: "Thinking…", "Opening…", "Moving…". Nil when nothing is pending.
    private(set) var statusText: String?
    /// The request the current result answers, shown faintly above it.
    private(set) var transcriptStart = 0
    private(set) var lastQuery = ""
    private(set) var clarification: AssistantClarification?
    /// One-line outcome of a Hira-owned command, e.g. "Undid: Moved 12 items to Screenshots".
    private(set) var notice: String?
    private(set) var isThinking = false
    /// Task whose result is shown; used to offer Undo right under it.
    private(set) var lastTaskID: UUID?
    /// What the shown result is. Drives completion behaviour, History, Undo, and follow-up context.
    private(set) var interactionKind: InteractionKind = .none
    /// Concise completion state kept in the capsule after Settings → After Completing a Task → Collapse.
    private(set) var collapsedResult: CollapsedResult?
    /// A mandatory field Hira asked for; the next input fills it (unless it is clearly a new request).
    private(set) var awaitingInput: PendingInput?
    /// One-shot collapse/hide transition. Tests shorten it; it never repeats.
    var completionDelay: Duration = CompletionPolicy.transitionDelay
    private(set) var expiringChat = false
    private var interaction: Task<Void, Never>?
    private var completionTransition: Task<Void, Never>?
    private var interactionStart: ContinuousClock.Instant?
    private var sawFirstText = false

    enum InteractionKind: Equatable { case none, conversation, simpleAction, plannedTask, hiraCommand }

    struct PendingInput: Equatable {
        let action: RoutedAction
        let slot: RoutedAction.Slot
    }

    /// Wired by the app model: Hira-owned windows and the command surface.
    var onOpenSettings: () -> Void = {}
    var onOpenHistory: () -> Void = {}
    var onDismiss: () -> Void = {}

    init(settings: HiraSettings = .shared, routingModel: (any RoutingModel)? = nil,
         initialRestrictedPermissions: [RuntimePermission] = []) {
        self.settings = settings
        var opened: RuntimeStore?
        do {
            let testing = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
                || ProcessInfo.processInfo.environment["XCTestBundlePath"] != nil
            opened = try RuntimeStore(inMemory: testing)
        }
        catch { startupError = "Could not open persistent history. Changes are disabled. \(error.localizedDescription)" }
        store = opened
        folders = FolderAccessManager(store: opened, settings: settings, initialRestrictedPermissions: initialRestrictedPermissions)
        activity = ActivityLogger(store: opened)
        runtime = HiraRuntime(folders: folders, logger: activity, store: opened,
                              recoveryRetentionDays: settings.undoRecoveryRetention.rawValue)
        photos = PhotosRuntime(store: opened, logger: activity)
        automation = AutomationRuntime(store: opened, logger: activity)
        control = ControlRuntime(logger: activity)
        uiAgent = AgentExecutionLoop(control: control, decisions: FoundationUIAgentDecisionProvider(),
                                     logger: activity, store: opened, settings: settings)
        productivity = ProductivityRuntime(folders: folders, files: runtime.transactions, store: opened, logger: activity,
                                           automation: automation, control: control)
        let planner = FoundationTaskPlanner()
        let taskComposition = TaskOrchestrationComposition(files: runtime, photos: photos,
            productivity: productivity, automation: automation, uiAgent: uiAgent,
            planner: planner, refiner: planner, store: opened, settings: settings)
        taskOrchestrator = taskComposition.orchestrator
        conversation = ConversationSession(store: opened, settings: settings)
        router = InteractionRouter(model: routingModel ?? FoundationRoutingModel(), alternative: routingModel == nil ? AlternativeModel(settings: settings) : nil)
        undoService = UndoService(store: opened, executor: taskComposition.executor)
        undoService.expire(fileTransactionIDs: Set(runtime.transactions.transactions
            .filter { $0.status == .expired }.map(\.id)))
        session = AgentSession(runtime: runtime, photos: photos, productivity: productivity, automation: automation,
                               control: control, uiAgent: uiAgent)
        taskOrchestrator.onTaskFinished = { [weak self] plan, tokens in self?.taskFinished(plan, tokens: tokens) }
        refreshAvailability()
    }

    var recoveryStore: RecoveryStore { runtime.transactions.recoveryStore }

    func cleanExpiredRecovery() {
        recoveryStore.retentionDays = settings.undoRecoveryRetention.rawValue
        _ = runtime.transactions.cleanExpiredRecovery()
        undoService.expire(fileTransactionIDs: recoveryStore.lastAudit.expiredTransactions)
        undoService.expire(before: Calendar.current.date(byAdding: .day,
            value: -settings.undoRecoveryRetention.rawValue, to: Date()) ?? .distantPast)
    }

    func clearAllUndoRecovery() {
        undoService.expire(fileTransactionIDs: runtime.transactions.clearAllUndoRecovery())
    }

    var persistenceIssue: String? { startupError ?? store?.errorMessage }

    /// Conversational text currently shown to the user.
    var visibleReply: String { reply }

    func restoreFolder() async {
        isChoosingFolder = true
        defer { isChoosingFolder = false }
        await folders.restore()
    }

    var isRunning: Bool { isThinking || taskOrchestrator.isPreparing || taskOrchestrator.isActive || undoService.isUndoing }
    var isBusy: Bool { expiringChat || isRunning || isUndoing || runtime.isProposing || runtime.transactions.isBusy || runtime.plans.isBusy || photos.isBusy || productivity.isBusy || productivity.pendingPlan != nil || control.pendingInspection != nil || uiAgent.isActive }

    func canUndo(_ transaction: FileTransaction) -> Bool {
        persistenceIssue == nil && transaction.canUndo && !isBusy && !isChoosingFolder
            && transaction.prepared.permission.id == (try? folders.permission().id)
    }

    func canUndo(_ group: TransactionGroup) -> Bool {
        persistenceIssue == nil && group.canUndo && !isBusy && !isChoosingFolder
            && group.permission.id == (try? folders.permission().id)
    }

    func undo(_ group: TransactionGroup) async {
        guard canUndo(group) else { return }
        isUndoing = true
        errorMessage = nil
        defer { isUndoing = false }
        do {
            let result = try await runtime.undoPlan(id: group.id)
            if result.status == .partiallyRolledBack { errorMessage = "Undo Plan stopped at an unsafe step. Open History to inspect the rollback results." }
        } catch { errorMessage = error.localizedDescription }
    }

    func undo(_ transaction: FileTransaction) async {
        guard canUndo(transaction) else { return }
        isUndoing = true
        errorMessage = nil
        defer { isUndoing = false }
        do { try await runtime.undo(transactionID: transaction.id) }
        catch { errorMessage = error.localizedDescription }
    }

    func undo(_ group: ProductivityHistoryGroup) async {
        guard group.canUndo, !isBusy else { return }
        isUndoing = true
        errorMessage = nil
        defer { isUndoing = false }
        do { try await productivity.undo(groupID: group.id) }
        catch { errorMessage = error.localizedDescription }
    }

    var canRun: Bool {
        persistenceIssue == nil && !isBusy && !isChoosingFolder
            && !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var isPhotoPrompt: Bool {
        let lower = prompt.lowercased()
        return ["photo", "photos", "picture", "pictures", "image library"].contains { lower.contains($0) }
    }


    private var isProductivityPrompt: Bool {
        let lower = prompt.lowercased()
        return ["calendar", "event", "meeting", "appointment", "schedule", "remind", "reminder", "tomorrow", "this week"].contains { lower.contains($0) }
    }

    private var isAutomationPrompt: Bool {
        let lower = prompt.lowercased()
        return ["app", "application", "launch", "open", "switch to", "bring", "browser", "website", "url", "http", "shortcut", "click", "press", "button", "control", "text field", "type", "ui", "textedit", "find interface", "navigate", "settings", "write", "save"].contains { lower.contains($0) }
    }

    func refreshAvailability() {
        let provider = settings.chatProvider
        if provider == .local {
            modelAvailable = LocalModelLibrary.shared.installed.contains(settings.localModel)
            modelStatus = modelAvailable ? settings.localModel.displayName : "Download a model in Conversation settings"
            return
        }
        if provider != .apple {
            modelAvailable = provider.executable != nil
            modelStatus = modelAvailable ? provider.rawValue : "Install and sign in to " + provider.rawValue
            return
        }
        let state = session.availability()
        modelAvailable = state.isAvailable
        modelStatus = state.message
    }

    func chooseFolder() async {
        guard !isBusy, !isChoosingFolder else { return }
        isChoosingFolder = true
        defer { isChoosingFolder = false }
        await folders.chooseFolder()
        response = ""
        errorMessage = nil
    }

    func revokeFolder() {
        guard !isBusy, !isChoosingFolder else { return }
        folders.revoke()
        response = ""
        errorMessage = nil
    }

    func expireChat() {
        guard !expiringChat else { return }
        prompt = ""
        cancelCompletionTransition()
        conversation.reset(keepingContext: true)
        transcriptStart = 0
        guard isRunning else { dismissResult(); return }
        expiringChat = true
        interaction?.cancel()
        runtime.cancelPendingAction()
        taskOrchestrator.stop()
        let oldInteraction = interaction
        Task { @MainActor in
            await oldInteraction?.value
            await taskOrchestrator.waitForCurrentTask()
            conversation.reset(keepingContext: true)
            isThinking = false
            dismissResult()
            expiringChat = false
        }
    }

    func dismissResult() {
        guard !isRunning else { return }
        cancelCompletionTransition()
        errorMessage = nil
        response = ""
        reply = ""
        statusText = nil
        notice = nil
        clarification = nil
        awaitingInput = nil
        collapsedResult = nil
        lastQuery = ""
        lastTaskID = nil
        interactionKind = .none
        taskOrchestrator.dismissResult()
    }

    /// Called when the command surface appears: loads model resources ahead of the first request.
    /// This never runs inference; nothing happens while Hira sits idle.
    func prepareForInput() {
        refreshAvailability()
        if modelAvailable { router.model.prepare() }
    }

    /// Submits the field. Returns immediately; the interaction runs off the input path so the field
    /// never looks frozen, and streamed answers appear as they are generated.
    func run() async {
        refreshAvailability()
        guard canRun else { return }
        let request = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard request.count <= ModelContextLimits.promptCharacters else {
            errorMessage = "Please keep your request under \(ModelContextLimits.promptCharacters.formatted()) characters."
            return
        }
        prompt = ""
        let pending = awaitingInput
        beginInteraction(query: request)
        // Immediate feedback the moment Return is pressed; the work itself runs off the input path.
        isThinking = true
        if DeterministicCommands.match(request) == nil { statusText = "Thinking…" }
        interaction = Task { @MainActor [weak self] in await self?.process(request, pending: pending) }
    }

    /// Picks one clarification option: fills the pending action, confirms an Undo, or treats the
    /// option as the next input.
    func choose(option: String) {
        guard let current = clarification, !isRunning else { return }
        clarification = nil
        switch current.resume {
        case .fill(let action, let slot):
            beginInteraction(query: option)
            conversation.recordUser(option)
            interaction = Task { @MainActor [weak self] in
                await self?.perform(action.filling(slot, with: option), status: InteractionRouter.defaultStatus(for: action.kind),
                                    input: current.question)
            }
        case .undo(let id):
            if option == "Undo" { undo(transactionID: id) } else { notice = "Okay, I left everything where it is." }
        case .newInput:
            prompt = option
            Task { await run() }
        }
    }

    /// Cmd+Z (when the field has nothing to undo), the Undo button, and "undo that".
    func undoLastAction() {
        guard !isRunning else { return }
        beginInteraction(query: "Undo")
        interaction = Task { @MainActor [weak self] in await self?.execute(.undoLast) }
    }

    func undo(transactionID: UUID) {
        guard !isRunning else { return }
        beginInteraction(query: lastQuery.isEmpty ? "Undo" : lastQuery)
        isThinking = true
        statusText = "Undoing…"
        interaction = Task { @MainActor [weak self] in
            guard let self else { return }
            let outcome = await undoService.undo(id: transactionID)
            finishUndo(outcome)
        }
    }

    /// True while Hira is waiting on the user; completion never collapses or hides then.
    var needsUserAttention: Bool {
        isRunning || clarification != nil || awaitingInput != nil || runtime.pendingAction != nil
            || taskOrchestrator.pendingApproval != nil || taskOrchestrator.pendingEffectApproval != nil
            || taskOrchestrator.pendingClarification != nil
    }

    // MARK: Interaction pipeline

    private func beginInteraction(query: String) {
        cancelCompletionTransition()
        errorMessage = nil
        response = ""
        reply = ""
        notice = nil
        clarification = nil
        awaitingInput = nil
        collapsedResult = nil
        lastTaskID = nil
        interactionKind = .none
        lastQuery = String(query.prefix(300))
        transcriptStart = conversation.transcript.count
        interactionStart = .now
        sawFirstText = false
        taskOrchestrator.dismissResult()
    }

    /// What routing may use without the model: current referents and the cached app index.
    private var routingEnvironment: QuickIntentDetector.Environment {
        QuickIntentDetector.Environment(
            referents: settings.conversationContextEnabled ? conversation.referents : ConversationReferents(),
            isApplication: { [automation] in automation.knowsApplication(named: $0) },
            frontmostName: { [automation] in automation.currentFrontmostApplication()?.displayName })
    }

    private func process(_ request: String, pending: PendingInput?) async {
        let context = conversation.promptContext()
        let answerContext = conversation.answerContext(for: request)
        conversation.recordUser(request)
        defer {
            if let errorMessage { conversation.recordAssistant(errorMessage) }
            else if let notice { conversation.recordAssistant(notice) }
        }
        if let answer = conversation.nameAnswer(to: request) {
            reply = answer
            conversation.recordAssistant(answer)
            interactionKind = .conversation
            isThinking = false
            statusText = nil
            return
        }
        if let command = DeterministicCommands.match(request) {
            defer { isThinking = false; statusText = nil }
            await execute(command)
            return
        }
        // The answer to a question Hira just asked ("Where should I move it?" → "University").
        if let pending, !Self.looksLikeNewRequest(request, environment: routingEnvironment) {
            await perform(Self.answering(pending, with: request), status: InteractionRouter.defaultStatus(for: pending.action.kind),
                          input: request)
            return
        }
        defer { if taskOrchestrator.isPreparing == false && !taskOrchestrator.isActive { statusText = nil }; isThinking = false }
        do {
            // Obvious actions and Hira commands resolve without any model call.
            if let quick = router.quickRoute(request, environment: routingEnvironment) {
                try await handle(quick, input: request)
                return
            }
            guard modelAvailable else {
                statusText = nil
                errorMessage = modelStatus
                return
            }
            isThinking = true
            statusText = "Thinking…"
            let intent = try await router.route(request, context: context, answerContext: answerContext, environment: routingEnvironment) { [weak self] partial in
                guard let self, self.isThinking else { return }
                if !self.sawFirstText {
                    self.sawFirstText = true
                    PerformanceMonitor.shared.event(.model, "first_generated_text", since: self.interactionStart)
                }
                self.reply = partial
                self.statusText = nil
            }
            try Task.checkCancellation()
            try await handle(intent, input: request)
        } catch is CancellationError {
            statusText = nil
        } catch {
            errorMessage = error.localizedDescription
            conversation.noteTask(title: request, result: nil, error: error.localizedDescription)
        }
    }

    /// A reply to Hira's question, or a fresh request? Commands, obvious actions, questions, and
    /// long sentences are new requests; anything else answers the question.
    static func looksLikeNewRequest(_ input: String, environment: QuickIntentDetector.Environment) -> Bool {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if DeterministicCommands.match(trimmed) != nil || trimmed.hasSuffix("?") { return true }
        if trimmed.split(separator: " ").count > 12 { return true }
        return QuickIntentDetector.detect(trimmed, environment: environment)?.confidence == .high
    }

    /// Fills the pending slot. A reminder answer like "call Sam at 5" also yields its time.
    static func answering(_ pending: PendingInput, with answer: String) -> RoutedAction {
        var action = pending.action.filling(pending.slot, with: answer)
        if pending.slot == .title, let parsed = QuickIntentDetector.detect("remind me to " + answer)?.action,
           parsed.kind == .createReminder {
            action.title = parsed.title ?? action.title
            if action.dueISO8601 == nil { action.dueISO8601 = parsed.dueISO8601 }
        }
        return action
    }

    private func handle(_ intent: InteractionIntent, input: String) async throws {
        switch intent {
        case .hiraCommand(let command):
            await execute(command)
        case .conversation(let text):
            interactionKind = .conversation
            reply = text
            statusText = nil
            conversation.recordAssistant(text)
            PerformanceMonitor.shared.event(.model, "conversation_complete", since: interactionStart)
        case .clarification(let question, let options):
            interactionKind = .conversation
            reply = ""
            clarification = AssistantClarification(question: question, options: options, resume: .newInput)
            conversation.recordAssistant(question)
        case .choose(let question, let options, let pending, let slot):
            interactionKind = .simpleAction
            reply = ""
            statusText = nil
            clarification = AssistantClarification(question: question, options: options, resume: .fill(pending, slot))
            conversation.recordAssistant(question)
        case .task(let goal):
            interactionKind = .plannedTask
            reply = ""
            statusText = "Planning…"
            runtime.beginRequest()
            productivity.beginRequest()
            taskOrchestrator.start(goal: goal)
        case .simpleAction(let action, let status):
            await perform(action, status: status, input: input)
        }
    }

    private func perform(_ action: RoutedAction, status: String, input: String) async {
        isThinking = true
        statusText = status
        reply = ""
        interactionKind = .simpleAction
        defer { isThinking = false }
        do {
            var builder = SimpleActionBuilder(files: runtime, referents: routingEnvironment.referents)
            builder.isApplication = { [automation] in automation.knowsApplication(named: $0) }
            let prepared = try await PerformanceMonitor.shared.measure(.runtime, operation: "simple action resolve") {
                try await builder.build(action, input: input)
            }
            try Task.checkCancellation()
            switch prepared {
            case .plan(let plan):
                runtime.beginRequest()
                productivity.beginRequest()
                taskOrchestrator.start(plan: plan)
            case .clarification(let question, let options, let pending, let slot):
                statusText = nil
                clarification = AssistantClarification(question: question, options: options, resume: .fill(pending, slot))
                conversation.recordAssistant(question)
            case .needsInput(let question, let pending, let slot):
                statusText = nil
                awaitingInput = PendingInput(action: pending, slot: slot)
                clarification = AssistantClarification(question: question, options: [], resume: .fill(pending, slot))
                conversation.recordAssistant(question)
            case .reply(let text):
                statusText = nil
                interactionKind = .conversation
                reply = text
                conversation.recordAssistant(text)
            case .readThenAnswer(let path, let followUp):
                statusText = "Reading…"
                interactionKind = .conversation
                let text = try await runtime.readTextForConversation(path)
                conversation.noteFiles([path])
                let answer = try await PerformanceMonitor.shared.measure(.model, operation: "conversation answer") {
                    try await router.model.answer(question: input, document: text,
                                                  context: conversation.promptContext()) { [weak self] partial in
                        self?.statusText = nil
                        self?.reply = partial
                    }
                }
                try Task.checkCancellation()
                reply = answer
                conversation.recordAssistant(answer)
                if let followUp {
                    interactionKind = .simpleAction
                    statusText = "Moving…"
                    runtime.beginRequest()
                    taskOrchestrator.start(plan: followUp)
                }
            }
        } catch {
            statusText = nil
            errorMessage = error.localizedDescription
            conversation.noteTask(title: input, result: nil, error: error.localizedDescription)
        }
    }

    private func execute(_ command: HiraCommand) async {
        interactionKind = .hiraCommand
        switch command {
        case .newChat:
            conversation.reset()
            isThinking = false
            dismissResult()
        case .quitApp(let target):
            let name = ["it", "that app", "the app"].contains(target)
                ? (settings.conversationContextEnabled ? conversation.referents.lastApplication : nil) : target
            if let name {
                reply = await ApplicationService.quitRunningApp(named: name)
            } else { reply = "Which running app should I quit? Say “quit” followed by its name." }
            conversation.recordAssistant(reply)
        case .leaveAlone:
            reply = "Okay. I left it alone."
            conversation.recordAssistant(reply)
        case .showMemories:
            reply = conversation.memories.isEmpty ? "You have no saved memories." : conversation.memories.joined(separator: "\n")
            conversation.recordAssistant(reply)
        case .remember(let fact):
            do {
                if fact.count > 500 || conversation.memories.count >= 100 {
                    reply = "Saved memory holds 100 facts of up to 500 characters each."
                } else {
                    if !conversation.memories.contains(fact) { try conversation.replaceMemories(conversation.memories + [fact]) }
                    reply = "Remembered: " + fact
                }
            } catch { reply = error.localizedDescription }
            conversation.recordAssistant(reply)
        case .clearMemories:
            do { try conversation.replaceMemories([]); reply = "Cleared saved memories." }
            catch { reply = error.localizedDescription }
            conversation.recordAssistant(reply)
        case .undoLast:
            isThinking = true
            statusText = "Undoing…"
            let outcome = await undoService.undoLast()
            finishUndo(outcome)
        case .putBack:
            isThinking = false
            statusText = nil
            switch undoService.putBackCandidate() {
            case .undo(let transaction):
                undo(transactionID: transaction.id)
            case .confirm(let transaction):
                // "Put them back" could also be an ordinary move request: confirm instead of guessing.
                clarification = AssistantClarification(question: "Undo “\(transaction.summary)”?", options: ["Undo", "Cancel"],
                                                       resume: .undo(transaction.id))
            case .nothing:
                notice = "There’s nothing of Hira’s to put back."
            }
        case .listRunningApps:
            _ = automation.refreshRunningApplications()
            let names = automation.runningApplications.map { app in
                "• " + app.displayName + (app.isFrontmost ? " (active)" : "")
            }
            reply = names.isEmpty ? "No regular apps are running." : names.joined(separator: "\n")
            conversation.recordAssistant(reply)
        case .openSettings:
            onOpenSettings()
        case .openHistory:
            onOpenHistory()
        case .stop:
            if taskOrchestrator.isActive || taskOrchestrator.isPreparing {
                taskOrchestrator.stop()
                notice = "Stopped."
            } else {
                notice = "Nothing is running."
            }
        case .dismiss:
            onDismiss()
        }
    }

    private func finishUndo(_ outcome: UndoOutcome) {
        isThinking = false
        statusText = nil
        interactionKind = .hiraCommand
        if outcome.succeeded { notice = outcome.message } else { errorMessage = outcome.message }
        conversation.noteTask(title: "Undo", result: outcome.succeeded ? outcome.message : nil,
                              error: outcome.succeeded ? nil : outcome.message)
        scheduleCompletion(outcome.succeeded ? .completed : .failed, summary: outcome.message, undoID: nil)
    }

    // MARK: Completion behaviour

    /// Applies Settings → After Completing a Task once an interaction ends. Collapse and Hide use a
    /// single cancellable one-shot delay (structured concurrency, no timer), so there is no idle work.
    private func scheduleCompletion(_ outcome: CompletionOutcome, summary: String, undoID: UUID?) {
        cancelCompletionTransition()
        guard !expiringChat else { return }
        let presentation = CompletionPolicy.presentation(for: outcome, behaviour: settings.completionBehaviour)
        guard presentation != .stayOpen else { return }
        let delay = completionDelay
        completionTransition = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, !self.needsUserAttention else { return }
            self.completionTransition = nil
            if presentation == .hide, self.prompt.isEmpty {
                self.onDismiss()
            } else {
                self.collapse(summary: summary, undoID: undoID)
            }
        }
    }

    private func cancelCompletionTransition() {
        completionTransition?.cancel()
        completionTransition = nil
    }

    /// Back to the capsule with a concise completion state; the full result stays in History.
    private func collapse(summary: String, undoID: UUID?) {
        let undoable = undoID.flatMap { undoService.transaction(id: $0) }?.canUndo == true ? undoID : nil
        collapsedResult = CollapsedResult(text: summary, undoTransactionID: undoable)
        reply = ""
        notice = nil
        errorMessage = nil
        lastQuery = ""
        lastTaskID = nil
        taskOrchestrator.dismissResult()
    }

    /// A task finished: record its Undo data and update what "it", "them", and "that" refer to.
    private func taskFinished(_ plan: TaskPlan, tokens: [UUID: String]) {
        statusText = nil
        undoService.record(plan: plan, tokens: tokens)
        lastTaskID = plan.id
        let memory = taskOrchestrator.memory.resolvedResources
        var files: [String] = []
        for step in plan.steps where step.status == .completed {
            switch step.arguments {
            case .openResource(let path, let app):
                if !path.contains("{{") { files.append(path) }
                if let app { conversation.noteApplication(app) }
            case .application(let name, _): conversation.noteApplication(name)
            case .fileMutation(let mutation): files.append(mutation.destination)
            default: break
            }
        }
        let moved = memory.filter { $0.key.hasPrefix("movedItem") }.sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }.map(\.value)
        let found = (1...5).compactMap { memory["file\($0)"] }
        if !moved.isEmpty { files = moved } else if files.isEmpty, !found.isEmpty { files = found }
        if let latest = memory["latestFile"], files.isEmpty { files = [latest] }
        conversation.noteFiles(files)
        if let created = memory.first(where: { $0.key.hasPrefix(CreatedResourceBinding.keyPrefix) })?.value {
            conversation.noteCreated(created)
        }
        let summary = Self.resultSummary(for: plan, memory: memory)
        conversation.noteTask(title: plan.title, result: summary, error: taskOrchestrator.errorMessage)
        conversation.recordAssistant(summary)
        let isSearchAnswer = plan.steps.count == 1 && plan.steps[0].capabilityIdentifier == CapabilityRegistry.search.id
        if isSearchAnswer, plan.status == .completed { reply = summary }
        let outcome: CompletionOutcome = switch plan.status {
        case .completed: isSearchAnswer ? .conversation : .completed
        case .cancelled, .interrupted: .cancelled
        case .awaitingApproval, .awaitingHighRiskApproval, .awaitingUser: .awaitingUser
        default: .failed
        }
        scheduleCompletion(outcome, summary: summary.trimmingCharacters(in: CharacterSet(charactersIn: ".")),
                           undoID: plan.id)
    }

    /// What Hira says after a task: search results by name, otherwise the last step's outcome.
    static func resultSummary(for plan: TaskPlan, memory: [String: String]) -> String {
        if plan.steps.count == 1, plan.steps[0].capabilityIdentifier == CapabilityRegistry.search.id {
            let names = (1...3).compactMap { memory["file\($0)"] }.map { ($0 as NSString).lastPathComponent }
            switch names.count {
            case 0: return "I didn’t find any matching files."
            case 1: return "I found \(names[0])."
            default: return "I found \(names.joined(separator: ", "))."
            }
        }
        return plan.steps.last(where: { $0.status == .completed })?.resultSummary ?? plan.title
    }
}

/// A question Hira asked, and what answering it resumes.
struct AssistantClarification: Equatable {
    enum Resume: Equatable {
        /// The option (or typed answer) is simply the next input.
        case newInput
        /// The option fills `slot` of the pending action, which then runs.
        case fill(RoutedAction, RoutedAction.Slot)
        /// "Undo" confirms reversing this change.
        case undo(UUID)
    }
    let question: String
    let options: [String]
    let resume: Resume
}
