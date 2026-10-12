import FoundationModels

struct FindCalendarEventsTool: Tool {
    let name = "findCalendarEvents"
    let description = "Find up to 50 calendar events in one explicit ISO-8601 date range no longer than 366 days. Returns opaque short-lived Hira handles for follow-up changes."
    let runtime: ProductivityRuntime
    @Generable struct Arguments {
        var startISO8601: String
        var endISO8601: String
        var titleContains: String?
    }
    func call(arguments: Arguments) async throws -> String {
        try await runtime.findEvents(start: ProductivityToolSupport.date(arguments.startISO8601, field: "Start"),
            end: ProductivityToolSupport.date(arguments.endISO8601, field: "End"), titleContains: arguments.titleContains)
    }
}
