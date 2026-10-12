import Foundation

enum ProductivityMutation: Codable, Sendable, Equatable {
    case createFolder(path: String)
    case createEvent(CalendarEventDraft)
    case updateEvent(handle: String, changes: CalendarEventChanges)
    case deleteEvent(handle: String)
    case createReminder(ReminderDraft)
    case updateReminder(handle: String, changes: ReminderChanges)
    case deleteReminder(handle: String)
    case launchApplication(handle: String)
    case activateApplication(handle: String)
    case openResource(path: String, applicationHandle: String?)
    case openURL(String)
    case runShortcut(handle: String, textInput: String?)
    case pressUI(handle: String)
    case setUIText(handle: String, value: String)
    case focusUI(handle: String)
}

enum ResolvedProductivityMutation: Codable, Sendable, Equatable {
    case createFolder(FileMutation)
    case createEvent(CalendarEventDraft)
    case updateEvent(before: CalendarEventItem, changes: CalendarEventChanges)
    case deleteEvent(CalendarEventItem)
    case createReminder(ReminderDraft)
    case updateReminder(before: ReminderItem, changes: ReminderChanges)
    case deleteReminder(ReminderItem)
    case launchApplication(ApplicationItem)
    case activateApplication(ApplicationItem)
    case openResource(AuthorizedResourceItem, application: ApplicationItem?)
    case openURL(SafeWebAddress)
    case runShortcut(ShortcutDispatch)
    case pressUI(UIControlActionDescriptor)
    case setUIText(UIControlActionDescriptor)
    case focusUI(UIControlActionDescriptor)

    var capability: AgentCapability {
        return switch self {
        case .createFolder: CapabilityRegistry.createFolder
        case .createEvent: CapabilityRegistry.createCalendarEvent
        case .updateEvent: CapabilityRegistry.updateCalendarEvent
        case .deleteEvent: CapabilityRegistry.deleteCalendarEvent
        case .createReminder: CapabilityRegistry.createReminder
        case .updateReminder(_, let changes):
            changes.completed != nil && changes.title == nil && !changes.changesDueDate
                && changes.listName == nil && changes.notes == nil && changes.priority == nil
                ? CapabilityRegistry.completeReminder : CapabilityRegistry.updateReminder
        case .deleteReminder: CapabilityRegistry.deleteReminder
        case .launchApplication: CapabilityRegistry.launchApplication
        case .activateApplication: CapabilityRegistry.activateApplication
        case .openResource: CapabilityRegistry.openResource
        case .openURL: CapabilityRegistry.openURL
        case .runShortcut: CapabilityRegistry.runShortcut
        case .pressUI: CapabilityRegistry.pressUI
        case .setUIText: CapabilityRegistry.setTextUI
        case .focusUI: CapabilityRegistry.focusUI
        }
    }

    var isReversible: Bool {
        switch self {
        case .launchApplication, .activateApplication, .openResource, .openURL, .runShortcut,
             .pressUI, .setUIText, .focusUI: false
        default: true
        }
    }

