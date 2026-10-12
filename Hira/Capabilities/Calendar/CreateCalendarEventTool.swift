import Foundation
import FoundationModels

struct CreateCalendarEventTool: Tool {
    let name = "createCalendarEvent"
    let description = "Propose one calendar event for native review. If end is omitted, Hira visibly uses a deterministic one-hour duration."
    let runtime: ProductivityRuntime
    @Generable struct Arguments {
        var title: String
        var startISO8601: String
        var endISO8601: String?
        var timeZoneIdentifier: String
        var allDay: Bool
        var calendarName: String?
        var location: String?
        var notes: String?
    }
    func call(arguments: Arguments) async throws -> String {
        let start = try ProductivityToolSupport.date(arguments.startISO8601, field: "Start")
        let suppliedEnd = try ProductivityToolSupport.optionalDate(arguments.endISO8601, field: "End")
        let draft = CalendarEventDraft(title: arguments.title, startDate: start,
            endDate: suppliedEnd ?? start.addingTimeInterval(3_600), isAllDay: arguments.allDay,
            calendarName: arguments.calendarName ?? "", location: arguments.location, notes: arguments.notes,
            alarmOffsets: [], timeZoneIdentifier: arguments.timeZoneIdentifier, usedDefaultDuration: suppliedEnd == nil)
        return await runtime.propose(title: "Create Calendar Event", summary: "Review the exact resolved date, time, timezone, and calendar.", mutations: [.createEvent(draft)])
    }
}
