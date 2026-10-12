#if DEBUG
import Foundation
import Observation

struct EndToEndTaskTraceEvent: Identifiable, Sendable, Equatable {
    let id = UUID()
    let timestamp: Date
    let taskID: UUID
    let message: String
}

@MainActor @Observable
final class EndToEndTaskTrace {
    private(set) var events: [EndToEndTaskTraceEvent] = []
    private let maximumEvents = 500

    func begin(taskID: UUID, prompt: String) {
        append(taskID: taskID, "TASK RECEIVED · prompt: \(TaskHistoryPrivacy.redactedGoal(prompt))")
    }

    func append(taskID: UUID, _ message: String) {
        events.append(EndToEndTaskTraceEvent(timestamp: Date(), taskID: taskID,
            message: String(message.prefix(800))))
        if events.count > maximumEvents { events.removeFirst(events.count - maximumEvents) }
    }

    func events(for taskID: UUID?) -> [EndToEndTaskTraceEvent] {
        guard let taskID else { return events }
        return events.filter { $0.taskID == taskID }
    }
}
#endif
