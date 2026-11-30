import CryptoKit
import Foundation
import Observation

@MainActor
protocol UIControlBridging: AnyObject {
    var visualControlReady: Bool { get }
    func observe(application: ApplicationItem, sessionID: UUID) async throws -> UIObservation
    func action(handle: String, kind: UIControlActionDescriptor.Kind, text: String?) throws -> UIControlActionDescriptor
    func perform(_ action: UIControlActionDescriptor) async throws
    func captureVisual(application: ApplicationItem, sessionID: UUID,
                       axObservationID: UUID) async throws -> VisualObservation
    func registerVisualTarget(_ proposal: VisualTargetProposal,
                              observation: VisualObservation) throws -> VisualTarget
    func performVisualClick(targetID: UUID) async throws
    func discardVisual(_ observation: VisualObservation) async
    func endSession(id: UUID) async
}

extension UIControlBridging {
    var visualControlReady: Bool { false }
    func captureVisual(application: ApplicationItem, sessionID: UUID,
                       axObservationID: UUID) async throws -> VisualObservation {
        throw ControlRuntimeError.visualPermissionRequired
    }
    func registerVisualTarget(_ proposal: VisualTargetProposal,
                              observation: VisualObservation) throws -> VisualTarget {
        throw ControlRuntimeError.staleVisualObservation
    }
    func performVisualClick(targetID: UUID) async throws { throw ControlRuntimeError.unsupported }
    func discardVisual(_ observation: VisualObservation) async {}
}

extension ControlRuntime: UIControlBridging {}

enum UIActionRisk: Sendable, Equatable {
    case ordinary
    case confirmation(String)
    case blocked(String)
}

enum UIActionPolicy {
    private static let externalEffectTerms = [
        "delete", "remove", "erase", "send", "submit", "purchase", "buy", "pay", "transfer",
        "confirm purchase", "post", "publish", "share", "install", "uninstall", "reset",
        "sign out", "log out", "allow", "grant", "authorize"
    ]
    private static let securityTerms = [
        "accessibility", "privacy & security", "privacy and security", "touch id", "password",
        "keychain", "authentication", "administrator", "security & privacy"
    ]
    private static let ordinaryPressRoles = Set([
        "AXButton", "AXMenuItem", "AXRadioButton", "AXCheckBox", "AXLink", "AXTabGroup", "AXPopUpButton"
    ])

    static func classify(_ action: UIControlActionDescriptor) -> UIActionRisk {
        let semantic = "\(action.controlTitle) \(action.role) \(action.bundleIdentifier)".lowercased()
        let systemSecurityProcess = ["com.apple.securityagent", "com.apple.coreauth", "authorizationhost"]
            .contains(where: semantic.contains)
        let systemSettingsSecurity = ["com.apple.systempreferences", "com.apple.systemsettings"]
            .contains(where: semantic.contains) && securityTerms.contains(where: semantic.contains)
        if systemSecurityProcess || systemSettingsSecurity {
            return .blocked("Hira cannot control macOS permission, authentication, Touch ID, Keychain, or authorization UI.")
        }
        if action.kind == .setText {
            if semantic.contains("secure") || semantic.contains("password") {
                return .blocked("Hira cannot enter credentials or write to secure fields.")
            }
            return ["AXTextField", "AXTextArea", "AXComboBox"].contains(action.role)
                ? .ordinary : .confirmation("The target is not a clearly identified normal text field.")
        }
        if action.kind == .focus { return .ordinary }
        if externalEffectTerms.contains(where: semantic.contains) {
            return .confirmation("This control may cause a destructive or external effect.")
        }
        if ordinaryPressRoles.contains(action.role), !action.controlTitle.trimmingCharacters(in: .whitespaces).isEmpty {
            return .ordinary
        }
        return .confirmation("The effect of this control cannot be classified confidently.")
    }
}