    var summary: String {
        switch self {
        case .createFolder(let file): file.summary
        case .createEvent(let draft): "Create “\(draft.title)” · \(ProductivityFormatting.dateRange(draft.startDate, draft.endDate, allDay: draft.isAllDay, timeZoneID: draft.timeZoneIdentifier)) · \(draft.calendarName)"
        case .updateEvent(let before, let changes): "Update “\(before.title)” · \(ProductivityFormatting.eventChanges(changes, timeZoneID: before.timeZoneIdentifier))"
        case .deleteEvent(let item): "Delete “\(item.title)” · \(ProductivityFormatting.dateRange(item.startDate, item.endDate, allDay: item.isAllDay, timeZoneID: item.timeZoneIdentifier))"
        case .createReminder(let draft): "Create “\(draft.title)” · \(ProductivityFormatting.reminderDue(draft.dueDate, dateOnly: draft.dueIsDateOnly, timeZoneID: draft.timeZoneIdentifier)) · \(draft.listName)"
        case .updateReminder(let before, let changes): "Update “\(before.title)” · \(ProductivityFormatting.reminderChanges(changes))"
        case .deleteReminder(let item): "Delete “\(item.title)” · \(item.listName)"
        case .launchApplication(let app): "Launch \(app.displayName)"
        case .activateApplication(let app): "Bring \(app.displayName) to the front"
        case .openResource(let item, let app):
            "Open \(item.relativePath)" + (app.map { " in \($0.displayName)" } ?? " in its default app")
        case .openURL(let address): "Open \(address.reviewAddress)"
        case .runShortcut(let dispatch):
            "Run Shortcut “\(dispatch.shortcut.name)”" + (dispatch.hadTextInput ? " with supplied text input" : "")
        case .pressUI(let action), .setUIText(let action), .focusUI(let action): action.summary
        }
    }

    var historyRepresentation: ResolvedProductivityMutation {
        switch self {
        case .openURL(let address):
            return .openURL(SafeWebAddress(url: URL(string: address.displayAddress)!))
        case .runShortcut(let dispatch):
            return .runShortcut(ShortcutDispatch(shortcut: dispatch.shortcut,
                textInput: dispatch.hadTextInput ? "[text input supplied]" : nil))
        case .pressUI(let action): return .pressUI(action.historyRepresentation)
        case .setUIText(let action): return .setUIText(action.historyRepresentation)
        case .focusUI(let action): return .focusUI(action.historyRepresentation)
        default: return self
        }
    }
}

struct ProductivityPlannedAction: Identifiable, Codable, Sendable {
    var id = UUID()
    let mutation: ResolvedProductivityMutation?
    var validationError: String?
    var capability: AgentCapability { mutation?.capability ?? CapabilityRegistry.productivityPlan }
    var summary: String { mutation?.summary ?? "Invalid action" }
}

struct ProductivityPlan: Identifiable, Codable, Sendable {
    enum Validation: String, Codable, Sendable { case valid, invalid }
    var id = UUID()
    var createdAt = Date()
    let title: String
    let summary: String
    var actions: [ProductivityPlannedAction]
    var validation: Validation
    var validationError: String?
    var highestRisk: ActionRisk { actions.map(\.capability.risk).max(by: { $0.rank < $1.rank }) ?? .safe }
    var containsNonReversibleActions: Bool { actions.contains { $0.mutation?.isReversible == false } }

    var historyRepresentation: ProductivityPlan {
        var redactedTitle = title
        var redactedSummary = summary
        let historyActions = actions.map { action -> ProductivityPlannedAction in
            guard let mutation = action.mutation else { return action }
            if case .openURL(let address) = mutation {
                redactedTitle = redactedTitle.replacingOccurrences(of: address.reviewAddress, with: address.displayAddress)
                redactedSummary = redactedSummary.replacingOccurrences(of: address.reviewAddress, with: address.displayAddress)
            }
            if case .runShortcut(let dispatch) = mutation, let input = dispatch.textInput, !input.isEmpty {
                redactedTitle = redactedTitle.replacingOccurrences(of: input, with: "[text input redacted]")
                redactedSummary = redactedSummary.replacingOccurrences(of: input, with: "[text input redacted]")
            }
            if case .setUIText(let uiAction) = mutation, let input = uiAction.text, !input.isEmpty {
                redactedTitle = redactedTitle.replacingOccurrences(of: input, with: "[text redacted]")
                redactedSummary = redactedSummary.replacingOccurrences(of: input, with: "[text redacted]")
            }
            return ProductivityPlannedAction(id: action.id, mutation: mutation.historyRepresentation,
                                             validationError: action.validationError)
        }
        return ProductivityPlan(id: id, createdAt: createdAt, title: redactedTitle, summary: redactedSummary,
                                actions: historyActions, validation: validation, validationError: validationError)
    }
}

