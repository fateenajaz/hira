import Foundation

enum TaskDomain: String, Codable, Sendable, CaseIterable {
    case files, photos, calendar, reminders, applications, shortcuts, uiControl
}

enum TaskPlanStatus: String, Codable, Sendable {
    case draft, awaitingApproval, running, awaitingUser, awaitingHighRiskApproval
    case paused, completed, failed, cancelled, partiallyCompleted, interrupted

    var isTerminal: Bool {
        [.completed, .failed, .cancelled, .partiallyCompleted, .interrupted].contains(self)
    }
}

enum TaskStepStatus: String, Codable, Sendable {
    case pending, resolving, ready, running, completed, failed, skipped
    case rolledBack, rollbackFailed, blocked
}

enum TaskStepArguments: Codable, Sendable, Equatable {
    case none
    case fileQuery(String)
    case fileMutation(FileMutation)
    case photoScan(similar: Bool)
    case calendarQuery(start: Date, end: Date, titleContains: String?)
    case reminderQuery(start: Date?, end: Date?, titleContains: String?)
    case createReminder(ReminderDraft)
    case application(name: String, bundleIdentifier: String?)
    case openResource(path: String, applicationName: String?)
    case openURL(String)
    case shortcut(name: String, textInput: String?)
    case uiTask(applicationName: String, bundleIdentifier: String?, goal: String)
    case organize(FileOrganizeSpec)

    var containsSensitiveText: Bool {
        let text: String
        switch self {
        case .uiTask(_, _, let goal): text = goal
        case .shortcut(let name, let input): text = name + " " + (input ?? "")
        case .openURL(let address):
            if let components = URLComponents(string: address), components.user != nil || components.password != nil {
                return true
            }
            text = address
        default: return false
        }
        let lower = text.lowercased()
        return ["password", "passcode", "2fa", "one-time code", "otp", "credit card",
                "bank credential", "private key"].contains(where: lower.contains)
    }

    var externalEffectDescription: String? {
        let text: String
        switch self {
        case .uiTask(_, _, let goal): text = goal
        case .shortcut(let name, _): text = name
        default: return nil
        }
        let lower = text.lowercased()
        let terms = ["send", "submit", "post", "publish", "purchase", "pay", "transfer",
                     "install", "authorize", "grant", "sign out", "log out", "permanently delete"]
        return terms.first(where: lower.contains).map { "External effect: \($0)" }
    }

    var historySummary: String {
        switch self {
        case .none: "No arguments"
        case .fileQuery(let query): "File query: \(String(query.prefix(120)))"
        case .fileMutation(let mutation): mutation.summary
        case .photoScan(let similar): similar ? "Find similar photos" : "Find duplicate photos"
        case .calendarQuery: "Query a bounded Calendar range"
        case .reminderQuery: "Query bounded reminders"
        case .createReminder(let draft): "Create reminder “\(String(draft.title.prefix(120)))”"
        case .application(let name, _): "Application: \(String(name.prefix(120)))"
        case .openResource(let path, let app): "Open \(String(path.prefix(200)))\(app.map { " in \($0)" } ?? "")"
        case .openURL(let address): "Open reviewed web address \(Self.redactedAddress(address))"
        case .shortcut(let name, let input): "Run Shortcut “\(String(name.prefix(120)))”\(input == nil ? "" : " with redacted input")"
        case .uiTask(let app, _, _): "Perform bounded UI task in \(String(app.prefix(120)))"
        case .organize(let spec): String(spec.summary.prefix(240))
        }
    }

    func referencesResolvedResource(in keys: Set<String>) -> Bool {
        func references(_ value: String) -> Bool {
            keys.contains { value.contains("{{\($0)}}") }
        }
        switch self {
        case .fileQuery(let query), .openURL(let query):
            return references(query)
        case .fileMutation(let mutation):
            switch mutation {
            case .createFolder(let path): return references(path)
            case .copy(let source, let destination), .move(let source, let destination):
                return references(source) || references(destination)
            case .delete(let source, _): return references(source)
            }
        case .openResource(let path, _): return references(path)
        case .organize(let spec): return spec.sources.contains(where: references) || references(spec.destinationFolder)
        default: return false
        }
    }