enum VisualActionPolicy {
    static func classify(_ target: VisualTarget, applicationName: String) -> UIActionRisk {
        let semantic = "\(target.description) \(target.associatedText ?? "") \(applicationName) \(target.bundleIdentifier)".lowercased()
        let security = ["accessibility", "screen recording", "privacy & security", "privacy and security",
                        "password", "touch id", "keychain", "authentication", "administrator",
                        "securityagent", "coreauth", "authorizationhost"]
        if security.contains(where: semantic.contains) {
            return .blocked("Visual Control cannot interact with permission, credential, or system authentication UI.")
        }
        let highRisk = ["delete", "remove", "erase", "send", "submit", "post", "publish", "buy",
                        "purchase", "pay", "transfer", "install", "allow", "grant", "authorize",
                        "account", "security"]
        if target.confidence < 0.75 {
            return .confirmation("The visual-only target could not be classified with high confidence.")
        }
        if highRisk.contains(where: semantic.contains) {
            return .confirmation("This visual-only control may cause a sensitive or external effect.")
        }
        return .ordinary
    }
}

@MainActor @Observable
final class AgentExecutionLoop {
    private let control: any UIControlBridging
    private let decisions: any UIAgentDecisionProviding
    private let visualDecisions: any MultimodalDecisionProviding
    private let logger: ActivityLogger
    private let store: RuntimeStore?
    private let monitor: PerformanceMonitor
    private let defaultMaximumSteps: Int
    /// Read per task, so Settings → Actions changes apply to the next task without a relaunch.
    private var maximumSteps: Int { max(1, settings?.maximumTaskSteps ?? defaultMaximumSteps) }
    private let settings: HiraSettings?
    private let timeout: TimeInterval
    private var taskApprovalContinuation: CheckedContinuation<Bool, Never>?
    private var stepApprovalContinuation: CheckedContinuation<Bool, Never>?
    private var operation: Task<UITaskResult, Never>?
    private var deadline: Task<Void, Never>?
    private var requestedTerminal: (ControlTaskStatus, String)?
    private var hadExternalEffectRisk = false
    private var didEnterText = false
    private var taskScopePreapproved = false
    private var externalEffectPreapproved = false

    private(set) var session: ControlTaskSession?
    private(set) var pendingTaskApproval: ControlTaskApproval?
    private(set) var pendingActionApproval: UIActionApproval?
    private(set) var result: UITaskResult?
    private(set) var currentActivity = ""

    init(control: any UIControlBridging, decisions: any UIAgentDecisionProviding,
         visualDecisions: any MultimodalDecisionProviding = FoundationVisualDecisionProvider(),
         logger: ActivityLogger, store: RuntimeStore?, maximumSteps: Int = UIAgentLimits.maximumSteps,
         timeout: TimeInterval = UIAgentLimits.sessionTimeout, monitor: PerformanceMonitor = .shared,
         settings: HiraSettings? = nil) {
        self.control = control
        self.decisions = decisions
        self.visualDecisions = visualDecisions
        self.logger = logger
        self.store = store
        self.defaultMaximumSteps = max(1, maximumSteps)
        self.settings = settings
        self.timeout = max(0.01, timeout)
        self.monitor = monitor
    }

    var isActive: Bool { session?.status.isTerminal == false }

    func start(request: String, target: ApplicationItem, taskScopeApproved: Bool = false,
               externalEffectApproved: Bool = false) async -> UITaskResult {
        if settings?.semanticControlEnabled == false {
            return UITaskResult(status: .blocked, actionCount: 0, targetApplication: target.displayName,
                summary: "Semantic app control is disabled in Hira Settings.", hadExternalEffectRisk: false)
        }
        guard operation == nil, !isActive else {
            return UITaskResult(status: .failed, actionCount: session?.currentStep ?? 0,
                targetApplication: target.displayName, summary: "Another UI task is already active.",
                hadExternalEffectRisk: false)
        }
        let taskID = UUID()
        session = ControlTaskSession(id: taskID, userRequest: String(request.prefix(ModelContextLimits.promptCharacters)),
            targetApplication: target, startTime: Date(), currentStep: 0, maximumSteps: maximumSteps,
            status: .preparing, latestObservationID: nil, allowedControlScope: [.press, .setText, .focus],
            allowsVisualFallback: settings?.visualFallbackEnabled ?? true,
            isCancelled: false, trace: [])
        result = nil
        requestedTerminal = nil
        hadExternalEffectRisk = false
        didEnterText = false
        taskScopePreapproved = taskScopeApproved
        externalEffectPreapproved = externalEffectApproved
        let worker = Task { @MainActor [weak self] in
            guard let self else {
                return UITaskResult(status: .failed, actionCount: 0, targetApplication: target.displayName,
                    summary: "The UI task runtime became unavailable.", hadExternalEffectRisk: false)
            }
            return await self.monitor.measure(.control, operation: "ui_task") {
                await self.runApprovedTask()
            }
        }
        operation = worker
        resetProgressDeadline()
        let value = await worker.value
        deadline?.cancel()
        deadline = nil
        operation = nil
        result = value
        return value
    }

