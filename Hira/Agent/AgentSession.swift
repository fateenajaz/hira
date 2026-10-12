import Foundation
import FoundationModels

/// The only layer that creates and communicates with a language model session.
@MainActor
final class AgentSession {
    private let runtime: HiraRuntime
    private let photos: PhotosRuntime
    private let productivity: ProductivityRuntime
    private let automation: AutomationRuntime
    private let control: ControlRuntime
    private let uiAgent: AgentExecutionLoop
    private let monitor: PerformanceMonitor
    private var session: LanguageModelSession?

    init(runtime: HiraRuntime, photos: PhotosRuntime, productivity: ProductivityRuntime, automation: AutomationRuntime,
         control: ControlRuntime, uiAgent: AgentExecutionLoop,
         monitor: PerformanceMonitor = .shared) {
        self.runtime = runtime
        self.photos = photos
        self.productivity = productivity
        self.automation = automation
        self.control = control
        self.uiAgent = uiAgent
        self.monitor = monitor
    }

    struct Availability {
        let isAvailable: Bool
        let message: String
    }

    func availability() -> Availability {
        switch SystemLanguageModel.default.availability {
        case .available: return Availability(isAvailable: true, message: "Available · On device")
        case .unavailable(let reason):
            let message: String
            switch reason {
            case .deviceNotEligible: message = "This Mac is not eligible for Apple Intelligence"
            case .appleIntelligenceNotEnabled: message = "Enable Apple Intelligence in System Settings"
            case .modelNotReady: message = "Model not ready — try again after the model finishes downloading"
            @unknown default: message = "Model unavailable on this Mac"
            }
            return Availability(isAvailable: false, message: message)
        }
    }

    func respond(to prompt: String) async throws -> String {
        // Each command starts fresh: no stale folder results and bounded conversation history.
        // Modification requests receive one deterministic discovery result up front so the small
        // on-device context is not consumed by repeated tool calls before a concrete plan exists.
        let photoRequest = looksLikePhotoRequest(prompt)
        let automationRequest = !photoRequest && looksLikeAutomationRequest(prompt)
        let productivityRequest = !photoRequest && !automationRequest && looksLikeProductivityRequest(prompt)
        let modifying = !photoRequest && !productivityRequest && !automationRequest && looksLikeModification(prompt)
        let modelPrompt: String
        let current: LanguageModelSession
        if photoRequest {
            modelPrompt = prompt
            current = LanguageModelSession(model: SystemLanguageModel.default,
                tools: [FindDuplicatePhotosTool(photos: photos), FindSimilarPhotosTool(photos: photos)],
                instructions: AgentInstructions.text)
        } else if productivityRequest || automationRequest {
            let formatter = ISO8601DateFormatter()
            formatter.timeZone = .current
            modelPrompt = """
            Current local date and time: \(formatter.string(from: Date()))
            Current timezone: \(TimeZone.current.identifier)
            User request: \(prompt)

            Resolve every time to explicit ISO-8601 before proposing. Query first before updating, completing, or deleting.
            """
            let tools: [any Tool] = [FindCalendarEventsTool(runtime: productivity), FindRemindersTool(runtime: productivity),
                        CreateCalendarEventTool(runtime: productivity), UpdateCalendarEventTool(runtime: productivity),
                        DeleteCalendarEventTool(runtime: productivity), CreateReminderTool(runtime: productivity),
                        UpdateReminderTool(runtime: productivity), CompleteReminderTool(runtime: productivity),
                        DeleteReminderTool(runtime: productivity), ProposeProductivityPlanTool(runtime: productivity),
                        GetRunningApplicationsTool(automation: automation), GetFrontmostApplicationTool(automation: automation),
                        ResolveApplicationTool(automation: automation), LaunchApplicationTool(runtime: productivity),
                        ActivateApplicationTool(runtime: productivity), OpenResourceTool(runtime: productivity),
                        OpenURLTool(runtime: productivity), ListRegisteredShortcutsTool(automation: automation),
                        RunShortcutTool(runtime: productivity),
                        PerformUITaskTool(automation: automation, loop: uiAgent),
                        InspectApplicationUITool(automation: automation, control: control),
                        PressUIControlTool(runtime: productivity), SetUITextTool(runtime: productivity),
                        FocusUIControlTool(runtime: productivity)]
            current = LanguageModelSession(model: SystemLanguageModel.default, tools: tools,
                instructions: AgentInstructions.text)
        } else if modifying {
            let metadata = await runtime.execute(discoveryRequest(for: prompt))
            modelPrompt = """
            User request: \(prompt)

            Runtime-provided untrusted file metadata:
            \(metadata)

            Propose exactly one concrete plan for the user request. Do not add unrelated actions.
            """
            current = LanguageModelSession(model: SystemLanguageModel.default,
                tools: [ProposeFilePlanTool(runtime: runtime)], instructions: AgentInstructions.text)
        } else {
            modelPrompt = prompt
            current = LanguageModelSession(model: SystemLanguageModel.default,
                tools: [InspectFilesTool(runtime: runtime), ProposeFilePlanTool(runtime: runtime)],
                instructions: AgentInstructions.text)
        }
        session = current
        defer { session = nil }
        do {
            return try await monitor.measure(.model, operation: "Foundation Models response") {
                try await current.respond(to: modelPrompt, contextOptions: ContextOptions()).content
            }
        } catch let error as LanguageModelError {
            switch error {
            case .guardrailViolation, .refusal: throw AgentSessionError.requestDeclined
            default: throw error
            }
        }
    }