struct ProductivityTransaction: Identifiable, Codable, Sendable {
    enum Status: String, Codable, Sendable { case executing, completed, dispatched, failed, undone, interrupted }
    var id = UUID()
    var timestamp = Date()
    let mutation: ResolvedProductivityMutation
    var beforeEvent: CalendarEventItem?
    var afterEvent: CalendarEventItem?
    var beforeReminder: ReminderItem?
    var afterReminder: ReminderItem?
    var fileTransactionID: UUID?
    var status: Status
    var message: String
    var canUndo: Bool { status == .completed && mutation.isReversible }
}

struct ProductivityGroupAction: Identifiable, Codable, Sendable {
    enum Execution: String, Codable, Sendable { case pending, executing, completed, failed }
    enum Rollback: String, Codable, Sendable { case notAttempted = "not attempted", succeeded, failed, unavailable }
    var id: UUID { planned.id }
    let planned: ProductivityPlannedAction
    var transactionID: UUID?
    var execution: Execution = .pending
    var rollback: Rollback = .notAttempted
    var error: String?
}

struct ProductivityHistoryGroup: Identifiable, Codable, Sendable {
    enum Status: String, Codable, Sendable { case approved, executing, completed, failed, rolledBack = "rolled back", partiallyRolledBack = "partially rolled back", undone, interrupted, cancelled }
    let id: UUID
    let plan: ProductivityPlan
    var timestamp = Date()
    var actions: [ProductivityGroupAction]
    var status: Status
    var message: String
    var canUndo: Bool {
        [.completed, .failed, .partiallyRolledBack].contains(status) && actions.contains {
            $0.execution == .completed && $0.rollback != .succeeded && $0.planned.mutation?.isReversible == true
        }
    }
}

enum ProductivityFormatting {
    static func formatter(timeZoneID: String?) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.timeZone = timeZoneID.flatMap(TimeZone.init(identifier:)) ?? .current
        return formatter
    }
    static func dateRange(_ start: Date, _ end: Date, allDay: Bool, timeZoneID: String) -> String {
        let formatter = formatter(timeZoneID: timeZoneID)
        return allDay ? "All day \(formatter.string(from: start))" : "\(formatter.string(from: start)) – \(formatter.string(from: end)) · \(timeZoneID)"
    }
    static func reminderDue(_ due: Date?, dateOnly: Bool, timeZoneID: String?) -> String {
        guard let due else { return "No due date" }
        let formatter = formatter(timeZoneID: timeZoneID)
        if dateOnly { formatter.timeStyle = .none }
        return formatter.string(from: due) + (dateOnly ? " · date only" : " · \(timeZoneID ?? TimeZone.current.identifier)")
    }
    static func eventChanges(_ value: CalendarEventChanges, timeZoneID: String) -> String {
        var parts: [String] = []
        if let title = value.title { parts.append("title: \(title)") }
        if let start = value.startDate { parts.append("start: \(formatter(timeZoneID: timeZoneID).string(from: start))") }
        if let end = value.endDate { parts.append("end: \(formatter(timeZoneID: timeZoneID).string(from: end))") }
        if let zone = value.timeZoneIdentifier { parts.append("timezone: \(zone)") }
        if let calendar = value.calendarName { parts.append("calendar: \(calendar)") }
        return parts.joined(separator: " · ")
    }
    static func reminderChanges(_ value: ReminderChanges) -> String {
        var parts: [String] = []
        if let completed = value.completed { parts.append(completed ? "mark complete" : "mark incomplete") }
        if let title = value.title { parts.append("title: \(title)") }
        if value.changesDueDate { parts.append(reminderDue(value.dueDate, dateOnly: value.dueIsDateOnly ?? false, timeZoneID: value.timeZoneIdentifier)) }
        if let list = value.listName { parts.append("list: \(list)") }
        if let priority = value.priority { parts.append("priority: \(priority)") }
        return parts.joined(separator: " · ")
    }
}
