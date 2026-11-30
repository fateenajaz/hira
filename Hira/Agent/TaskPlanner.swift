import Foundation
import FoundationModels

@MainActor
protocol TaskPlanning: AnyObject {
    func plan(goal: String) async throws -> TaskPlan
}

enum TaskPlannerError: LocalizedError {
    case invalidProposal(String)
    var errorDescription: String? {
        switch self { case .invalidProposal(let message): "The proposed task was invalid: \(message)" }
    }
}

@MainActor
final class FoundationTaskPlanner: TaskPlanning, TaskPlanRefining {
    @Generable enum Kind: String, CaseIterable {
        case fileList, fileSearch, createFolder, copyFile, moveFile, recoverableDelete
        case findDuplicatePhotos, findSimilarPhotos, calendarQuery, reminderQuery, createReminder
        case launchApplication, activateApplication, openResource, openURL, runShortcut, uiTask

        var capabilityIdentifier: String {
            switch self {
            case .fileList: CapabilityRegistry.list.id
            case .fileSearch: CapabilityRegistry.search.id
            case .createFolder: CapabilityRegistry.createFolder.id
            case .copyFile: CapabilityRegistry.copy.id
            case .moveFile: CapabilityRegistry.move.id
            case .recoverableDelete: CapabilityRegistry.delete.id
            case .findDuplicatePhotos: CapabilityRegistry.findPhotoDuplicates.id
            case .findSimilarPhotos: CapabilityRegistry.findSimilarPhotos.id
            case .calendarQuery: CapabilityRegistry.findCalendarEvents.id
            case .reminderQuery: CapabilityRegistry.findReminders.id
            case .createReminder: CapabilityRegistry.createReminder.id
            case .launchApplication: CapabilityRegistry.launchApplication.id
            case .activateApplication: CapabilityRegistry.activateApplication.id
            case .openResource: CapabilityRegistry.openResource.id
            case .openURL: CapabilityRegistry.openURL.id
            case .runShortcut: CapabilityRegistry.runShortcut.id
            case .uiTask: CapabilityRegistry.performUITask.id
            }
        }
    }

    @Generable struct GeneratedStep {
        var kind: Kind
        @Guide(description: "Zero-based orders of earlier steps this step depends on.") var dependencyOrders: [Int]
        var query: String?
        var sourcePath: String?
        @Guide(description: "Required for createFolder, copyFile, and moveFile. For createFolder, use the exact requested relative folder name.") var destinationPath: String?
        @Guide(description: "Required for launchApplication, activateApplication and uiTask. For openResource, preserve the application explicitly requested by the user.") var applicationName: String?
        @Guide(description: "Leave empty unless the user explicitly supplied a bundle identifier. macOS resolves named applications.") var bundleIdentifier: String?
        var address: String?
        var shortcutName: String?
        var textInput: String?
        @Guide(description: "Required for createReminder. Preserve the requested reminder title.") var title: String?
        var startISO8601: String?
        var endISO8601: String?
        @Guide(description: "For createReminder, preserve an explicitly requested reminder-list name exactly.") var listName: String?
        var dueISO8601: String?
        var goal: String?
    }

    @Generable struct GeneratedPlan {
        var title: String
        @Guide(description: "At most 25 ordered steps using only the provided capability catalog.") var steps: [GeneratedStep]
    }

    private let monitor: PerformanceMonitor
    init(monitor: PerformanceMonitor = .shared) { self.monitor = monitor }

    static var supportedCapabilityIdentifiers: Set<String> {
        Set(Kind.allCases.map(\.capabilityIdentifier))
    }

    static var planningCapabilities: [PlanningCapability] {
        CapabilityRegistry.planningCatalog.filter { supportedCapabilityIdentifiers.contains($0.identifier) }
    }

