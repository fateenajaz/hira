import CryptoKit
import Foundation

enum UIAgentLimits {
    static let maximumSteps = 12
    static let sessionTimeout: TimeInterval = 5 * 60
    static let maximumTraceEntries = 12
    static let repeatedUnchangedActionLimit = 3
}

enum ControlTaskStatus: String, Codable, Sendable, Equatable {
    case idle, preparing, observing, reasoning, awaitingApproval, acting, verifying
    case completed, cancelled, failed, blocked, needsUserInput, stepLimitReached

    var isTerminal: Bool {
        switch self {
        case .completed, .cancelled, .failed, .blocked, .needsUserInput, .stepLimitReached: true
        default: false
        }
    }
}

struct UIObservedElement: Identifiable, Sendable, Equatable {
    let id: String
    let role: String
    let subrole: String?
    let title: String?
    let elementDescription: String?
    let value: String?
    let enabled: Bool
    let focused: Bool
    let actions: [ControlElementAction]
    let depth: Int

    var semanticName: String { title ?? elementDescription ?? role }
}

struct UIObservation: Identifiable, Sendable, Equatable {
    let id: UUID
    let taskID: UUID
    let targetApplication: String
    let bundleIdentifier: String
    let processIdentifier: Int32?
    let windowTitle: String?
    let focusedElementSummary: String?
    let elements: [UIObservedElement]
    let truncated: Bool
    let timestamp: Date

    var fingerprint: String {
        var input = [windowTitle ?? "", focusedElementSummary ?? "", truncated ? "1" : "0"]
        input += elements.prefix(HiraControlConfiguration.maximumElements).map {
            [$0.role, $0.title ?? "", $0.value ?? "", $0.enabled ? "1" : "0", $0.focused ? "1" : "0",
             $0.actions.map(\.rawValue).joined(separator: ",")].joined(separator: "|")
        }
        let digest = SHA256.hash(data: Data(input.joined(separator: "\n").utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    func compactDescription() -> String {
        let rows = elements.map {
            let title = ModelContextLimits.boundedText($0.semanticName, limit: 160)
                .replacingOccurrences(of: "|", with: " ").replacingOccurrences(of: "\n", with: " ")
            let value = $0.value.map { ModelContextLimits.boundedText($0, limit: 200)
                .replacingOccurrences(of: "|", with: " ").replacingOccurrences(of: "\n", with: " ") } ?? ""
            return "handle=\($0.id)|role=\($0.role)|title=\(title)|value=\(value)|enabled=\($0.enabled)|focused=\($0.focused)|actions=\($0.actions.map(\.rawValue).joined(separator: ","))"
        }
        return "observation=\(id.uuidString)|application=\(targetApplication)|controls=\(rows.count)|truncated=\(truncated)\n" + rows.joined(separator: "\n")
    }

    func agentDescription() -> String {
        func safe(_ value: String?, limit: Int) -> String {
            ModelContextLimits.boundedText(value ?? "", limit: limit)
                .replacingOccurrences(of: "|", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
        }
        let actionable = elements.filter { !$0.actions.isEmpty }.prefix(80).map {
            "handle=\($0.id)|role=\($0.role)|title=\(safe($0.semanticName, limit: 160))|value=\(safe($0.value, limit: 200))|enabled=\($0.enabled)|focused=\($0.focused)|actions=\($0.actions.map(\.rawValue).joined(separator: ","))"
        }
        let context = elements.filter { $0.actions.isEmpty }.prefix(30).map {
            "role=\($0.role)|title=\(safe($0.semanticName, limit: 120))|value=\(safe($0.value, limit: 120))"
        }
        return """
        observation=\(id.uuidString)|application=\(targetApplication)|window=\(safe(windowTitle, limit: 160))|truncated=\(truncated)
        Actionable controls (runtime fields are authoritative):
        \(actionable.joined(separator: "\n"))
        Read-only visible context:
        \(context.joined(separator: "\n"))
        """
    }
}

struct UIAgentAction: Sendable, Equatable {
    let observationID: UUID
    let kind: UIControlActionDescriptor.Kind
    let handle: String
    let text: String?
    let reason: String
}

enum UIAgentDecision: Sendable, Equatable {
    case action(UIAgentAction)
    case visualFallback(reason: String)
    case done(summary: String)
    case needsUser(question: String)
    case blocked(explanation: String)
}

struct UIAgentStepContext: Sendable, Equatable {
    let userGoal: String
    let targetApplication: String
    let observation: UIObservation
    let previousStepResult: String?
    let stepNumber: Int
    let maximumSteps: Int
}

struct ControlTaskTraceEntry: Identifiable, Sendable, Equatable {
    let id: UUID
    let step: Int
    let summary: String
    let succeeded: Bool
    let stateChanged: Bool?

    init(step: Int, summary: String, succeeded: Bool, stateChanged: Bool? = nil) {
        id = UUID()
        self.step = step
        self.summary = String(summary.prefix(240))
        self.succeeded = succeeded
        self.stateChanged = stateChanged
    }
}
 
struct ControlTaskSession: Identifiable, Sendable, Equatable {
    let id: UUID
    let userRequest: String
    let targetApplication: ApplicationItem
    let startTime: Date
    var currentStep: Int
    let maximumSteps: Int
    var status: ControlTaskStatus
    var latestObservationID: UUID?
    let allowedControlScope: Set<UIControlActionDescriptor.Kind>
    let allowsVisualFallback: Bool
    var isCancelled: Bool
    var trace: [ControlTaskTraceEntry]
}

struct ControlTaskApproval: Identifiable, Sendable, Equatable {
    let id: UUID
    let taskID: UUID
    let applicationName: String
    let userRequest: String
}

struct UIActionApproval: Identifiable, Sendable, Equatable {
    let id: UUID
    let taskID: UUID
    let applicationName: String
    let actionSummary: String
    let reason: String
}

struct UITaskResult: Sendable, Equatable {
    let status: ControlTaskStatus
    let actionCount: Int
    let targetApplication: String
    let summary: String
    let hadExternalEffectRisk: Bool
}

struct UITaskHistoryRecord: Identifiable, Codable, Sendable, Equatable {
    let id: UUID
    let timestamp: Date
    let targetApplication: String
    let request: String
    let status: String
    let actionCount: Int
    let actionSummaries: [String]
    let hadExternalEffectRisk: Bool
}
