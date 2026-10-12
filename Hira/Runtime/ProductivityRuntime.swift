import EventKit
import Foundation
import Observation

@MainActor @Observable
final class ProductivityRuntime {
    private enum HandleEntity { case event, reminder }
    private struct HandleRecord {
        let entity: HandleEntity
        let expiresAt: Date
        let mutationAllowed: Bool
        let event: CalendarEventItem?
        let reminder: ReminderItem?
    }
    private struct PreparedPlan {
        let plan: ProductivityPlan
        let fileSteps: [UUID: PreparedMutation]
    }

    private let service: any EventKitServicing
    private let folders: any FolderPermissionProviding
    private let files: TransactionManager
    private let store: RuntimeStore?
    private let logger: ActivityLogger
    private let monitor: PerformanceMonitor
    private let automation: AutomationRuntime
    private let control: ControlRuntime?
    private let handleLifetime: TimeInterval
    private var handles: [String: HandleRecord] = [:]
    private var decision: CheckedContinuation<Bool, Never>?
    private var submittedMutationProposal = false

    private(set) var calendarAuthorization: EventKitAuthorizationState
    private(set) var reminderAuthorization: EventKitAuthorizationState
    private(set) var recentEvents: [CalendarEventItem] = []
    private(set) var recentReminders: [ReminderItem] = []
    private(set) var groups: [ProductivityHistoryGroup] = []
    private(set) var transactions: [ProductivityTransaction] = []
    private(set) var pendingPlan: ProductivityPlan?
    private(set) var isBusy = false
    private(set) var errorMessage: String?

    init(service: any EventKitServicing = EventKitService(), folders: any FolderPermissionProviding,
         files: TransactionManager, store: RuntimeStore?, logger: ActivityLogger, handleLifetime: TimeInterval = 900,
         monitor: PerformanceMonitor = .shared, automation: AutomationRuntime? = nil,
         control: ControlRuntime? = nil) {
        self.service = service
        self.folders = folders
        self.files = files
        self.store = store
        self.logger = logger
        self.monitor = monitor
        self.automation = automation ?? AutomationRuntime(store: store, logger: logger)
        self.control = control
        self.handleLifetime = handleLifetime
        calendarAuthorization = service.authorizationStatus(for: .event)
        reminderAuthorization = service.authorizationStatus(for: .reminder)
        if let store {
            groups = (try? store.load(ProductivityHistoryGroup.self, category: "productivity-group"))?.sorted { $0.timestamp > $1.timestamp } ?? []
            transactions = (try? store.load(ProductivityTransaction.self, category: "productivity-transaction"))?.sorted { $0.timestamp > $1.timestamp } ?? []
            for index in groups.indices where [.approved, .executing].contains(groups[index].status) {
                groups[index].status = .interrupted
                groups[index].message = "Hira stopped during this plan. It will not replay; inspect Calendar, Reminders, and file History before continuing."
                try? persist(groups[index])
            }
            for index in transactions.indices where transactions[index].status == .executing {
                transactions[index].status = .interrupted
                transactions[index].message = "Interrupted; final external state is unknown and this action will not replay."
                try? persist(transactions[index])
            }
        }
    }

    var writableCalendarNames: [String] { calendarAuthorization.canReadWrite ? service.writableCalendarNames() : [] }
    var writableReminderListNames: [String] { reminderAuthorization.canReadWrite ? service.writableReminderListNames() : [] }

    func beginRequest() { if !isBusy && pendingPlan == nil { submittedMutationProposal = false } }
    func refreshAuthorization() {
        calendarAuthorization = service.authorizationStatus(for: .event)
        reminderAuthorization = service.authorizationStatus(for: .reminder)
    }
    func requestCalendarAccess() async { calendarAuthorization = await service.requestCalendarAccess() }
    func requestReminderAccess() async { reminderAuthorization = await service.requestReminderAccess() }

