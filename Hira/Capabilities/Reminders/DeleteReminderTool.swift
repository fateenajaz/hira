import FoundationModels

struct DeleteReminderTool: Tool {
    let name = "deleteReminder"
    let description = "Propose destructive deletion of one resolved reminder using an opaque Hira handle."
    let runtime: ProductivityRuntime
    @Generable struct Arguments { var handle: String }
    func call(arguments: Arguments) async throws -> String {
        await runtime.propose(title: "Delete Reminder", summary: "Destructive deletion with best-effort recreation available in History.", mutations: [.deleteReminder(handle: arguments.handle)])
    }
}
