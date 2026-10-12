import Foundation
import FoundationModels

struct PerformUITaskTool: Tool {
    let name = "performUITask"
    let description = "Start one bounded observe-reason-act loop in exactly one running application. The user approves the task scope once; risky actions still require individual approval."
    let automation: AutomationRuntime
    let loop: AgentExecutionLoop
    @Generable struct Arguments {
        var applicationHandle: String
        var userGoal: String
    }
    func call(arguments: Arguments) async throws -> String {
        let application = try await automation.application(for: arguments.applicationHandle)
        guard application.isRunning else { throw AutomationError.applicationNotFound }
        let result = await loop.start(request: arguments.userGoal, target: application)
        return "\(result.status.rawValue.capitalized): \(result.summary) Actions: \(result.actionCount). Target: \(result.targetApplication).\(result.hadExternalEffectRisk ? " One or more external-effect actions required explicit approval." : "")"
    }
}

struct InspectApplicationUITool: Tool {
    let name = "inspectApplicationUI"
    let description = "Request native approval, then inspect one running app identified by an opaque Hira app handle. Returns a bounded semantic tree with temporary opaque control handles."
    let automation: AutomationRuntime
    let control: ControlRuntime
    @Generable struct Arguments { var applicationHandle: String }
    func call(arguments: Arguments) async throws -> String {
        let application = try await automation.application(for: arguments.applicationHandle)
        return await control.inspect(application: application)
    }
}

struct PressUIControlTool: Tool {
    let name = "pressUIControl"
    let description = "Propose pressing one concrete enabled control from the current approved UI snapshot. Requires native confirmation."
    let runtime: ProductivityRuntime
    @Generable struct Arguments { var controlHandle: String }
    func call(arguments: Arguments) async throws -> String {
        await runtime.propose(title: "Press UI control", summary: "Perform one semantic Accessibility press.",
                              mutations: [.pressUI(handle: arguments.controlHandle)])
    }
}

struct SetUITextTool: Tool {
    let name = "setUIControlText"
    let description = "Propose setting bounded text on one concrete writable, non-secure text control from the current approved snapshot. Requires native confirmation."
    let runtime: ProductivityRuntime
    @Generable struct Arguments { var controlHandle: String; var value: String }
    func call(arguments: Arguments) async throws -> String {
        await runtime.propose(title: "Set UI text", summary: "Update one reviewed non-secure text control.",
                              mutations: [.setUIText(handle: arguments.controlHandle, value: arguments.value)])
    }
}

struct FocusUIControlTool: Tool {
    let name = "focusUIControl"
    let description = "Propose focusing one concrete control that explicitly supports semantic focus. Requires native confirmation."
    let runtime: ProductivityRuntime
    @Generable struct Arguments { var controlHandle: String }
    func call(arguments: Arguments) async throws -> String {
        await runtime.propose(title: "Focus UI control", summary: "Focus one reviewed Accessibility control.",
                              mutations: [.focusUI(handle: arguments.controlHandle)])
    }
}
