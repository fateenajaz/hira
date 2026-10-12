import FoundationModels

struct UpdateReminderTool: Tool {
    let name = "updateReminder"
    let description = "Propose an update to one reminder using an opaque handle returned by findReminders."
    let runtime: ProductivityRuntime
    @Generable struct Arguments {
        var handle: String
        var title: String?
        var dueISO8601: String?
        var dueDateOnly: String?
        var clearDueDate: Bool
        var timeZoneIdentifier: String?
        var listName: String?
        var notes: String?
        var priority: Int?
    }
    func call(arguments: Arguments) async throws -> String {
        guard !arguments.clearDueDate || (arguments.dueISO8601 == nil && arguments.dueDateOnly == nil) else { throw ProductivityToolError.conflictingDueDates }
        let due = try ProductivityToolSupport.due(timestamp: arguments.dueISO8601, dateOnly: arguments.dueDateOnly, timeZoneID: arguments.timeZoneIdentifier)
        let changes = ReminderChanges(title: arguments.title, dueDate: due.0,
            changesDueDate: arguments.clearDueDate || due.0 != nil, dueIsDateOnly: due.0 == nil ? nil : due.1,
            timeZoneIdentifier: due.2, listName: arguments.listName, notes: arguments.notes,
            priority: arguments.priority, completed: nil)
        return await runtime.propose(title: "Update Reminder", summary: "Update one resolved reminder.", mutations: [.updateReminder(handle: arguments.handle, changes: changes)])
    }
}