    func plan(goal: String) async throws -> TaskPlan {
        let catalog = Self.planningCapabilities.map(\.compactDescription).joined(separator: "\n")
        let instructions = """
            You are Hira's task planner. Produce a small concrete typed plan using only the supplied catalog.
            Prefer native file/app/productivity capabilities, then one-app UI tasks only when native capabilities
            cannot do the work. Never plan credential, OTP, payment-card, bank-secret, or private-key entry.
            For Send, Submit, Post, Publish, Purchase, Pay, Transfer, Install, Authorize, Grant, Sign Out, or
            irreversible confirmation, include a separate final uiTask whose goal clearly names that effect;
            runtime policy will force a one-time pause. Do not claim completion and do not invent capabilities.
            Discovery may precede dependent concrete work. At most 25 top-level steps. Add fileSearch or fileList
            only when the goal asks to find, list, or choose existing files; never to check before creating something.
            When a goal asks to find a file and open it in an application, use fileSearch followed by
            openResource. Set openResource.applicationName to the requested app and leave sourcePath empty so
            Hira binds the validated latest discovery result. Do not substitute launchApplication or
            activateApplication for opening the discovered file. Opening is the whole step: do not add a uiTask
            after openResource unless the user asked to do something inside that app.
            Preserve a named standard folder such as Downloads, Documents, or Desktop in the fileSearch query
            so Hira can scope Universal-mode discovery efficiently. Prefer home-relative file mutation paths;
            preserve an absolute path only when the user explicitly supplied it.
            When the goal asks to write, type, press, click, or otherwise interact inside a named application,
            use one uiTask for that application. For a TextEdit document, use applicationName "TextEdit" and
            bundleIdentifier "com.apple.TextEdit". Never use fileList, fileSearch, createFolder, or openResource
            to modify the contents of an already-open application document.
            When creating a folder and then opening that folder, set openResource.sourcePath to the exact same
            relative destinationPath and add a dependency on the createFolder step. A createFolder step MUST
            always have destinationPath populated with the requested relative folder name.
            Preserve explicit folder names, reminder titles, reminder-list names, and application names from
            the user's goal. When one goal requests a folder, a reminder, and opening that folder, use
            createFolder, createReminder, and openResource; make openResource depend on createFolder.
            Do not add a separate launchApplication or activateApplication just to open a resource.
            Every launchApplication, activateApplication and uiTask MUST name its application.
            """
        let prompt = """
            Current date/time: \(ISO8601DateFormatter().string(from: Date()))
            Timezone: \(TimeZone.current.identifier)
            User goal: \(goal)

            Capability catalog:
            """
        var correction = ""
        var compact = false
        var lastError: Error?
        for attempt in 1...3 {
            try Task.checkCancellation()
            let session = LanguageModelSession(model: .default, instructions: instructions)
            let capabilities = compact ? Self.planningCapabilities.map(\.identifier).joined(separator: ", ") : catalog
            let request = prompt + "\n" + capabilities + correction
            do {
                let generated = try await monitor.measure(.model, operation: "task_planning") {
                    try await session.respond(to: request, generating: GeneratedPlan.self,
                        contextOptions: ContextOptions(includeSchemaInPrompt: !compact)).content
                }
                do { return try validatedPlan(from: generated, goal: goal) }
                catch {
                    lastError = error
                    correction = "\nPrevious proposal failed validation: \(String(error.localizedDescription.prefix(400))). Return a corrected complete plan."
                }
            } catch LanguageModelError.contextSizeExceeded where !compact && attempt < 3 {
                compact = true
            }
        }
        throw lastError ?? TaskPlannerError.invalidProposal("No valid plan was generated.")
    }

