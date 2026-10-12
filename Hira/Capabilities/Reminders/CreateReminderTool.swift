import FoundationModels

struct CreateReminderTool: Tool {
    let name = "createReminder"
    let description = "Propose one reminder. Use dueISO8601 for an exact time or dueDateOnly YYYY-MM-DD for a date-only due date."
    let runtime: ProductivityRuntime
    @Generable struct Arguments {
        var title: String
        var dueISO8601: String?
        var dueDateOnly: String?
        var timeZoneIdentifier: String?
        var listName: String?
        var notes: String?
        var priority: Int?
    }
    func call(arguments: Arguments) async throws -> String {
        let due = try ProductivityToolSupport.due(timestamp: arguments.dueISO8601, dateOnly: arguments.dueDateOnly, timeZoneID: arguments.timeZoneIdentifier)
        let draft = ReminderDraft(title: arguments.title, dueDate: due.0, dueIsDateOnly: due.1,
            timeZoneIdentifier: due.2, listName: arguments.listName ?? "", notes: arguments.notes,
            priority: arguments.priority ?? 0)
        return await runtime.propose(title: "Create Reminder", summary: "Review the exact due value and reminder list.", mutations: [.createReminder(draft)])
    }
}