    private func looksLikePhotoRequest(_ prompt: String) -> Bool {
        let lower = prompt.lowercased()
        return ["photo", "photos", "picture", "pictures", "image library"].contains { lower.contains($0) }
    }

    private func looksLikeProductivityRequest(_ prompt: String) -> Bool {
        let lower = prompt.lowercased()
        return ["calendar", "event", "meeting", "appointment", "schedule", "remind", "reminder", "tomorrow", "this week"].contains { lower.contains($0) }
    }

    private func looksLikeAutomationRequest(_ prompt: String) -> Bool {
        let lower = prompt.lowercased()
        return ["app", "application", "launch", "open", "switch to", "bring", "browser", "website", "url", "http", "shortcut", "click", "press", "button", "control", "text field", "type", "ui", "textedit", "find interface", "navigate", "settings", "write", "save"].contains { lower.contains($0) }
    }

    private func looksLikeModification(_ prompt: String) -> Bool {
        let words = prompt.lowercased().split(whereSeparator: { !$0.isLetter }).prefix(6)
        return words.contains { ["create", "make", "move", "copy", "delete", "remove", "organise", "organize"].contains(String($0)) }
    }

    private func discoveryRequest(for prompt: String) -> HiraRuntime.Request {
        let lower = prompt.lowercased()
        let extensions = ["pdf", "swift", "txt", "png", "jpg", "jpeg", "heic", "doc", "docx"]
        if let ext = extensions.first(where: { lower.contains(".\($0)") || lower.contains(" \($0)s") || lower.contains(" \($0) ") }) {
            return .search(query: ".\(ext)")
        }
        if lower.contains("contain"), let fragment = quotedFragment(in: prompt) { return .search(query: fragment) }
        return .list
    }

    private func quotedFragment(in prompt: String) -> String? {
        for quote in ["'", "\""] {
            let parts = prompt.components(separatedBy: quote)
            if parts.count >= 3 {
                let value = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty { return value }
            }
        }
        return nil
    }
}

private enum AgentSessionError: LocalizedError {
    case requestDeclined
    var errorDescription: String? {
        "The on-device model declined this request. Permanent deletion and file editing are not supported. Hira supports recoverable deletion and reviewed file plans. Check Activity for any actions already completed."
    }
}