    func validatedPlan(from generated: GeneratedPlan, goal: String) throws -> TaskPlan {
        guard !generated.steps.isEmpty else { throw TaskPlannerError.invalidProposal("No steps were generated.") }
        guard generated.steps.count <= TaskPolicy.maximumSteps else { throw TaskPolicyError.excessivePlanSize }
        var steps: [TaskStep] = []
        var generatedStepIDs: [Int: UUID] = [:]
        let requestsUI = Self.requestsUIInteraction(goal: goal)
        for (generatedOrder, original) in generated.steps.enumerated() {
            // Apply the existing native-first pruning before conversion: an unrequested UI step
            // must not block a native plan merely because its unrelated fields are malformed.
            if original.kind == .uiTask && !requestsUI { continue }
            let order = steps.count
            let value = try groundedApplication(in: repaired(original, goal: goal), goal: goal)
            var converted = try convert(value)
            if case .fileMutation(.createFolder(let path)) = converted.2 {
                converted.2 = .fileMutation(.createFolder(path: Self.groundedFolderPath(path, goal: goal)))
            }
            var dependencies = value.dependencyOrders.compactMap { dependency in
                dependency >= 0 && dependency < generatedOrder ? generatedStepIDs[dependency] : nil
            }
            if case .openResource(let path, _) = converted.2,
               path.contains("{{latestFile}}"),
               let discovery = steps.last(where: { ["file.search", "file.list"].contains($0.capabilityIdentifier) }),
               !dependencies.contains(discovery.id) {
                dependencies.append(discovery.id)
            }
            if case .openResource(let path, _) = converted.2,
               let creation = steps.last(where: {
                   guard case .fileMutation(.createFolder(let folder)) = $0.arguments else { return false }
                   return CreatedResourceBinding.matches(path, createdPath: folder)
               }), !dependencies.contains(creation.id) {
                dependencies.append(creation.id)
            }
            steps.append(TaskStep(order: order, domain: converted.0,
                capabilityIdentifier: converted.1, arguments: converted.2, dependencies: dependencies))
            generatedStepIDs[generatedOrder] = steps.last?.id
        }
        let proposal = TaskPlan(title: String(generated.title.prefix(120)),
            userGoal: String(goal.prefix(ModelContextLimits.promptCharacters)),
            steps: Self.pruningUnrequestedUITasks(Self.pruningUnusedDiscovery(steps, goal: goal), goal: goal))
        let validated = try TaskPolicy.validate(proposal)
        let capabilities = validated.estimatedCapabilities
        let lower = goal.lowercased()
        if lower.range(of: #"\bfind\b"#, options: .regularExpression) != nil, lower.contains("open"),
           (!capabilities.contains(CapabilityRegistry.search.id)
            || !capabilities.contains(CapabilityRegistry.openResource.id)) {
            throw TaskPlannerError.invalidProposal("A find-and-open goal requires file.search and app.openFile.")
        }
        if lower.contains("create a folder") || lower.contains("create folder") {
            guard capabilities.contains(CapabilityRegistry.createFolder.id) else {
                throw TaskPlannerError.invalidProposal("The requested folder creation is missing.")
            }
        }
        if lower.contains("reminder") {
            guard capabilities.contains(CapabilityRegistry.createReminder.id) else {
                throw TaskPlannerError.invalidProposal("The requested reminder creation is missing.")
            }
        }
        if lower.contains("folder"), lower.contains("open"),
           !capabilities.contains(CapabilityRegistry.openResource.id) {
            throw TaskPlannerError.invalidProposal("Opening the requested folder is missing.")
        }
        return validated
    }

    /// The on-device planner sometimes invents parent folders ("home/Documents/HiraV1Test" for "create a
    /// folder called HiraV1Test"). Leading path components the user never mentioned are dropped, so the
    /// folder is created where the user's words put it (relative to the permitted root).
    static func groundedFolderPath(_ path: String, goal: String) -> String {
        let lower = goal.lowercased()
        guard !lower.contains(path.lowercased()) else { return path }
        var components = path.split(separator: "/").map(String.init)
        guard components.count > 1, let name = components.popLast(), lower.contains(name.lowercased()) else { return path }
        let kept = components.drop { !lower.contains($0.lowercased()) }
        return (Array(kept) + [name]).joined(separator: "/")
    }

    /// Drops read-only discovery steps (file.list / file.search) that no later step uses, unless the user
    /// actually asked to find or list something. Removing an unused read-only step never changes effects.
    static func pruningUnusedDiscovery(_ steps: [TaskStep], goal: String) -> [TaskStep] {
        let discovery: Set<String> = [CapabilityRegistry.list.id, CapabilityRegistry.search.id]
        let lower = goal.lowercased()
        let asksToDiscover = ["find", "search", "list", "look for", "locate", "show me", "which", "newest", "latest"]
            .contains(where: lower.contains)
        let ordered = steps.sorted { $0.order < $1.order }
        // A discovery step is redundant when nothing uses it, or when everything that uses it also
        // uses a later discovery step (whose results supersede it, e.g. {{latestFile}}).
        var redundant = Set<UUID>()
        for (index, step) in ordered.enumerated() where discovery.contains(step.capabilityIdentifier) {
            // A step consumes discovery results only if its arguments reference one ({{latestFile}}, …);
            // a create step with a fixed name that merely "depends on" a listing does not use it.
            let dependents = ordered.filter {
                $0.dependencies.contains(step.id) && !discovery.contains($0.capabilityIdentifier) && Self.consumesResolvedResult($0)
            }
            let later = Set(ordered.dropFirst(index + 1).filter { discovery.contains($0.capabilityIdentifier) }.map(\.id))
            let superseded = !dependents.isEmpty && !later.isEmpty
                && dependents.allSatisfy { !Set($0.dependencies).isDisjoint(with: later) }
            let requestedOutcome = asksToDiscover && ordered.allSatisfy { discovery.contains($0.capabilityIdentifier) }
            if (dependents.isEmpty || superseded) && !requestedOutcome { redundant.insert(step.id) }
        }
        let kept = ordered.filter { !redundant.contains($0.id) }
        guard !kept.isEmpty else { return steps }
        return kept.enumerated().map { offset, step in
            var copy = step
            copy.order = offset
            copy.dependencies.removeAll(where: redundant.contains)
            return copy
        }
    }

    static func consumesResolvedResult(_ step: TaskStep) -> Bool {
        switch step.arguments {
        case .fileQuery(let value), .openURL(let value): return value.contains("{{")
        case .openResource(let path, _): return path.contains("{{")
        case .fileMutation(let mutation): return (mutation.source ?? "").contains("{{") || mutation.destination.contains("{{")
        case .organize(let spec): return spec.sources.contains { $0.contains("{{") } || spec.destinationFolder.contains("{{")
        default: return false
        }
    }

    /// Native first: when the user asked for nothing inside an app (no typing, clicking, filling,
    /// sending…), UI-control steps are unrequested and are removed. This only ever reduces automation.
    static func requestsUIInteraction(goal: String) -> Bool {
        let lower = goal.lowercased()
        let interaction = ["write", "type", "enter", "fill", "press", "click", "tap", "select", "choose", "toggle",
                           "check", "tick", "scroll", "navigate", "submit", "send", "post", "publish", "purchase", "buy",
                           "pay", "compose", "reply", "draft", "edit", "change", "set ", "turn on", "turn off", "enable",
                           "disable", "save", "paste", "insert", "delete the text", "in the app", "inside"]
        return interaction.contains(where: lower.contains)
    }

    static func pruningUnrequestedUITasks(_ steps: [TaskStep], goal: String) -> [TaskStep] {
        guard !requestsUIInteraction(goal: goal) else { return steps }
        let kept = steps.filter { $0.capabilityIdentifier != CapabilityRegistry.performUITask.id }
        guard !kept.isEmpty, kept.count != steps.count else { return steps }
        let removed = Set(steps.filter { $0.capabilityIdentifier == CapabilityRegistry.performUITask.id }.map(\.id))
        return kept.sorted { $0.order < $1.order }.enumerated().map { offset, step in
            var copy = step
            copy.order = offset
            copy.dependencies.removeAll(where: removed.contains)
            return copy
        }
    }

    /// The planner has no application-discovery result of its own. Reuse the central grounding
    /// boundary so a productivity noun cannot silently become an unrelated application action.
    private func groundedApplication(in original: GeneratedStep, goal: String) throws -> GeneratedStep {
        var step = original
        guard [.launchApplication, .activateApplication, .openResource, .uiTask].contains(step.kind) else { return step }
        if let identifier = step.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
           !identifier.isEmpty, goal.range(of: identifier, options: .caseInsensitive) != nil {
            step.bundleIdentifier = identifier
        } else {
            // A guessed identifier must not override macOS's validated lookup of the requested name.
            step.bundleIdentifier = nil
        }
        guard let name = step.applicationName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else { return step }
        let grounded = EntityGroundingValidator.validate(
            RoutedAction(kind: .openApplication, applicationName: name), input: goal)
        guard grounded.applicationName != nil else {
            throw TaskPlannerError.invalidProposal("Unrequested application for \(step.kind.rawValue). Use only an application explicitly named in the goal, or leave openResource.applicationName empty for the default handler. Remove unrelated app actions.")
        }
        return step
    }

    private func repaired(_ original: GeneratedStep, goal: String) -> GeneratedStep {
        var value = original
        let folder = Self.capture(in: goal,
            pattern: #"(?i)folder\s+(?:called|named)\s+[\"“]?([^,\"”]+?)(?=,|\s+and\b|$)"#)
        let list = Self.capture(in: goal,
            pattern: #"(?i)(?:reminder\s+)?list\s+(?:called|named)\s+[\"“]?([^,\"”]+?)(?=,|\s+and\b|$)"#)
        if value.kind == .createFolder, value.destinationPath?.trimmingCharacters(in: .whitespaces).isEmpty != false {
            value.destinationPath = folder
        }
        if value.kind == .openResource, value.sourcePath?.trimmingCharacters(in: .whitespaces).isEmpty != false,
           goal.localizedCaseInsensitiveContains("folder") {
            value.sourcePath = folder
        }
        if value.kind == .createReminder, let list { value.listName = list }
        if value.kind == .createReminder, goal.localizedCaseInsensitiveContains("tomorrow"),
           let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date()) {
            value.dueISO8601 = ISO8601DateFormatter().string(from: Calendar.current.startOfDay(for: tomorrow))
        }
        return value
    }

    private static func capture(in text: String, pattern: String) -> String? {
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        let result = text[range].trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? nil : result
    }

    func refine(plan: TaskPlan, memory: TaskMemory, afterStep: TaskStep) async throws -> [TaskStep] {
        let allowed = Set(plan.estimatedCapabilities)
        let catalog = CapabilityRegistry.planningCatalog.filter { allowed.contains($0.identifier) }
            .map(\.compactDescription).joined(separator: "\n")
        let remaining = plan.steps.filter { $0.order > afterStep.order }.map {
            "\($0.order):\($0.capabilityIdentifier)|\(String($0.arguments.historySummary.prefix(90)))"
        }.joined(separator: "\n")
        let resources = memory.resolvedResources.sorted(by: { $0.key < $1.key }).prefix(25)
            .map { "\($0.key)=\($0.value)" }.joined(separator: "\n")
        let session = LanguageModelSession(model: SystemLanguageModel.default, instructions: """
            Refine only the remaining steps of an already reviewed Hira task using concrete runtime results.
            Use only capabilities in the supplied reviewed catalog. Do not repeat the completed discovery step,
            add new goals, expand scope, or introduce credentials. Return an empty plan if no change is needed.
            """)
        let generated = try await monitor.measure(.model, operation: "task_refinement") {
            try await session.respond(to: """
                Original goal: \(ModelContextLimits.boundedText(plan.userGoal, limit: ModelContextLimits.promptCharacters))
                Completed: \(afterStep.arguments.historySummary)
                Relevant resolved resources:
                \(ModelContextLimits.boundedText(resources, limit: 2_000))
                Current remaining steps:
                \(remaining)
                Reviewed capability catalog:
                \(catalog)
                """, generating: GeneratedPlan.self).content
        }
        guard generated.steps.count <= TaskPolicy.maximumSteps - afterStep.order - 1 else {
            throw TaskPolicyError.excessivePlanSize
        }
        var replacements: [TaskStep] = []
        for (offset, original) in generated.steps.enumerated() {
            let value = try groundedApplication(in: original, goal: plan.userGoal)
            let converted = try convert(value)
            let dependencies = try value.dependencyOrders.map { dependency -> UUID in
                guard dependency >= 0, dependency < offset else { throw TaskPolicyError.invalidDependency }
                return replacements[dependency].id
            }
            replacements.append(TaskStep(order: afterStep.order + 1 + offset, domain: converted.0,
                capabilityIdentifier: converted.1, arguments: converted.2,
                dependencies: dependencies.isEmpty ? [afterStep.id] : dependencies))
        }
        return replacements
    }

    private func convert(_ step: GeneratedStep) throws -> (TaskDomain, String, TaskStepArguments) {
        func required(_ value: String?, _ field: String) throws -> String {
            guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
                throw TaskPlannerError.invalidProposal("Missing \(field) for \(step.kind.rawValue).")
            }
            return value
        }
        switch step.kind {
        case .fileList: return (.files, "file.list", .none)
        case .fileSearch: return (.files, "file.search", .fileQuery(try required(step.query, "query")))
        case .createFolder:
            return (.files, "file.createFolder", .fileMutation(.createFolder(path: try required(step.destinationPath, "destinationPath"))))
        case .copyFile:
            return (.files, "file.copy", .fileMutation(.copy(source: try required(step.sourcePath, "sourcePath"), destination: try required(step.destinationPath, "destinationPath"))))
        case .moveFile:
            return (.files, "file.move", .fileMutation(.move(source: try required(step.sourcePath, "sourcePath"), destination: try required(step.destinationPath, "destinationPath"))))
        case .recoverableDelete:
            return (.files, "file.delete", .fileMutation(.delete(source: try required(step.sourcePath, "sourcePath"))))
        case .findDuplicatePhotos: return (.photos, "photos.findDuplicates", .photoScan(similar: false))
        case .findSimilarPhotos: return (.photos, "photos.findSimilar", .photoScan(similar: true))
        case .calendarQuery:
            return (.calendar, "calendar.findEvents", .calendarQuery(start: try date(step.startISO8601), end: try date(step.endISO8601), titleContains: step.query))
        case .reminderQuery:
            return (.reminders, "reminders.find", .reminderQuery(start: try optionalDate(step.startISO8601), end: try optionalDate(step.endISO8601), titleContains: step.query))
        case .createReminder:
            let due = try optionalDate(step.dueISO8601)
            let draft = ReminderDraft(title: try required(step.title, "title"), dueDate: due,
                dueIsDateOnly: false, timeZoneIdentifier: TimeZone.current.identifier,
                listName: step.listName ?? "", notes: nil, priority: 0)
            return (.reminders, "reminders.create", .createReminder(draft))
        case .launchApplication, .activateApplication:
            let id = step.kind == .launchApplication ? "app.launch" : "app.activate"
            return (.applications, id, .application(name: try required(step.applicationName, "applicationName"), bundleIdentifier: step.bundleIdentifier))
        case .openResource:
            let path = step.sourcePath?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (.applications, "app.openFile",
                    .openResource(path: (path?.isEmpty == false ? path : nil) ?? "{{latestFile}}",
                                  applicationName: step.applicationName))
        case .openURL: return (.applications, "app.openURL", .openURL(try required(step.address, "address")))
        case .runShortcut:
            return (.shortcuts, "shortcut.run", .shortcut(name: try required(step.shortcutName, "shortcutName"), textInput: step.textInput))
        case .uiTask:
            return (.uiControl, "ui.performTask", .uiTask(applicationName: try required(step.applicationName, "applicationName"), bundleIdentifier: step.bundleIdentifier, goal: try required(step.goal, "goal")))
        }
    }

    private func date(_ value: String?) throws -> Date {
        guard let value, let date = ISO8601DateFormatter().date(from: value) else {
            throw TaskPlannerError.invalidProposal("Use explicit ISO-8601 dates.")
        }
        return date
    }
    private func optionalDate(_ value: String?) throws -> Date? { value == nil ? nil : try date(value) }
}
