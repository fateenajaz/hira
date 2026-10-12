import FoundationModels

struct CompleteReminderTool: Tool {
    let name = "completeReminder"
    let description = "Propose marking one resolved reminder complete or incomplete."
    let runtime: ProductivityRuntime
    @Generable struct Arguments { var handle: String; var completed: Bool }
    func call(arguments: Arguments) async throws -> String {
        await runtime.propose(title: arguments.completed ? "Mark Reminder Complete" : "Mark Reminder Incomplete",
            summary: "Change completion state for one resolved reminder.",
            mutations: [.updateReminder(handle: arguments.handle, changes: ReminderChanges(completed: arguments.completed))])
    }
}
