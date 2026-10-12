import Foundation

enum TaskPolicyError: LocalizedError, Equatable {
    case emptyPlan, excessivePlanSize, unsupportedCapability(String), invalidArguments(String)
    case invalidDependency, dependencyCycle, duplicateOrder, sensitiveData, silentCapabilityExpansion

    var errorDescription: String? {
        switch self {
        case .emptyPlan: "The proposed task has no executable steps."
        case .excessivePlanSize: "A task may contain at most 25 top-level steps. Split this request into phases."
        case .unsupportedCapability(let id): "The plan requested an unsupported capability: \(id)."
        case .invalidArguments(let id): "The plan supplied invalid arguments for \(id)."
        case .invalidDependency: "A task step has an invalid or forward dependency."
        case .dependencyCycle: "The task contains a dependency cycle."
        case .duplicateOrder: "Every task step must have a unique sequential order."
        case .sensitiveData: "Hira cannot plan credential, payment-card, OTP, or private-key entry."
        case .silentCapabilityExpansion: "Plan refinement introduced a capability outside the reviewed scope."
        }
    }
}

enum TaskPolicy {
    static let maximumSteps = 25
    static let maximumDuration: TimeInterval = 30 * 60

    static func validate(_ proposed: TaskPlan, allowingCapabilities: Set<String>? = nil) throws -> TaskPlan {
        guard !proposed.steps.isEmpty else { throw TaskPolicyError.emptyPlan }
        guard proposed.steps.count <= maximumSteps else { throw TaskPolicyError.excessivePlanSize }
        let ids = Set(proposed.steps.map(\.id))
        let orders = proposed.steps.map(\.order)
        guard Set(orders).count == orders.count,
              orders.sorted() == Array(0..<proposed.steps.count) else { throw TaskPolicyError.duplicateOrder }

        var plan = proposed
        var seen = Set<UUID>()
        var capabilities = Set<String>()
        var highest = ActionRisk.safe
        var validated: [TaskStep] = []
        for var step in plan.steps.sorted(by: { $0.order < $1.order }) {
            guard ids.contains(step.id), step.dependencies.allSatisfy(seen.contains) else {
                throw TaskPolicyError.invalidDependency
            }
            guard let capability = CapabilityRegistry.capability(id: step.capabilityIdentifier) else {
                throw TaskPolicyError.unsupportedCapability(step.capabilityIdentifier)
            }
            if let allowingCapabilities, !allowingCapabilities.contains(capability.id) {
                throw TaskPolicyError.silentCapabilityExpansion
            }
            guard arguments(step.arguments, match: capability.id) else {
                throw TaskPolicyError.invalidArguments(capability.id)
            }
            if case .openResource(let path, _) = step.arguments, path.contains("{{latestFile}}") {
                let dependencyCapabilities = validated.filter { step.dependencies.contains($0.id) }
                    .map(\.capabilityIdentifier)
                guard dependencyCapabilities.contains(where: { $0 == "file.search" || $0 == "file.list" }) else {
                    throw TaskPolicyError.invalidDependency
                }
            }
            guard !step.arguments.containsSensitiveText else { throw TaskPolicyError.sensitiveData }
            step.risk = capability.risk
            step.reversible = isReversible(capability.id)
            step.externalEffect = step.arguments.externalEffectDescription
            if step.externalEffect != nil { step.risk = .externalEffect }
            if step.externalEffect == nil, capability.risk == .destructive {
                step.externalEffect = "Destructive action: \(capability.name)"
            }
            step.requiresConfirmation = capability.risk == .destructive || step.externalEffect != nil
            highest = highest.rank >= step.risk.rank ? highest : step.risk
            capabilities.insert(capability.id)
            seen.insert(step.id)
            validated.append(step)
        }
        plan.steps = validated
        plan.highestRisk = highest
        plan.estimatedCapabilities = capabilities.sorted()
        plan.requiresUIControl = capabilities.contains("ui.performTask")
        plan.requiresVisualControl = false
        return plan
    }

    private static func arguments(_ value: TaskStepArguments, match identifier: String) -> Bool {
        switch identifier {
        case "file.list": if case .none = value { return true }
        case "file.search": if case .fileQuery = value { return true }
        case "file.createFolder": if case .fileMutation(.createFolder(path: _)) = value { return true }
        case "file.copy": if case .fileMutation(.copy(source: _, destination: _)) = value { return true }
        case "file.move": if case .fileMutation(.move(source: _, destination: _)) = value { return true }
        case "file.delete": if case .fileMutation(.delete(source: _, recoveryID: _)) = value { return true }
        case "file.rename":
            if case .fileMutation(.move(let source, let destination)) = value {
                return FileService.split(source).parent == FileService.split(destination).parent
                    && !FileService.split(destination).name.isEmpty
            }
        case "file.organize":
            if case .organize(let spec) = value {
                return !spec.destinationFolder.trimmingCharacters(in: .whitespaces).isEmpty
                    && (!spec.sources.isEmpty || spec.sourceFolder?.isEmpty == false)
            }
        case "photos.findDuplicates": if case .photoScan(similar: false) = value { return true }
        case "photos.findSimilar": if case .photoScan(similar: true) = value { return true }
        case "calendar.findEvents": if case .calendarQuery = value { return true }
        case "reminders.find": if case .reminderQuery = value { return true }
        case "reminders.create": if case .createReminder = value { return true }
        case "app.launch", "app.activate": if case .application = value { return true }
        case "app.openFile": if case .openResource = value { return true }
        case "app.openURL": if case .openURL = value { return true }
        case "shortcut.run": if case .shortcut = value { return true }
        case "ui.performTask": if case .uiTask = value { return true }
        default: break
        }
        return false
    }

    private static func isReversible(_ identifier: String) -> Bool {
        ["file.createFolder", "file.copy", "file.move", "file.rename", "file.organize", "file.delete",
         "calendar.createEvent", "calendar.updateEvent", "calendar.deleteEvent",
         "reminders.create", "reminders.update", "reminders.complete", "reminders.delete"].contains(identifier)
    }
}
