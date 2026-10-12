import FoundationModels

struct DeleteCalendarEventTool: Tool {
    let name = "deleteCalendarEvent"
    let description = "Propose destructive deletion of one resolved non-recurring event using an opaque Hira handle."
    let runtime: ProductivityRuntime
    @Generable struct Arguments { var handle: String }
    func call(arguments: Arguments) async throws -> String {
        await runtime.propose(title: "Delete Calendar Event", summary: "Destructive deletion with best-effort recreation available in History.", mutations: [.deleteEvent(handle: arguments.handle)])
    }
}