    private static func redactedAddress(_ value: String) -> String {
        guard var components = URLComponents(string: value) else { return "invalid address" }
        components.query = nil
        components.fragment = nil
        components.user = nil
        components.password = nil
        return String((components.string ?? "reviewed address").prefix(300))
    }
}

struct TaskStep: Identifiable, Codable, Sendable, Equatable {
    var id = UUID()
    var order: Int
    let domain: TaskDomain
    let capabilityIdentifier: String
    var arguments: TaskStepArguments
    var risk: ActionRisk = .safe
    var dependencies: [UUID] = []
    var status: TaskStepStatus = .pending
    var resultSummary: String?
    var reversible: Bool = false
    var requiresConfirmation: Bool = false
    var externalEffect: String?
}

/// Where a task came from. A conversation answer never becomes a task at all.
enum TaskOrigin: String, Codable, Sendable, Equatable {
    /// One typed action from the fast path (no planner).
    case simpleAction
    /// A multi-step plan from TaskPlanner.
    case planned
}

struct TaskPlan: Identifiable, Codable, Sendable, Equatable {
    var id = UUID()
    /// Nil in records written before v1.3.1, which were planned tasks or simple actions alike.
    var origin: TaskOrigin?
    var title: String
    let userGoal: String
    var createdAt = Date()
    var status: TaskPlanStatus = .draft
    var steps: [TaskStep]
    var highestRisk: ActionRisk = .safe
    var currentStep: Int = 0
    var estimatedCapabilities: [String] = []
    var requiresUIControl = false
    var requiresVisualControl = false
    var revision = 0
    var finishedAt: Date?

    var completedCount: Int { steps.filter { $0.status == .completed }.count }
    var reviewSummary: String {
        steps.sorted(by: { $0.order < $1.order }).map {
            let action = "\($0.order + 1). \(CapabilityRegistry.capability(id: $0.capabilityIdentifier)?.name ?? $0.capabilityIdentifier): \($0.arguments.historySummary)"
            return $0.externalEffect.map { "\(action) · STOP for Allow Once (\($0))" } ?? action
        }.joined(separator: "\n")
    }
}

struct TaskMemory: Codable, Sendable, Equatable {
    var rootTaskID: UUID?
    var resolvedResources: [String: String] = [:]
    var completedSummaries: [String] = []
    var pendingSummary: String?

    mutating func merge(_ values: [String: String], summary: String) {
        for (key, value) in values.prefix(25) {
            resolvedResources[String(key.prefix(80))] = String(value.prefix(500))
        }
        completedSummaries.append(String(summary.prefix(500)))
        if completedSummaries.count > 25 { completedSummaries.removeFirst(completedSummaries.count - 25) }
    }
}

struct TaskStepResult: Sendable, Equatable {
    let summary: String
    var resolvedResources: [String: String] = [:]
    var rollbackToken: String?
}

struct TaskHistoryRecord: Identifiable, Codable, Sendable, Equatable {
    let id: UUID
    let title: String
    let originalGoal: String
    let domains: [TaskDomain]
    let startedAt: Date
    var endedAt: Date?
    var finalStatus: TaskPlanStatus
    var stepSummaries: [String]
    var externalEffects: [String]
    var rollbackSummary: String?
    var origin: TaskOrigin?
}

enum TaskHistoryPrivacy {
    static func redactedGoal(_ value: String) -> String {
        let lower = value.lowercased()
        let sensitive = ["password", "passcode", "2fa", "one-time code", "otp", "credit card",
                         "bank credential", "private key"]
        guard !sensitive.contains(where: lower.contains) else { return "[Sensitive request omitted]" }

        var output = ""
        var quote: Character?
        var insertedReplacement = false
        for character in value.prefix(1_000) {
            if let active = quote {
                if character == active {
                    output.append(character)
                    quote = nil
                    insertedReplacement = false
                } else if !insertedReplacement {
                    output.append("[provided text]")
                    insertedReplacement = true
                }
            } else if character == "\"" || character == "'" {
                quote = character
                output.append(character)
            } else {
                output.append(character)
            }
        }
        if quote != nil, !insertedReplacement { output.append("[provided text]") }
        return String(output.prefix(1_000))
    }
}
