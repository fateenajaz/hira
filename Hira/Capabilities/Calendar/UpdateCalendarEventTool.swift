import FoundationModels

struct UpdateCalendarEventTool: Tool {
    let name = "updateCalendarEvent"
    let description = "Propose an update to one non-recurring event using an opaque handle from findCalendarEvents."
    let runtime: ProductivityRuntime
    @Generable struct Arguments {
        var handle: String
        var title: String?
        var startISO8601: String?
        var endISO8601: String?
        var timeZoneIdentifier: String?
        var allDay: Bool?
        var calendarName: String?
        var location: String?
        var notes: String?
    }
    func call(arguments: Arguments) async throws -> String {
        let changes = CalendarEventChanges(title: arguments.title,
            startDate: try ProductivityToolSupport.optionalDate(arguments.startISO8601, field: "Start"),
            endDate: try ProductivityToolSupport.optionalDate(arguments.endISO8601, field: "End"),
            isAllDay: arguments.allDay, timeZoneIdentifier: arguments.timeZoneIdentifier,
            calendarName: arguments.calendarName, location: arguments.location, notes: arguments.notes)
        return await runtime.propose(title: "Update Calendar Event", summary: "Update one resolved non-recurring event.", mutations: [.updateEvent(handle: arguments.handle, changes: changes)])
    }
}
