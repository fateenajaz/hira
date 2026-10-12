import FoundationModels

struct FindRemindersTool: Tool {
    let name = "findReminders"
    let description = "Find up to 50 reminders with optional explicit date range, completion state, list, and title filter."
    let runtime: ProductivityRuntime
    @Generable enum State: String { case incomplete, completed, all }
    @Generable struct Arguments {
        var startISO8601: String?
        var endISO8601: String?
        var state: State
        var listName: String?
        var titleContains: String?
    }
    func call(arguments: Arguments) async throws -> String {
        try await runtime.findReminders(start: ProductivityToolSupport.optionalDate(arguments.startISO8601, field: "Start"),
            end: ProductivityToolSupport.optionalDate(arguments.endISO8601, field: "End"),
            state: ReminderQueryState(rawValue: arguments.state.rawValue)!, listName: arguments.listName,
            titleContains: arguments.titleContains)
    }
}