    func findEvents(start: Date, end: Date, titleContains: String? = nil) async -> String {
        guard calendarAuthorization.canReadWrite else { return denied(CapabilityRegistry.findCalendarEvents, "Full Calendar access is required.") }
        guard validWindow(start: start, end: end) else { return "Calendar query rejected: use an explicit range no longer than 366 days." }
        do {
            try store?.checkHealth()
            let fetched = try monitor.measure(.eventkit, operation: "calendar query") {
                try service.fetchEvents(start: start, end: end, limit: ModelContextLimits.calendarResults)
            }
            let filtered = titleContains.map { query in fetched.filter { $0.title.localizedCaseInsensitiveContains(query) } } ?? fetched
            recentEvents = filtered
            purgeHandles()
            let rows = filtered.map { event -> String in
                let handle = addHandle(event, mutationAllowed: filtered.count == 1)
                return "handle=\(handle)|start=\(Self.iso(event.startDate))|end=\(Self.iso(event.endDate))|allDay=\(event.isAllDay)|title=\(safe(event.title))|calendar=\(safe(event.calendarName))|recurring=\(event.hasRecurrence)"
            }
            audit(CapabilityRegistry.findCalendarEvents, .allowed, "\(filtered.count) events returned for a bounded date range.")
            return "\(filtered.count) events found (maximum 50).\n" + rows.joined(separator: "\n")
        } catch { return failure(CapabilityRegistry.findCalendarEvents, error) }
    }

    func findReminders(start: Date?, end: Date?, state: ReminderQueryState = .incomplete,
                       listName: String? = nil, titleContains: String? = nil) async -> String {
        guard reminderAuthorization.canReadWrite else { return denied(CapabilityRegistry.findReminders, "Full Reminders access is required.") }
        if let start, let end, !validWindow(start: start, end: end) { return "Reminder query rejected: use a range no longer than 366 days." }
        do {
            try store?.checkHealth()
            let fetched = try await monitor.measure(.eventkit, operation: "reminder query") {
                try await service.fetchReminders(start: start, end: end, state: state, listName: listName, limit: ModelContextLimits.reminderResults)
            }
            let filtered = titleContains.map { query in fetched.filter { $0.title.localizedCaseInsensitiveContains(query) } } ?? fetched
            recentReminders = filtered
            purgeHandles()
            let rows = filtered.map { reminder -> String in
                let handle = addHandle(reminder, mutationAllowed: filtered.count == 1)
                return "handle=\(handle)|due=\(reminder.dueDate.map(Self.iso) ?? "none")|dateOnly=\(reminder.dueIsDateOnly)|completed=\(reminder.isCompleted)|priority=\(reminder.priority)|title=\(safe(reminder.title))|list=\(safe(reminder.listName))|recurring=\(reminder.hasRecurrence)"
            }
            audit(CapabilityRegistry.findReminders, .allowed, "\(filtered.count) reminders returned; maximum 50.")
            return "\(filtered.count) reminders found (maximum 50).\n" + rows.joined(separator: "\n")
        } catch { return failure(CapabilityRegistry.findReminders, error) }
    }

