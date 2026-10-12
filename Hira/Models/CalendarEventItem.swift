import Foundation

struct CalendarEventItem: Identifiable, Codable, Sendable, Equatable {
    var id: String { eventIdentifier }
    let eventIdentifier: String
    let title: String
    let startDate: Date
    let endDate: Date
    let isAllDay: Bool
    let timeZoneIdentifier: String
    let calendarName: String
    let location: String?
    let notes: String?
    let hasRecurrence: Bool
    let alarmOffsets: [TimeInterval]
    let lastModifiedDate: Date?

    func contentMatches(_ other: CalendarEventItem) -> Bool {
        eventIdentifier == other.eventIdentifier && title == other.title && startDate == other.startDate
            && endDate == other.endDate && isAllDay == other.isAllDay && timeZoneIdentifier == other.timeZoneIdentifier && calendarName == other.calendarName
            && location == other.location && notes == other.notes && hasRecurrence == other.hasRecurrence
            && alarmOffsets == other.alarmOffsets && lastModifiedDate == other.lastModifiedDate
    }
}

struct CalendarEventDraft: Codable, Sendable, Equatable {
    let title: String
    let startDate: Date
    let endDate: Date
    let isAllDay: Bool
    let calendarName: String
    let location: String?
    let notes: String?
    let alarmOffsets: [TimeInterval]
    let timeZoneIdentifier: String
    let usedDefaultDuration: Bool
}

struct CalendarEventChanges: Codable, Sendable, Equatable {
    var title: String?
    var startDate: Date?
    var endDate: Date?
    var isAllDay: Bool?
    var timeZoneIdentifier: String?
    var calendarName: String?
    var location: String?
    var notes: String?

    var isEmpty: Bool {
        title == nil && startDate == nil && endDate == nil && isAllDay == nil && timeZoneIdentifier == nil
            && calendarName == nil && location == nil && notes == nil
    }
}