    private func resetProgressDeadline() {
        deadline?.cancel()
        deadline = Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: .seconds(self.timeout))
            guard !Task.isCancelled else { return }
            self.cancel(status: .failed, summary: "Hira stopped because the UI task reached its deadline without verified progress.")
        }
    }

    func resolveTaskApproval(id: UUID, approved: Bool) {
        guard pendingTaskApproval?.id == id, let continuation = taskApprovalContinuation else { return }
        pendingTaskApproval = nil
        taskApprovalContinuation = nil
        continuation.resume(returning: approved)
    }

    func resolveActionApproval(id: UUID, approved: Bool) {
        guard pendingActionApproval?.id == id, let continuation = stepApprovalContinuation else { return }
        pendingActionApproval = nil
        stepApprovalContinuation = nil
        continuation.resume(returning: approved)
    }

    func stop() { cancel(status: .cancelled, summary: "Cancelled by the user. Completed UI effects were not rolled back.") }

    func continueAfterStepLimit() async -> UITaskResult? {
        guard operation == nil, let previous = session, previous.status == .stepLimitReached else { return nil }
        return await start(request: previous.userRequest, target: previous.targetApplication)
    }

    func stopAfterStepLimit() {
        guard session?.status == .stepLimitReached else { return }
        session?.status = .cancelled
        currentActivity = "Stopped by the user. Completed UI effects were not rolled back."
    }

    private func cancel(status: ControlTaskStatus, summary: String) {
        guard isActive else { return }
        requestedTerminal = (status, summary)
        session?.isCancelled = true
        if let approval = pendingTaskApproval { resolveTaskApproval(id: approval.id, approved: false) }
        if let approval = pendingActionApproval { resolveActionApproval(id: approval.id, approved: false) }
        operation?.cancel()
    }

    private func runApprovedTask() async -> UITaskResult {
        guard let initial = session else {
            return UITaskResult(status: .failed, actionCount: 0, targetApplication: "Unknown",
                summary: "No control session was created.", hadExternalEffectRisk: false)
        }
        let approved: Bool
        if taskScopePreapproved {
            approved = true
        } else {
            approved = await awaitTaskApproval(initial)
        }
        if !approved {
            let terminal = requestedTerminal ?? (.cancelled, "Task cancelled before Accessibility data was read.")
            return await finish(status: terminal.0, summary: terminal.1)
        }
        var observation: UIObservation
        do { observation = try await observe() }
        catch { return await finishFrom(error) }
        var previousResult: String?
        var previousSignature: String?
        var unchangedRepeatCount = 0
        var ungroundedDecisionCount = 0
        let exactTextGoal = exactQuotedTextGoal(in: initial.userRequest)

        while !Task.isCancelled {
            guard let current = session else { break }
            if current.currentStep >= current.maximumSteps {
                return await finish(status: .stepLimitReached,
                    summary: "Hira stopped after \(current.maximumSteps) actions because the task is not yet complete.")
            }
            session?.status = .reasoning
            currentActivity = "Reasoning from the latest accessible state"
            let context = UIAgentStepContext(userGoal: current.userRequest,
                targetApplication: current.targetApplication.displayName, observation: observation,
                previousStepResult: previousResult, stepNumber: current.currentStep + 1,
                maximumSteps: current.maximumSteps)
            let decision: UIAgentDecision
            let inspection = QuickIntentDetector.isScreenDescription(current.userRequest)
            do {
                decision = inspection ? .visualFallback(reason: "You requested a description of this window.")
                    : try await decisions.decision(for: context)
            }
            catch { return await finishFrom(error) }
            guard !Task.isCancelled else { break }
            switch decision {
            case .visualFallback(let reason):
                guard current.allowsVisualFallback else {
                    return await finish(status: .blocked, summary: "Visual fallback is outside this task's approved scope.")
                }
                guard control.visualControlReady else {
                    return await finish(status: .needsUserInput,
                        summary: "Accessibility was insufficient. Enable optional Visual Control in Hira, then retry. Reason: \(reason)")
                }
                session?.status = .observing
                currentActivity = "Hira is using Visual Control in \(current.targetApplication.displayName)"
                let visual: VisualObservation
                do {
                    visual = try await control.captureVisual(application: current.targetApplication,
                                                             sessionID: current.id,
                                                             axObservationID: observation.id)
                } catch { return await finishFrom(error) }
                guard !Task.isCancelled else {
                    await control.discardVisual(visual)
                    break
                }
                let hybrid = HybridUIObservation(semantic: observation, visual: visual)
                let hybridDecision: HybridAgentDecision
                do {
                    hybridDecision = try await visualDecisions.decision(goal: current.userRequest,
                        observation: hybrid, previousStepResult: previousResult)
                } catch {
                    await control.discardVisual(visual)
                    return await finishFrom(error)
                }
                if inspection {
                    await control.discardVisual(visual)
                    guard !Task.isCancelled else { break }
                    switch hybridDecision {
                    case .done(let description): return await finish(status: .completed, summary: description)
                    case .needsUser(let question): return await finish(status: .needsUserInput, summary: question)
                    case .blocked(let reason): return await finish(status: .blocked, summary: reason)
                    default: return await finish(status: .blocked, summary: "A screen description can only return text.")
                    }
                }
                switch hybridDecision {
                case .semantic(let action):
                    await control.discardVisual(visual)
                    previousResult = "Visual inspection found that an existing AX action should be preferred: \(action.reason)"
                    guard action.observationID == observation.id else {
                        return await finish(status: .blocked, summary: "The hybrid model returned a stale semantic action.")
                    }
                    let descriptor: UIControlActionDescriptor
                    do { descriptor = try control.action(handle: action.handle, kind: action.kind, text: action.text) }
                    catch { return await finishFrom(error) }
                    switch UIActionPolicy.classify(descriptor) {
                    case .blocked(let message): return await finish(status: .blocked, summary: message)
                    case .confirmation(let message):
                        hadExternalEffectRisk = true
                        let approved: Bool
                        if consumeExternalPreapproval() {
                            approved = true
                        } else {
                            approved = await awaitActionApproval(descriptor, reason: message)
                        }
                        guard approved else {
                            return await finish(status: .cancelled, summary: "The proposed semantic action was denied.")
                        }
                    case .ordinary: break
                    }
                    do { try await control.perform(descriptor) } catch { return await finishFrom(error) }
                    session?.currentStep += 1
                    let next: UIObservation
                    do { next = try await observe() } catch { return await finishFrom(error) }
                    appendTrace(ControlTaskTraceEntry(step: session?.currentStep ?? 0,
                        summary: descriptor.summary, succeeded: true,
                        stateChanged: observation.fingerprint != next.fingerprint))
                    observation = next
                case .visualTarget(let proposal):
                    let target: VisualTarget
                    do { target = try control.registerVisualTarget(proposal, observation: visual) }
                    catch {
                        await control.discardVisual(visual)
                        return await finishFrom(error)
                    }
                    switch VisualActionPolicy.classify(target, applicationName: current.targetApplication.displayName) {
                    case .blocked(let message):
                        await control.discardVisual(visual)
                        return await finish(status: .blocked, summary: message)
                    case .confirmation(let message):
                        hadExternalEffectRisk = true
                        let approval = UIActionApproval(id: UUID(), taskID: current.id,
                            applicationName: current.targetApplication.displayName,
                            actionSummary: "Visual Click · \(target.description)", reason: message)
                        let approved: Bool
                        if consumeExternalPreapproval() {
                            approved = true
                        } else {
                            approved = await awaitVisualActionApproval(approval)
                        }
                        guard approved else {
                            await control.discardVisual(visual)
                            return await finish(status: .cancelled, summary: "The visual action was denied; zero clicks were sent.")
                        }
                    case .ordinary: break
                    }
                    guard !Task.isCancelled else {
                        await control.discardVisual(visual)
                        break
                    }
                    session?.status = .acting
                    currentActivity = "Visual Click · \(target.description)"
                    do { try await control.performVisualClick(targetID: target.id) }
                    catch {
                        await control.discardVisual(visual)
                        return await finishFrom(error)
                    }
                    await control.discardVisual(visual)
                    session?.currentStep += 1
                    session?.status = .verifying
                    currentActivity = "Verifying the visual action from fresh Accessibility state"
                    let next: UIObservation
                    do { next = try await observe() } catch { return await finishFrom(error) }
                    appendTrace(ControlTaskTraceEntry(step: session?.currentStep ?? 0,
                        summary: "Visual Click · \(target.description)", succeeded: true,
                        stateChanged: observation.fingerprint != next.fingerprint))
                    previousResult = "One visual target was clicked and fresh AX state was observed."
                    observation = next
                case .done(let message):
                    await control.discardVisual(visual)
                    return await finish(status: .completed, summary: message)
                case .needsUser(let message):
                    await control.discardVisual(visual)
                    return await finish(status: .needsUserInput, summary: message)
                case .blocked(let message):
                    await control.discardVisual(visual)
                    return await finish(status: .blocked, summary: message)
                }
            case .done(let summary):
                if let expected = exactTextGoal,
                   !observation.elements.contains(where: { $0.actions.contains(.setText) && $0.value == expected }) {
                    ungroundedDecisionCount += 1
                    if ungroundedDecisionCount >= 3 {
                        return await finish(status: .blocked,
                            summary: "The model repeatedly claimed completion without matching visible Accessibility state.")
                    }
                    previousResult = "Completion was rejected by Hira policy: no writable control currently has the exact requested text. Re-evaluate the latest observation."
                    continue
                }
                return await finish(status: .completed, summary: summary)
            case .needsUser(let question):
                return await finish(status: .needsUserInput, summary: question)
            case .blocked(let explanation):
                if exactTextGoal != nil,
                   observation.elements.contains(where: { $0.enabled && $0.actions.contains(.setText) }) {
                    ungroundedDecisionCount += 1
                    if ungroundedDecisionCount >= 3 {
                        return await finish(status: .blocked,
                            summary: "The model repeatedly refused an available writable semantic control.")
                    }
                    previousResult = "Blocked was rejected by Hira policy: the latest observation contains an enabled control advertising setText. Re-evaluate using that control."
                    continue
                }
                return await finish(status: .blocked, summary: explanation)
            case .action(let proposed):
                guard proposed.observationID == observation.id,
                      proposed.observationID == session?.latestObservationID else {
                    return await finish(status: .blocked,
                        summary: "The proposed action was derived from a stale observation and was rejected.")
                }
                let descriptor: UIControlActionDescriptor
                do { descriptor = try control.action(handle: proposed.handle, kind: proposed.kind, text: proposed.text) }
                catch { return await finishFrom(error) }
                if let expected = exactTextGoal, descriptor.kind == .setText, descriptor.text != expected {
                    ungroundedDecisionCount += 1
                    if ungroundedDecisionCount >= 3 {
                        return await finish(status: .blocked,
                            summary: "The model repeatedly proposed text that did not match the exact user request.")
                    }
                    previousResult = "The proposed text was rejected because it did not exactly match the quoted user request. Re-evaluate the latest observation."
                    continue
                }
                guard descriptor.sessionID == current.id, descriptor.observationID == observation.id,
                      descriptor.bundleIdentifier == current.targetApplication.bundleIdentifier else {
                    return await finish(status: .blocked, summary: "The proposed action did not match the locked task target.")
                }
                switch UIActionPolicy.classify(descriptor) {
                case .blocked(let reason): return await finish(status: .blocked, summary: reason)
                case .confirmation(let reason):
                    hadExternalEffectRisk = true
                    let approved: Bool
                    if consumeExternalPreapproval() {
                        approved = true
                    } else {
                        approved = await awaitActionApproval(descriptor, reason: reason)
                    }
                    guard approved else {
                        let terminal = requestedTerminal ?? (.cancelled, "The high-risk UI action was denied; the task stopped safely.")
                        return await finish(status: terminal.0, summary: terminal.1)
                    }
                case .ordinary: break
                }
                session?.status = .acting
                currentActivity = descriptor.summary
                do { try await control.perform(descriptor) }
                catch { return await finishFrom(error) }
                if descriptor.kind == .setText { didEnterText = true }
                guard !Task.isCancelled else { break }
                session?.currentStep += 1
                ungroundedDecisionCount = 0
                session?.status = .verifying
                currentActivity = "Verifying the result with a fresh observation"
                let next: UIObservation
                do {
                    next = try await monitor.measure(.control, operation: "ui_verification") {
                        try await observe()
                    }
                }
                catch { return await finishFrom(error) }
                let changed = observation.fingerprint != next.fingerprint
                let targetChanged = actionTargetChanged(descriptor, from: observation, to: next)
                let signature = actionSignature(descriptor, in: observation)
                if !targetChanged, signature == previousSignature { unchangedRepeatCount += 1 }
                else if !targetChanged { unchangedRepeatCount = 1 }
                else { unchangedRepeatCount = 0 }
                previousSignature = signature
                let summary = descriptor.kind == .setText
                    ? "Entered \(descriptor.textLength ?? 0) characters in \(descriptor.controlTitle)"
                    : descriptor.summary
                appendTrace(ControlTaskTraceEntry(step: session?.currentStep ?? 0,
                    summary: summary, succeeded: true, stateChanged: changed))
                previousResult = "\(summary). Immediate AX execution succeeded; fresh state changed=\(changed)."
                observation = next
                if unchangedRepeatCount >= UIAgentLimits.repeatedUnchangedActionLimit {
                    return await finish(status: .blocked,
                        summary: "Hira stopped after the same action repeatedly produced no observable UI change.")
                }
            }
        }
        let terminal = requestedTerminal ?? (.cancelled, "The UI task was cancelled.")
        return await finish(status: terminal.0, summary: terminal.1)
    }

    private func observe() async throws -> UIObservation {
        try Task.checkCancellation()
        guard let current = session else { throw CancellationError() }
        session?.status = .observing
        currentActivity = "Reading visible accessible controls"
        let value = try await control.observe(application: current.targetApplication, sessionID: current.id)
        guard value.taskID == current.id, value.bundleIdentifier == current.targetApplication.bundleIdentifier else {
            throw ControlRuntimeError.targetMismatch
        }
        guard value.processIdentifier == current.targetApplication.processIdentifier else {
            throw ControlRuntimeError.targetMismatch
        }
        session?.latestObservationID = value.id
        return value
    }

    private func awaitTaskApproval(_ current: ControlTaskSession) async -> Bool {
        session?.status = .awaitingApproval
        currentActivity = "Waiting for task approval"
        let approval = ControlTaskApproval(id: UUID(), taskID: current.id,
            applicationName: current.targetApplication.displayName, userRequest: current.userRequest)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(returning: false); return }
                pendingTaskApproval = approval
                taskApprovalContinuation = continuation
            }
        } onCancel: { Task { @MainActor in self.resolveTaskApproval(id: approval.id, approved: false) } }
    }

    private func consumeExternalPreapproval() -> Bool {
        guard externalEffectPreapproved else { return false }
        externalEffectPreapproved = false
        return true
    }

    private func awaitActionApproval(_ action: UIControlActionDescriptor, reason: String) async -> Bool {
        session?.status = .awaitingApproval
        currentActivity = "Waiting for approval: \(action.summary)"
        let approval = UIActionApproval(id: UUID(), taskID: action.sessionID,
            applicationName: action.applicationName, actionSummary: action.summary, reason: reason)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(returning: false); return }
                pendingActionApproval = approval
                stepApprovalContinuation = continuation
            }
        } onCancel: { Task { @MainActor in self.resolveActionApproval(id: approval.id, approved: false) } }
    }

    private func awaitVisualActionApproval(_ approval: UIActionApproval) async -> Bool {
        session?.status = .awaitingApproval
        currentActivity = "Waiting for approval: \(approval.actionSummary)"
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(returning: false); return }
                pendingActionApproval = approval
                stepApprovalContinuation = continuation
            }
        } onCancel: { Task { @MainActor in self.resolveActionApproval(id: approval.id, approved: false) } }
    }

    private func appendTrace(_ entry: ControlTaskTraceEntry) {
        if entry.stateChanged == true { resetProgressDeadline() }
        session?.trace.append(entry)
        if let count = session?.trace.count, count > UIAgentLimits.maximumTraceEntries {
            session?.trace.removeFirst(count - UIAgentLimits.maximumTraceEntries)
        }
    }

    private func actionSignature(_ action: UIControlActionDescriptor, in observation: UIObservation) -> String {
        let element = observation.elements.first { $0.id == action.handle }
        let textMarker = action.text.map { value in
            SHA256.hash(data: Data(value.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        } ?? ""
        return [action.kind.rawValue, element?.role ?? action.role,
                element?.semanticName ?? action.controlTitle, textMarker].joined(separator: "|")
    }

    private func actionTargetChanged(_ action: UIControlActionDescriptor,
                                     from previous: UIObservation, to next: UIObservation) -> Bool {
        guard let old = previous.elements.first(where: { $0.id == action.handle }) else { return true }
        let candidates = next.elements.filter { $0.role == old.role && $0.semanticName == old.semanticName }
        guard candidates.count == 1, let new = candidates.first else { return true }
        return old.value != new.value || old.enabled != new.enabled || old.focused != new.focused
            || old.actions != new.actions
    }

    private func finishFrom(_ error: Error) async -> UITaskResult {
        if error is CancellationError {
            let terminal = requestedTerminal ?? (.cancelled, "The UI task was cancelled.")
            return await finish(status: terminal.0, summary: terminal.1)
        }
        return await finish(status: .failed, summary: error.localizedDescription)
    }

    private func finish(status: ControlTaskStatus, summary: String) async -> UITaskResult {
        guard let current = session else {
            return UITaskResult(status: status, actionCount: 0, targetApplication: "Unknown",
                summary: summary, hadExternalEffectRisk: hadExternalEffectRisk)
        }
        session?.status = status
        session?.isCancelled = status == .cancelled
        pendingTaskApproval = nil
        pendingActionApproval = nil
        currentActivity = summary
        await control.endSession(id: current.id)
        let actionSummaries = current.trace.map(\.summary)
        let history = UITaskHistoryRecord(id: current.id, timestamp: Date(),
            targetApplication: current.targetApplication.displayName,
            request: didEnterText ? "UI text-entry task (content redacted)" : redactedRequest(current.userRequest),
            status: status.rawValue, actionCount: current.currentStep,
            actionSummaries: actionSummaries, hadExternalEffectRisk: hadExternalEffectRisk)
        try? store?.save(history, key: "ui-task-\(current.id.uuidString)", category: "ui-task")
        logger.record(ActivityEntry(action: AgentAction(capability: CapabilityRegistry.inspectUI,
            query: nil, resource: current.targetApplication.displayName),
            status: status == .completed ? .executed : (status == .cancelled ? .cancelled : .failed),
            summary: "UI task \(status.rawValue): \(current.currentStep) actions in \(current.targetApplication.displayName)."))
        return UITaskResult(status: status, actionCount: current.currentStep,
            targetApplication: current.targetApplication.displayName, summary: String(summary.prefix(500)),
            hadExternalEffectRisk: hadExternalEffectRisk)
    }

    private func redactedRequest(_ request: String) -> String {
        let pattern = #"(['\"]).*?\1"#
        let range = NSRange(request.startIndex..<request.endIndex, in: request)
        let redacted = (try? NSRegularExpression(pattern: pattern))?
            .stringByReplacingMatches(in: request, range: range, withTemplate: "<text>") ?? request
        return String(redacted.prefix(240))
    }

    private func exactQuotedTextGoal(in request: String) -> String? {
        let lower = request.lowercased()
        guard ["write", "type", "enter", "set text"].contains(where: lower.contains) else { return nil }
        for quote in ["'", "\""] {
            let parts = request.components(separatedBy: quote)
            if parts.count >= 3 {
                let value = parts[1]
                if !value.isEmpty, value.count <= LocalControlConfiguration.maximumTextCharacters { return value }
            }
        }
        return nil
    }
}