    func propose(title: String, summary: String, mutations: [ProductivityMutation]) async -> String {
        guard !submittedMutationProposal else { return "No further modification can be proposed in this request. Start a new request." }
        guard !isBusy, pendingPlan == nil, !files.isBusy else { return "Another modification or review is active." }
        submittedMutationProposal = true
        isBusy = true
        defer { isBusy = false }
        do {
            try store?.checkHealth()
            let prepared = await validate(title: title, summary: summary, mutations: mutations)
            let plan = prepared.plan
            audit(CapabilityRegistry.productivityPlan, plan.validation == .valid ? .planValidated : .planRejected,
                  "\(plan.title): \(plan.actions.count) actions · \(plan.validation.rawValue)")
            let approved = await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    guard !Task.isCancelled else { continuation.resume(returning: false); return }
                    decision = continuation
                    pendingPlan = plan
                }
            } onCancel: { Task { @MainActor in self.resolvePlan(id: plan.id, approved: false) } }
            guard plan.validation == .valid else { return "Plan rejected before execution: \(plan.validationError ?? "one or more actions are invalid")" }
            guard approved else {
                let historyPlan = plan.historyRepresentation
                let group = ProductivityHistoryGroup(id: plan.id, plan: historyPlan,
                    actions: historyPlan.actions.map { ProductivityGroupAction(planned: $0) }, status: .cancelled,
                    message: "Cancelled before execution. Nothing changed.")
                try persistAndInsert(group)
                audit(CapabilityRegistry.productivityPlan, .planRejected, group.message)
                return group.message
            }
            audit(CapabilityRegistry.productivityPlan, .planApproved, plan.title)
            let group = try await execute(prepared)
            return group.status == .completed
                ? "Plan completed after explicit approval: \(plan.title), \(group.actions.count) actions. \(plan.containsNonReversibleActions ? "App and Shortcut actions were dispatched; completion inside those apps is not observable." : "Best-effort Undo is available in History.")"
                : "Plan \(group.status.rawValue). \(group.message)"
        } catch {
            errorMessage = error.localizedDescription
            audit(CapabilityRegistry.productivityPlan, .failed, error.localizedDescription)
            return "Plan did not complete: \(error.localizedDescription)"
        }
    }

    func resolvePlan(id: UUID, approved: Bool) {
        guard pendingPlan?.id == id, let decision else { return }
        self.decision = nil
        pendingPlan = nil
        decision.resume(returning: approved)
    }
    func cancelPendingPlan() { if let id = pendingPlan?.id { resolvePlan(id: id, approved: false) } }

    func executeApprovedTask(title: String, mutations: [ProductivityMutation]) async throws -> ProductivityHistoryGroup {
        guard !isBusy, pendingPlan == nil, !files.isBusy else { throw TaskOrchestratorError.busy }
        isBusy = true
        defer { isBusy = false }
        try store?.checkHealth()
        let prepared = await validate(title: title, summary: "Approved as part of a reviewed Hira task.", mutations: mutations)
        guard prepared.plan.validation == .valid else {
            throw EventKitServiceError.invalidValues
        }
        return try await execute(prepared)
    }

    func undo(groupID: UUID) async throws {
        guard !isBusy, let index = groups.firstIndex(where: { $0.id == groupID }), groups[index].canUndo else { throw MutationError.busy }
        isBusy = true
        defer { isBusy = false }
        _ = try await rollback(groupIndex: index)
    }

    private func validate(title: String, summary: String, mutations: [ProductivityMutation]) async -> PreparedPlan {
        var actions: [ProductivityPlannedAction] = []
        var fileSteps: [UUID: PreparedMutation] = [:]
        var prospectiveFolders = Set<String>()
        guard !mutations.isEmpty, mutations.count <= 50 else {
            return PreparedPlan(plan: ProductivityPlan(title: String(title.prefix(120)), summary: String(summary.prefix(500)), actions: [], validation: .invalid, validationError: "A plan needs 1–50 concrete actions."), fileSteps: [:])
        }
        for mutation in mutations {
            var action = ProductivityPlannedAction(mutation: nil)
            do {
                let resolved: ResolvedProductivityMutation
                switch mutation {
                case .createFolder(let path):
                    let operation = FileMutation.createFolder(path: path)
                    let permission = try folders.permission()
                    try PermissionEngine().authorize(operation, permission: permission)
                    let step = try await files.prepare(operation, permission: permission)
                    resolved = .createFolder(operation)
                    action = ProductivityPlannedAction(id: action.id, mutation: resolved)
                    fileSteps[action.id] = step
                    prospectiveFolders.insert(path)
                    actions.append(action)
                    continue
                case .createEvent(let draft):
                    guard calendarAuthorization.canReadWrite else { throw EventKitServiceError.calendarAccessRequired }
                    let calendar = try service.resolveCalendarName(draft.calendarName)
                    let value = CalendarEventDraft(title: cleanTitle(draft.title), startDate: draft.startDate, endDate: draft.endDate,
                        isAllDay: draft.isAllDay, calendarName: calendar, location: limited(draft.location), notes: limited(draft.notes),
                        alarmOffsets: Array(draft.alarmOffsets.prefix(5)), timeZoneIdentifier: draft.timeZoneIdentifier,
                        usedDefaultDuration: draft.usedDefaultDuration)
                    try validate(value)
                    resolved = .createEvent(value)
                case .updateEvent(let handle, let changes):
                    let before = try event(for: handle)
                    guard !before.hasRecurrence else { throw EventKitServiceError.recurringMutationUnsupported }
                    var value = changes
                    if let calendar = changes.calendarName { value.calendarName = try service.resolveCalendarName(calendar) }
                    try validate(before: before, changes: value)
                    resolved = .updateEvent(before: before, changes: value)
                case .deleteEvent(let handle):
                    let before = try event(for: handle)
                    guard !before.hasRecurrence else { throw EventKitServiceError.recurringMutationUnsupported }
                    resolved = .deleteEvent(before)
                case .createReminder(let draft):
                    guard reminderAuthorization.canReadWrite else { throw EventKitServiceError.reminderAccessRequired }
                    let list = try service.resolveReminderListName(draft.listName)
                    let value = ReminderDraft(title: cleanTitle(draft.title), dueDate: draft.dueDate,
                        dueIsDateOnly: draft.dueIsDateOnly, timeZoneIdentifier: draft.timeZoneIdentifier,
                        listName: list, notes: limited(draft.notes), priority: draft.priority)
                    try validate(value)
                    resolved = .createReminder(value)
                case .updateReminder(let handle, let changes):
                    let before = try reminder(for: handle)
                    guard !before.hasRecurrence else { throw EventKitServiceError.recurringMutationUnsupported }
                    var value = changes
                    if let list = changes.listName { value.listName = try service.resolveReminderListName(list) }
                    try validate(before: before, changes: value)
                    resolved = .updateReminder(before: before, changes: value)
                case .deleteReminder(let handle):
                    let before = try reminder(for: handle)
                    guard !before.hasRecurrence else { throw EventKitServiceError.recurringMutationUnsupported }
                    resolved = .deleteReminder(before)
                case .launchApplication(let handle):
                    resolved = .launchApplication(try automation.application(for: handle))
                case .activateApplication(let handle):
                    let app = try automation.application(for: handle)
                    guard app.isRunning else { throw AutomationError.applicationNotFound }
                    resolved = .activateApplication(app)
                case .openResource(let path, let applicationHandle):
                    let permission = try folders.permission()
                    let item: AuthorizedResourceItem
                    if prospectiveFolders.contains(path) {
                        _ = try PermissionEngine().resolveRelative(path, permission: permission)
                        item = AuthorizedResourceItem(relativePath: path, isDirectory: true, prospective: true)
                    } else {
                        item = try await files.files.inspectOpenTarget(path: path, permission: permission)
                    }
                    let app = try applicationHandle.map { try automation.application(for: $0) }
                    resolved = .openResource(item, application: app)
                case .openURL(let value):
                    resolved = .openURL(try automation.safeWebAddress(value))
                case .runShortcut(let handle, let input):
                    resolved = .runShortcut(try automation.shortcut(for: handle, textInput: input))
                case .pressUI(let handle):
                    guard let control else { throw ControlRuntimeError.unknownHandle }
                    resolved = .pressUI(try control.action(handle: handle, kind: .press))
                case .setUIText(let handle, let value):
                    guard let control else { throw ControlRuntimeError.unknownHandle }
                    resolved = .setUIText(try control.action(handle: handle, kind: .setText, text: value))
                case .focusUI(let handle):
                    guard let control else { throw ControlRuntimeError.unknownHandle }
                    resolved = .focusUI(try control.action(handle: handle, kind: .focus))
                }
                action = ProductivityPlannedAction(id: action.id, mutation: resolved)
            } catch { action.validationError = error.localizedDescription }
            actions.append(action)
        }
        let valid = actions.allSatisfy { $0.mutation != nil && $0.validationError == nil }
        let plan = ProductivityPlan(title: String(title.prefix(120)), summary: String(summary.prefix(500)), actions: actions,
            validation: valid ? .valid : .invalid,
            validationError: valid ? nil : actions.enumerated().compactMap { index, action in
                action.validationError.map { "Action \(index + 1): \($0)" }
            }.joined(separator: "\n"))
        return PreparedPlan(plan: plan, fileSteps: fileSteps)
    }

    private func execute(_ prepared: PreparedPlan) async throws -> ProductivityHistoryGroup {
        guard prepared.plan.validation == .valid else { throw EventKitServiceError.invalidValues }
        let historyPlan = prepared.plan.historyRepresentation
        let group = ProductivityHistoryGroup(id: prepared.plan.id, plan: historyPlan,
            actions: historyPlan.actions.map { ProductivityGroupAction(planned: $0) }, status: .approved,
            message: "Approved; execution about to begin.")
        try persistAndInsert(group)
        let groupIndex = try groupIndex(group.id)
        for index in group.actions.indices {
            groups[groupIndex].status = .executing
            groups[groupIndex].actions[index].execution = .executing
            try persist(groups[groupIndex])
            do {
                let transaction = try await monitor.measure(.runtime, operation: "productivity transaction") {
                    try await execute(prepared.plan.actions[index], prepared: prepared, groupID: group.id)
                }
                groups[groupIndex].actions[index].transactionID = transaction.id
                groups[groupIndex].actions[index].execution = .completed
                try persist(groups[groupIndex])
            } catch {
                groups[groupIndex].actions[index].execution = .failed
                groups[groupIndex].actions[index].error = error.localizedDescription
                groups[groupIndex].status = .failed
                groups[groupIndex].message = "Action \(index + 1) failed. Later actions did not execute; safe earlier actions were rolled back in reverse order."
                try persist(groups[groupIndex])
                return try await rollback(groupIndex: groupIndex)
            }
        }
        groups[groupIndex].status = .completed
        groups[groupIndex].message = "All actions completed after approval."
        try persist(groups[groupIndex])
        return groups[groupIndex]
    }

    private func execute(_ action: ProductivityPlannedAction, prepared: PreparedPlan, groupID: UUID) async throws -> ProductivityTransaction {
        guard let mutation = action.mutation else { throw EventKitServiceError.invalidValues }
        var transaction = ProductivityTransaction(mutation: mutation.historyRepresentation, status: .executing, message: "Execution intent persisted.")
        try persistAndInsert(transaction)
        do {
            switch mutation {
            case .createFolder:
                guard let step = prepared.fileSteps[action.id] else { throw MutationError.changed }
                let fileTransaction = try await files.execute(step, groupID: groupID)
                transaction.fileTransactionID = fileTransaction.id
            case .createEvent(let draft): transaction.afterEvent = try service.createEvent(draft)
            case .updateEvent(let before, let changes):
                transaction.beforeEvent = before
                transaction.afterEvent = try service.updateEvent(expected: before, changes: changes)
            case .deleteEvent(let before): transaction.beforeEvent = before; try service.deleteEvent(expected: before)
            case .createReminder(let draft): transaction.afterReminder = try service.createReminder(draft)
            case .updateReminder(let before, let changes):
                transaction.beforeReminder = before
                transaction.afterReminder = try service.updateReminder(expected: before, changes: changes)
            case .deleteReminder(let before): transaction.beforeReminder = before; try service.deleteReminder(expected: before)
            case .launchApplication(let app): try await automation.launch(app)
            case .activateApplication(let app): try automation.activate(app)
            case .openResource(let item, let app):
                let permission = try folders.permission()
                let url = try await files.files.resolveOpenTarget(item, permission: permission)
                try await automation.open(resource: url, item: item, with: app)
            case .openURL(let address): try await automation.open(address)
            case .runShortcut(let dispatch):
                try await automation.run(dispatch)
                transaction.status = .dispatched
                transaction.message = "Shortcut “\(dispatch.shortcut.name)” was dispatched to macOS; Hira cannot observe its completion."
            case .pressUI(let action), .setUIText(let action), .focusUI(let action):
                guard let control else { throw ControlRuntimeError.unknownHandle }
                try await control.perform(action)
            }
            if transaction.status == .executing {
                transaction.status = .completed
                transaction.message = transaction.mutation.summary
            }
            try replace(transaction)
            audit(mutation.capability, .executed, mutation.summary)
            return transaction
        } catch {
            transaction.status = .failed
            transaction.message = error.localizedDescription
            try? replace(transaction)
            throw error
        }
    }

    private func rollback(groupIndex: Int) async throws -> ProductivityHistoryGroup {
        var unavailableEffects = false
        for index in groups[groupIndex].actions.indices.reversed() {
            guard groups[groupIndex].actions[index].execution == .completed,
                  groups[groupIndex].actions[index].rollback != .succeeded,
                  let id = groups[groupIndex].actions[index].transactionID,
                  let transactionIndex = transactions.firstIndex(where: { $0.id == id }) else { continue }
            guard transactions[transactionIndex].canUndo else {
                groups[groupIndex].actions[index].rollback = .unavailable
                unavailableEffects = true
                try persist(groups[groupIndex])
                continue
            }
            do {
                try await undo(transaction: transactions[transactionIndex])
                transactions[transactionIndex].status = .undone
                transactions[transactionIndex].message += " · Undone safely. Deleted items were recreated with new EventKit identity where applicable."
                try persist(transactions[transactionIndex])
                groups[groupIndex].actions[index].rollback = .succeeded
                audit(groups[groupIndex].actions[index].planned.capability, .rollbackSucceeded, groups[groupIndex].actions[index].planned.summary)
            } catch {
                groups[groupIndex].actions[index].rollback = .failed
                groups[groupIndex].actions[index].error = error.localizedDescription
                groups[groupIndex].status = .partiallyRolledBack
                groups[groupIndex].message = "Rollback stopped because current state no longer matched Hira's snapshot."
                try persist(groups[groupIndex])
                return groups[groupIndex]
            }
            try persist(groups[groupIndex])
        }
        if unavailableEffects {
            groups[groupIndex].status = .partiallyRolledBack
            groups[groupIndex].message = "Reversible actions were rolled back. Dispatched app or Shortcut effects cannot be undone by Hira."
        } else {
            groups[groupIndex].status = groups[groupIndex].status == .completed ? .undone : .rolledBack
            groups[groupIndex].message = groups[groupIndex].status == .undone ? "Plan undone in reverse order." : "Failed plan rolled back in reverse order."
        }
        try persist(groups[groupIndex])
        return groups[groupIndex]
    }

    private func undo(transaction: ProductivityTransaction) async throws {
        switch transaction.mutation {
        case .createFolder:
            guard let id = transaction.fileTransactionID, let permission = try? folders.permission() else { throw MutationError.wrongScope }
            _ = try await files.undo(id: id, permission: permission)
        case .createEvent:
            guard let after = transaction.afterEvent else { throw EventKitServiceError.itemMissing }
            try service.deleteEvent(expected: after)
        case .updateEvent:
            guard let before = transaction.beforeEvent, let after = transaction.afterEvent else { throw EventKitServiceError.itemMissing }
            _ = try service.restoreEventUpdate(expectedCurrent: after, to: before)
        case .deleteEvent:
            guard let before = transaction.beforeEvent else { throw EventKitServiceError.itemMissing }
            _ = try service.restoreEvent(before)
        case .createReminder:
            guard let after = transaction.afterReminder else { throw EventKitServiceError.itemMissing }
            try service.deleteReminder(expected: after)
        case .updateReminder:
            guard let before = transaction.beforeReminder, let after = transaction.afterReminder else { throw EventKitServiceError.itemMissing }
            _ = try service.restoreReminderUpdate(expectedCurrent: after, to: before)
        case .deleteReminder:
            guard let before = transaction.beforeReminder else { throw EventKitServiceError.itemMissing }
            _ = try service.restoreReminder(before)
        case .launchApplication, .activateApplication, .openResource, .openURL, .runShortcut,
             .pressUI, .setUIText, .focusUI:
            throw AutomationError.unsupported
        }
    }

    private func addHandle(_ event: CalendarEventItem, mutationAllowed: Bool) -> String {
        let handle = "event-" + UUID().uuidString.lowercased()
        handles[handle] = HandleRecord(entity: .event, expiresAt: Date().addingTimeInterval(handleLifetime), mutationAllowed: mutationAllowed, event: event, reminder: nil)
        return handle
    }
    private func addHandle(_ reminder: ReminderItem, mutationAllowed: Bool) -> String {
        let handle = "reminder-" + UUID().uuidString.lowercased()
        handles[handle] = HandleRecord(entity: .reminder, expiresAt: Date().addingTimeInterval(handleLifetime), mutationAllowed: mutationAllowed, event: nil, reminder: reminder)
        return handle
    }
    private func event(for handle: String) throws -> CalendarEventItem {
        purgeHandles()
        guard let record = handles[handle], record.entity == .event, let item = record.event else { throw EventKitServiceError.itemMissing }
        guard record.mutationAllowed else { throw EventKitServiceError.ambiguousMatch }
        return item
    }
    private func reminder(for handle: String) throws -> ReminderItem {
        purgeHandles()
        guard let record = handles[handle], record.entity == .reminder, let item = record.reminder else { throw EventKitServiceError.itemMissing }
        guard record.mutationAllowed else { throw EventKitServiceError.ambiguousMatch }
        return item
    }
    private func purgeHandles() { handles = handles.filter { $0.value.expiresAt > Date() } }
    private func validWindow(start: Date, end: Date) -> Bool { start < end && end.timeIntervalSince(start) <= Double(ModelContextLimits.eventKitWindowDays) * 86_400 }
    private func validate(_ draft: CalendarEventDraft) throws {
        guard !draft.title.isEmpty, draft.startDate < draft.endDate,
              TimeZone(identifier: draft.timeZoneIdentifier) != nil else { throw EventKitServiceError.invalidValues }
    }
    private func validate(before: CalendarEventItem, changes: CalendarEventChanges) throws {
        guard !changes.isEmpty else { throw EventKitServiceError.invalidValues }
        let start = changes.startDate ?? before.startDate
        let end = changes.endDate ?? before.endDate
        guard start < end, changes.title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != true,
              changes.timeZoneIdentifier.map({ TimeZone(identifier: $0) != nil }) ?? true else { throw EventKitServiceError.invalidValues }
    }
    private func validate(_ draft: ReminderDraft) throws {
        guard !draft.title.isEmpty, (0...9).contains(draft.priority), draft.dueDate != nil || !draft.dueIsDateOnly,
              draft.timeZoneIdentifier.map({ TimeZone(identifier: $0) != nil }) ?? true else { throw EventKitServiceError.invalidValues }
    }
    private func validate(before: ReminderItem, changes: ReminderChanges) throws {
        guard !changes.isEmpty, changes.title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != true,
              changes.priority.map({ (0...9).contains($0) }) ?? true,
              !changes.changesDueDate || changes.dueDate != nil || !(changes.dueIsDateOnly ?? false) else { throw EventKitServiceError.invalidValues }
    }
    private func cleanTitle(_ value: String) -> String { ModelContextLimits.boundedText(value.trimmingCharacters(in: .whitespacesAndNewlines), limit: ModelContextLimits.titleCharacters) }
    private func limited(_ value: String?) -> String? { value.map { ModelContextLimits.boundedText($0, limit: ModelContextLimits.notesCharacters) } }
    private func safe(_ value: String) -> String {
        ModelContextLimits.boundedText(value.replacingOccurrences(of: "|", with: " ").replacingOccurrences(of: "\n", with: " "),
                                       limit: ModelContextLimits.modelFieldCharacters)
    }
    private static func iso(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }
    private func groupIndex(_ id: UUID) throws -> Int { guard let index = groups.firstIndex(where: { $0.id == id }) else { throw PersistenceError.failed("Productivity history is unavailable.") }; return index }
    private func denied(_ capability: AgentCapability, _ message: String) -> String { audit(capability, .denied, message); return "Capability denied: \(message)" }
    private func failure(_ capability: AgentCapability, _ error: Error) -> String { errorMessage = error.localizedDescription; audit(capability, .failed, error.localizedDescription); return "Capability failed: \(error.localizedDescription)" }
    private func audit(_ capability: AgentCapability, _ status: ActivityEntry.Status, _ summary: String) { logger.record(ActivityEntry(action: AgentAction(capability: capability, query: nil, resource: "EventKit"), status: status, summary: summary)) }
    private func persist(_ group: ProductivityHistoryGroup) throws { try store?.save(group, key: "productivity-group-\(group.id)", category: "productivity-group") }
    private func persist(_ transaction: ProductivityTransaction) throws { try store?.save(transaction, key: "productivity-transaction-\(transaction.id)", category: "productivity-transaction") }
    private func persistAndInsert(_ group: ProductivityHistoryGroup) throws { try persist(group); groups.insert(group, at: 0) }
    private func persistAndInsert(_ transaction: ProductivityTransaction) throws { try persist(transaction); transactions.insert(transaction, at: 0) }
    private func replace(_ transaction: ProductivityTransaction) throws { try persist(transaction); if let index = transactions.firstIndex(where: { $0.id == transaction.id }) { transactions[index] = transaction } }
}
