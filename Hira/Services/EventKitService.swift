import EventKit
import Foundation

enum EventKitAuthorizationState: String, Codable, Sendable {
    case notDetermined, restricted, denied, writeOnly, fullAccess
    var canReadWrite: Bool { self == .fullAccess }
}

enum ReminderQueryState: String, Codable, Sendable { case incomplete, completed, all }

enum EventKitServiceError: LocalizedError {
    case calendarAccessRequired, reminderAccessRequired, noWritableCalendar, noWritableReminderList
    case ambiguousCalendar, ambiguousMatch, itemMissing, itemChanged, recurringMutationUnsupported, invalidValues, saveFailed
    var errorDescription: String? {
        switch self {
        case .calendarAccessRequired: "Full Calendar access is required."
        case .reminderAccessRequired: "Full Reminders access is required."
        case .noWritableCalendar: "No matching writable calendar is available."
        case .noWritableReminderList: "No matching writable reminder list is available."
        case .ambiguousCalendar: "More than one writable calendar or list has that name. Choose a unique name."
        case .ambiguousMatch: "Multiple items matched. Narrow the query until exactly one candidate remains."
        case .itemMissing: "The selected item no longer exists. Query it again."
        case .itemChanged: "The selected item changed outside Hira. Query it again before modifying it."
        case .recurringMutationUnsupported: "Hira v0.5 does not modify recurring events or reminders."
        case .invalidValues: "The proposed title, time range, due date, or priority is invalid."
        case .saveFailed: "EventKit could not save the requested change."
        }
    }
}

@MainActor
protocol EventKitServicing: AnyObject {
    func authorizationStatus(for entity: EKEntityType) -> EventKitAuthorizationState
    func requestCalendarAccess() async -> EventKitAuthorizationState
    func requestReminderAccess() async -> EventKitAuthorizationState
    func writableCalendarNames() -> [String]
    func writableReminderListNames() -> [String]
    func resolveCalendarName(_ preferred: String?) throws -> String
    func resolveReminderListName(_ preferred: String?) throws -> String
    func fetchEvents(start: Date, end: Date, limit: Int) throws -> [CalendarEventItem]
    func fetchReminders(start: Date?, end: Date?, state: ReminderQueryState, listName: String?, limit: Int) async throws -> [ReminderItem]
    func createEvent(_ draft: CalendarEventDraft) throws -> CalendarEventItem
    func updateEvent(expected: CalendarEventItem, changes: CalendarEventChanges) throws -> CalendarEventItem
    func deleteEvent(expected: CalendarEventItem) throws
    func restoreEvent(_ snapshot: CalendarEventItem) throws -> CalendarEventItem
    func restoreEventUpdate(expectedCurrent: CalendarEventItem, to snapshot: CalendarEventItem) throws -> CalendarEventItem
    func createReminder(_ draft: ReminderDraft) throws -> ReminderItem
    func updateReminder(expected: ReminderItem, changes: ReminderChanges) throws -> ReminderItem
    func deleteReminder(expected: ReminderItem) throws
    func restoreReminder(_ snapshot: ReminderItem) throws -> ReminderItem
    func restoreReminderUpdate(expectedCurrent: ReminderItem, to snapshot: ReminderItem) throws -> ReminderItem
}

/// Owns the long-lived EKEventStore. No EventKit object crosses this boundary.
@MainActor
final class EventKitService: EventKitServicing {
    private let store: EKEventStore
    init(store: EKEventStore = EKEventStore()) { self.store = store }

    func authorizationStatus(for entity: EKEntityType) -> EventKitAuthorizationState {
        switch EKEventStore.authorizationStatus(for: entity) {
        case .notDetermined: .notDetermined
        case .restricted: .restricted
        case .denied: .denied
        case .writeOnly: .writeOnly
        case .fullAccess: .fullAccess
        @unknown default: .denied
        }
    }

