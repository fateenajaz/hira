import Foundation
import FoundationModels

struct ProposeProductivityPlanTool: Tool {
    let name = "proposeProductivityPlan"
    let description = "Propose one ordered, reviewed plan combining folder, Calendar, Reminders, app, web, and registered Shortcut actions. Use once for multi-action or cross-domain requests."
    let runtime: ProductivityRuntime

    @Generable enum Kind: String {
        case createFolder, createEvent, updateEvent, deleteEvent
        case createReminder, updateReminder, completeReminder, deleteReminder
        case launchApplication, activateApplication, openResource, openURL, runShortcut
        case pressUI, setUIText, focusUI
    }
    @Generable struct Step {
        var kind: Kind
        var path: String?
        var handle: String?
        var title: String?
        var startISO8601: String?
        var endISO8601: String?
        var timeZoneIdentifier: String?
        var allDay: Bool?
        var calendarOrListName: String?
        var location: String?
        var notes: String?
        var dueISO8601: String?
        var dueDateOnly: String?
        var clearDueDate: Bool?
        var priority: Int?
        var completed: Bool?
        var applicationHandle: String?
        var address: String?
        var textInput: String?

        func mutation() throws -> ProductivityMutation {
            switch kind {
            case .createFolder:
                guard let path else { throw EventKitServiceError.invalidValues }
                return .createFolder(path: path)
            case .createEvent:
                guard let title, let startISO8601, let timeZoneIdentifier else { throw EventKitServiceError.invalidValues }
                let start = try ProductivityToolSupport.date(startISO8601, field: "Start")
                let suppliedEnd = try ProductivityToolSupport.optionalDate(endISO8601, field: "End")
                return .createEvent(CalendarEventDraft(title: title, startDate: start,
                    endDate: suppliedEnd ?? start.addingTimeInterval(3_600), isAllDay: allDay ?? false,
                    calendarName: calendarOrListName ?? "", location: location, notes: notes,
                    alarmOffsets: [], timeZoneIdentifier: timeZoneIdentifier, usedDefaultDuration: suppliedEnd == nil))
            case .updateEvent:
                guard let handle else { throw EventKitServiceError.invalidValues }
                return .updateEvent(handle: handle, changes: CalendarEventChanges(title: title,
                    startDate: try ProductivityToolSupport.optionalDate(startISO8601, field: "Start"),
                    endDate: try ProductivityToolSupport.optionalDate(endISO8601, field: "End"),
                    isAllDay: allDay, timeZoneIdentifier: timeZoneIdentifier, calendarName: calendarOrListName,
                    location: location, notes: notes))
            case .deleteEvent:
                guard let handle else { throw EventKitServiceError.invalidValues }
                return .deleteEvent(handle: handle)
            case .createReminder:
                guard let title else { throw EventKitServiceError.invalidValues }
                let due = try ProductivityToolSupport.due(timestamp: dueISO8601, dateOnly: dueDateOnly, timeZoneID: timeZoneIdentifier)
                return .createReminder(ReminderDraft(title: title, dueDate: due.0, dueIsDateOnly: due.1,
                    timeZoneIdentifier: due.2, listName: calendarOrListName ?? "", notes: notes, priority: priority ?? 0))
            case .updateReminder:
                guard let handle else { throw EventKitServiceError.invalidValues }
                let due = try ProductivityToolSupport.due(timestamp: dueISO8601, dateOnly: dueDateOnly, timeZoneID: timeZoneIdentifier)
                return .updateReminder(handle: handle, changes: ReminderChanges(title: title, dueDate: due.0,
                    changesDueDate: clearDueDate == true || due.0 != nil, dueIsDateOnly: due.0 == nil ? nil : due.1,
                    timeZoneIdentifier: due.2, listName: calendarOrListName, notes: notes, priority: priority, completed: nil))
            case .completeReminder:
                guard let handle, let completed else { throw EventKitServiceError.invalidValues }
                return .updateReminder(handle: handle, changes: ReminderChanges(completed: completed))
            case .deleteReminder:
                guard let handle else { throw EventKitServiceError.invalidValues }
                return .deleteReminder(handle: handle)
            case .launchApplication:
                guard let applicationHandle else { throw EventKitServiceError.invalidValues }
                return .launchApplication(handle: applicationHandle)
            case .activateApplication:
                guard let applicationHandle else { throw EventKitServiceError.invalidValues }
                return .activateApplication(handle: applicationHandle)
            case .openResource:
                guard let path else { throw EventKitServiceError.invalidValues }
                return .openResource(path: path, applicationHandle: applicationHandle)
            case .openURL:
                guard let address else { throw EventKitServiceError.invalidValues }
                return .openURL(address)
            case .runShortcut:
                guard let handle else { throw EventKitServiceError.invalidValues }
                return .runShortcut(handle: handle, textInput: textInput)
            case .pressUI:
                guard let handle else { throw EventKitServiceError.invalidValues }
                return .pressUI(handle: handle)
            case .setUIText:
                guard let handle, let textInput else { throw EventKitServiceError.invalidValues }
                return .setUIText(handle: handle, value: textInput)
            case .focusUI:
                guard let handle else { throw EventKitServiceError.invalidValues }
                return .focusUI(handle: handle)
            }
        }
    }
    @Generable struct Arguments {
        var title: String
        var summary: String
        var actions: [Step]
    }
    func call(arguments: Arguments) async throws -> String {
        await runtime.propose(title: arguments.title, summary: arguments.summary,
            mutations: try arguments.actions.map { try $0.mutation() })
    }
}
