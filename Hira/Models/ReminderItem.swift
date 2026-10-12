import Foundation

struct ReminderItem: Identifiable, Codable, Sendable, Equatable {
    var id: String { reminderIdentifier }
    let reminderIdentifier: String
    let title: String
    let dueDate: Date?
    let dueIsDateOnly: Bool
    let timeZoneIdentifier: String?
    let isCompleted: Bool
    let completionDate: Date?
    let priority: Int
    let listName: String
    let notes: String?
    let hasRecurrence: Bool
    let lastModifiedDate: Date?

    func contentMatches(_ other: ReminderItem) -> Bool {
        reminderIdentifier == other.reminderIdentifier && title == other.title && dueDate == other.dueDate
            && dueIsDateOnly == other.dueIsDateOnly && timeZoneIdentifier == other.timeZoneIdentifier
            && isCompleted == other.isCompleted && completionDate == other.completionDate
            && priority == other.priority && listName == other.listName && notes == other.notes
            && hasRecurrence == other.hasRecurrence && lastModifiedDate == other.lastModifiedDate
    }
}

struct ReminderDraft: Codable, Sendable, Equatable {
    let title: String
    let dueDate: Date?
    let dueIsDateOnly: Bool
    let timeZoneIdentifier: String?
    let listName: String
    let notes: String?
    let priority: Int
}

struct ReminderChanges: Codable, Sendable, Equatable {
    var title: String?
    var dueDate: Date?
    var changesDueDate = false
    var dueIsDateOnly: Bool?
    var timeZoneIdentifier: String?
    var listName: String?
    var notes: String?
    var priority: Int?
    var completed: Bool?

    var isEmpty: Bool {
        title == nil && !changesDueDate && dueIsDateOnly == nil && timeZoneIdentifier == nil
            && listName == nil && notes == nil && priority == nil && completed == nil
    }
}