    func requestCalendarAccess() async -> EventKitAuthorizationState {
        guard authorizationStatus(for: .event) == .notDetermined else { return authorizationStatus(for: .event) }
        _ = try? await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Bool, Error>) in
            store.requestFullAccessToEvents { granted, error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: granted) }
            }
        }
        return authorizationStatus(for: .event)
    }

    func requestReminderAccess() async -> EventKitAuthorizationState {
        guard authorizationStatus(for: .reminder) == .notDetermined else { return authorizationStatus(for: .reminder) }
        _ = try? await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Bool, Error>) in
            store.requestFullAccessToReminders { granted, error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: granted) }
            }
        }
        return authorizationStatus(for: .reminder)
    }

    func writableCalendarNames() -> [String] {
        store.calendars(for: .event).filter(\.allowsContentModifications).map(\.title).sorted()
    }
    func writableReminderListNames() -> [String] {
        store.calendars(for: .reminder).filter(\.allowsContentModifications).map(\.title).sorted()
    }
    func resolveCalendarName(_ preferred: String?) throws -> String {
        guard let result = try calendar(entity: .event, preferred: preferred) else { throw EventKitServiceError.noWritableCalendar }
        return result.title
    }
    func resolveReminderListName(_ preferred: String?) throws -> String {
        guard let result = try calendar(entity: .reminder, preferred: preferred) else { throw EventKitServiceError.noWritableReminderList }
        return result.title
    }

    func fetchEvents(start: Date, end: Date, limit: Int) throws -> [CalendarEventItem] {
        guard authorizationStatus(for: .event).canReadWrite else { throw EventKitServiceError.calendarAccessRequired }
        guard start < end else { throw EventKitServiceError.invalidValues }
        return store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: nil))
            .sorted { $0.startDate < $1.startDate }.prefix(max(0, limit)).map(Self.eventItem)
    }

    func fetchReminders(start: Date?, end: Date?, state: ReminderQueryState, listName: String?, limit: Int) async throws -> [ReminderItem] {
        guard authorizationStatus(for: .reminder).canReadWrite else { throw EventKitServiceError.reminderAccessRequired }
        let calendars = try reminderCalendars(named: listName)
        let predicate: NSPredicate
        switch state {
        case .incomplete:
            predicate = store.predicateForIncompleteReminders(withDueDateStarting: start, ending: end, calendars: calendars)
        case .completed:
            predicate = store.predicateForCompletedReminders(withCompletionDateStarting: start, ending: end, calendars: calendars)
        case .all:
            predicate = store.predicateForReminders(in: calendars)
        }
        let reminders: [ReminderItem] = await withCheckedContinuation { continuation in
            store.fetchReminders(matching: predicate) { values in
                continuation.resume(returning: (values ?? []).map(Self.reminderItem))
            }
        }
        return reminders.lazy.filter { item in
            guard state == .all, start != nil || end != nil else { return true }
            guard let due = item.dueDate else { return false }
            return (start == nil || due >= start!) && (end == nil || due < end!)
        }.sorted { ($0.dueDate ?? .distantFuture) < ($1.dueDate ?? .distantFuture) }.prefix(max(0, limit)).map { $0 }
    }

    func createEvent(_ draft: CalendarEventDraft) throws -> CalendarEventItem {
        try validate(draft)
        let event = EKEvent(eventStore: store)
        event.title = draft.title
        event.startDate = draft.startDate
        event.endDate = draft.endDate
        event.isAllDay = draft.isAllDay
        event.timeZone = TimeZone(identifier: draft.timeZoneIdentifier)
        event.calendar = try requiredCalendar(entity: .event, preferred: draft.calendarName)
        event.location = draft.location
        event.notes = draft.notes
        event.alarms = draft.alarmOffsets.map(EKAlarm.init(relativeOffset:))
        try store.save(event, span: .thisEvent, commit: true)
        return Self.eventItem(event)
    }

    func updateEvent(expected: CalendarEventItem, changes: CalendarEventChanges) throws -> CalendarEventItem {
        let event = try currentEvent(matching: expected)
        guard !expected.hasRecurrence else { throw EventKitServiceError.recurringMutationUnsupported }
        if let title = changes.title { event.title = title }
        if let start = changes.startDate { event.startDate = start }
        if let end = changes.endDate { event.endDate = end }
        if let allDay = changes.isAllDay { event.isAllDay = allDay }
        if let zone = changes.timeZoneIdentifier {
            guard let timeZone = TimeZone(identifier: zone) else { throw EventKitServiceError.invalidValues }
            event.timeZone = timeZone
        }
        if let calendar = changes.calendarName { event.calendar = try requiredCalendar(entity: .event, preferred: calendar) }
        if let location = changes.location { event.location = location }
        if let notes = changes.notes { event.notes = notes }
        guard !event.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, event.startDate < event.endDate else { throw EventKitServiceError.invalidValues }
        try store.save(event, span: .thisEvent, commit: true)
        return Self.eventItem(event)
    }

    func deleteEvent(expected: CalendarEventItem) throws {
        let event = try currentEvent(matching: expected)
        guard !expected.hasRecurrence else { throw EventKitServiceError.recurringMutationUnsupported }
        try store.remove(event, span: .thisEvent, commit: true)
    }

    func restoreEvent(_ snapshot: CalendarEventItem) throws -> CalendarEventItem {
        try createEvent(CalendarEventDraft(title: snapshot.title, startDate: snapshot.startDate, endDate: snapshot.endDate,
            isAllDay: snapshot.isAllDay, calendarName: snapshot.calendarName, location: snapshot.location,
            notes: snapshot.notes, alarmOffsets: snapshot.alarmOffsets,
            timeZoneIdentifier: snapshot.timeZoneIdentifier, usedDefaultDuration: false))
    }

    func restoreEventUpdate(expectedCurrent: CalendarEventItem, to snapshot: CalendarEventItem) throws -> CalendarEventItem {
        let event = try currentEvent(matching: expectedCurrent)
        guard !snapshot.hasRecurrence else { throw EventKitServiceError.recurringMutationUnsupported }
        event.title = snapshot.title
        event.startDate = snapshot.startDate
        event.endDate = snapshot.endDate
        event.isAllDay = snapshot.isAllDay
        event.timeZone = TimeZone(identifier: snapshot.timeZoneIdentifier)
        event.calendar = try requiredCalendar(entity: .event, preferred: snapshot.calendarName)
        event.location = snapshot.location
        event.notes = snapshot.notes
        event.alarms = snapshot.alarmOffsets.map(EKAlarm.init(relativeOffset:))
        try store.save(event, span: .thisEvent, commit: true)
        return Self.eventItem(event)
    }

    func createReminder(_ draft: ReminderDraft) throws -> ReminderItem {
        try validate(draft)
        let reminder = EKReminder(eventStore: store)
        reminder.title = draft.title
        reminder.calendar = try requiredCalendar(entity: .reminder, preferred: draft.listName)
        reminder.notes = draft.notes
        reminder.priority = draft.priority
        reminder.dueDateComponents = dueComponents(date: draft.dueDate, dateOnly: draft.dueIsDateOnly, timeZoneID: draft.timeZoneIdentifier)
        try store.save(reminder, commit: true)
        return Self.reminderItem(reminder)
    }

    func updateReminder(expected: ReminderItem, changes: ReminderChanges) throws -> ReminderItem {
        let reminder = try currentReminder(matching: expected)
        guard !expected.hasRecurrence else { throw EventKitServiceError.recurringMutationUnsupported }
        if let title = changes.title { reminder.title = title }
        if changes.changesDueDate { reminder.dueDateComponents = dueComponents(date: changes.dueDate, dateOnly: changes.dueIsDateOnly ?? false, timeZoneID: changes.timeZoneIdentifier) }
        if let list = changes.listName { reminder.calendar = try requiredCalendar(entity: .reminder, preferred: list) }
        if let notes = changes.notes { reminder.notes = notes }
        if let priority = changes.priority { reminder.priority = priority }
        if let completed = changes.completed { reminder.isCompleted = completed }
        guard !reminder.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, (0...9).contains(reminder.priority) else { throw EventKitServiceError.invalidValues }
        try store.save(reminder, commit: true)
        return Self.reminderItem(reminder)
    }

    func deleteReminder(expected: ReminderItem) throws {
        let reminder = try currentReminder(matching: expected)
        guard !expected.hasRecurrence else { throw EventKitServiceError.recurringMutationUnsupported }
        try store.remove(reminder, commit: true)
    }

    func restoreReminder(_ snapshot: ReminderItem) throws -> ReminderItem {
        let recreated = try createReminder(ReminderDraft(title: snapshot.title, dueDate: snapshot.dueDate,
            dueIsDateOnly: snapshot.dueIsDateOnly, timeZoneIdentifier: snapshot.timeZoneIdentifier,
            listName: snapshot.listName, notes: snapshot.notes, priority: snapshot.priority))
        guard snapshot.isCompleted else { return recreated }
        return try updateReminder(expected: recreated, changes: ReminderChanges(completed: true))
    }

    func restoreReminderUpdate(expectedCurrent: ReminderItem, to snapshot: ReminderItem) throws -> ReminderItem {
        let reminder = try currentReminder(matching: expectedCurrent)
        guard !snapshot.hasRecurrence else { throw EventKitServiceError.recurringMutationUnsupported }
        reminder.title = snapshot.title
        reminder.calendar = try requiredCalendar(entity: .reminder, preferred: snapshot.listName)
        reminder.notes = snapshot.notes
        reminder.priority = snapshot.priority
        reminder.dueDateComponents = dueComponents(date: snapshot.dueDate, dateOnly: snapshot.dueIsDateOnly, timeZoneID: snapshot.timeZoneIdentifier)
        reminder.isCompleted = snapshot.isCompleted
        try store.save(reminder, commit: true)
        return Self.reminderItem(reminder)
    }

    private func calendar(entity: EKEntityType, preferred: String?) throws -> EKCalendar? {
        guard let preferred, !preferred.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return entity == .event ? store.defaultCalendarForNewEvents : store.defaultCalendarForNewReminders()
        }
        let matches = store.calendars(for: entity).filter { $0.allowsContentModifications && $0.title.caseInsensitiveCompare(preferred) == .orderedSame }
        guard matches.count <= 1 else { throw EventKitServiceError.ambiguousCalendar }
        return matches.first
    }
    private func requiredCalendar(entity: EKEntityType, preferred: String?) throws -> EKCalendar {
        guard let result = try calendar(entity: entity, preferred: preferred), result.allowsContentModifications else {
            throw entity == .event ? EventKitServiceError.noWritableCalendar : EventKitServiceError.noWritableReminderList
        }
        return result
    }
    private func reminderCalendars(named name: String?) throws -> [EKCalendar]? {
        guard let name, !name.isEmpty else { return nil }
        guard let selected = try calendar(entity: .reminder, preferred: name) else { throw EventKitServiceError.noWritableReminderList }
        return [selected]
    }
    private func currentEvent(matching expected: CalendarEventItem) throws -> EKEvent {
        guard let event = store.event(withIdentifier: expected.eventIdentifier) else { throw EventKitServiceError.itemMissing }
        guard Self.eventItem(event).contentMatches(expected) else { throw EventKitServiceError.itemChanged }
        return event
    }
    private func currentReminder(matching expected: ReminderItem) throws -> EKReminder {
        guard let reminder = store.calendarItem(withIdentifier: expected.reminderIdentifier) as? EKReminder else { throw EventKitServiceError.itemMissing }
        guard Self.reminderItem(reminder).contentMatches(expected) else { throw EventKitServiceError.itemChanged }
        return reminder
    }
    private func validate(_ draft: CalendarEventDraft) throws {
        guard !draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, draft.title.count <= 300,
              draft.startDate < draft.endDate, TimeZone(identifier: draft.timeZoneIdentifier) != nil else { throw EventKitServiceError.invalidValues }
    }
    private func validate(_ draft: ReminderDraft) throws {
        guard !draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, draft.title.count <= 300,
              (0...9).contains(draft.priority), draft.dueDate != nil || !draft.dueIsDateOnly else { throw EventKitServiceError.invalidValues }
    }
    private func dueComponents(date: Date?, dateOnly: Bool, timeZoneID: String?) -> DateComponents? {
        guard let date else { return nil }
        let zone = timeZoneID.flatMap(TimeZone.init(identifier:)) ?? .current
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        var components = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        components.calendar = calendar
        components.timeZone = dateOnly ? nil : zone
        if dateOnly { components.hour = nil; components.minute = nil }
        return components
    }
    private static func eventItem(_ event: EKEvent) -> CalendarEventItem {
        CalendarEventItem(eventIdentifier: event.eventIdentifier, title: event.title ?? "Untitled",
            startDate: event.startDate, endDate: event.endDate, isAllDay: event.isAllDay,
            timeZoneIdentifier: event.timeZone?.identifier ?? TimeZone.current.identifier,
            calendarName: event.calendar.title, location: event.location, notes: event.notes.map { String($0.prefix(1_000)) },
            hasRecurrence: !(event.recurrenceRules?.isEmpty ?? true),
            alarmOffsets: event.alarms?.map(\.relativeOffset) ?? [], lastModifiedDate: event.lastModifiedDate)
    }
    private static func reminderItem(_ reminder: EKReminder) -> ReminderItem {
        let components = reminder.dueDateComponents
        var calendar = components?.calendar ?? Calendar(identifier: .gregorian)
        calendar.timeZone = components?.timeZone ?? .current
        let due = components.flatMap { calendar.date(from: $0) }
        return ReminderItem(reminderIdentifier: reminder.calendarItemIdentifier, title: reminder.title ?? "Untitled",
            dueDate: due, dueIsDateOnly: components != nil && components?.hour == nil,
            timeZoneIdentifier: components?.timeZone?.identifier, isCompleted: reminder.isCompleted,
            completionDate: reminder.completionDate, priority: reminder.priority,
            listName: reminder.calendar.title, notes: reminder.notes.map { String($0.prefix(1_000)) },
            hasRecurrence: !(reminder.recurrenceRules?.isEmpty ?? true), lastModifiedDate: reminder.lastModifiedDate)
    }
}
