import Foundation
import FoundationModels

struct GetRunningApplicationsTool: Tool {
    let name = "getRunningApplications"
    let description = "Return a bounded list of visible running apps with opaque short-lived handles."
    let automation: AutomationRuntime
    @Generable struct Arguments {}
    func call(arguments: Arguments) async throws -> String { await automation.refreshRunningApplications() }
}

struct GetFrontmostApplicationTool: Tool {
    let name = "getFrontmostApplication"
    let description = "Return the current regular frontmost app with an opaque short-lived handle."
    let automation: AutomationRuntime
    @Generable struct Arguments {}
    func call(arguments: Arguments) async throws -> String { await automation.getFrontmostApplication() }
}

struct ResolveApplicationTool: Tool {
    let name = "resolveApplication"
    let description = "Resolve one exact app name, optionally verified against its exact bundle identifier, and return an opaque handle. Never guess."
    let automation: AutomationRuntime
    @Generable struct Arguments { var exactName: String; var bundleIdentifier: String? }
    func call(arguments: Arguments) async throws -> String {
        await automation.resolveApplication(name: arguments.exactName, bundleIdentifier: arguments.bundleIdentifier)
    }
}

struct LaunchApplicationTool: Tool {
    let name = "launchApplication"
    let description = "Propose launching one app represented by an opaque handle. Requires native review."
    let runtime: ProductivityRuntime
    @Generable struct Arguments { var handle: String }
    func call(arguments: Arguments) async throws -> String {
        await runtime.propose(title: "Launch application", summary: "Launch one resolved application.",
                              mutations: [.launchApplication(handle: arguments.handle)])
    }
}

struct ActivateApplicationTool: Tool {
    let name = "activateApplication"
    let description = "Propose bringing one running app represented by an opaque handle to the front. Requires native review."
    let runtime: ProductivityRuntime
    @Generable struct Arguments { var handle: String }
    func call(arguments: Arguments) async throws -> String {
        await runtime.propose(title: "Activate application", summary: "Bring one resolved running application to the front.",
                              mutations: [.activateApplication(handle: arguments.handle)])
    }
}

struct OpenResourceTool: Tool {
    let name = "openAuthorizedResource"
    let description = "Propose opening one exact relative file or folder in the authorised root, optionally in a resolved app. Requires native review."
    let runtime: ProductivityRuntime
    @Generable struct Arguments { var relativePath: String; var applicationHandle: String? }
    func call(arguments: Arguments) async throws -> String {
        await runtime.propose(title: "Open file or folder", summary: "Open one authorised resource.",
            mutations: [.openResource(path: arguments.relativePath, applicationHandle: arguments.applicationHandle)])
    }
}

struct OpenURLTool: Tool {
    let name = "openWebAddress"
    let description = "Propose opening one exact http or https address. Credentials and other schemes are rejected. Requires native review."
    let runtime: ProductivityRuntime
    @Generable struct Arguments { var address: String }
    func call(arguments: Arguments) async throws -> String {
        await runtime.propose(title: "Open web address", summary: "Open one reviewed web address.", mutations: [.openURL(arguments.address)])
    }
}

struct ListRegisteredShortcutsTool: Tool {
    let name = "listRegisteredShortcuts"
    let description = "List only Shortcuts that the user registered in Hira, using opaque handles."
    let automation: AutomationRuntime
    @Generable struct Arguments {}
    func call(arguments: Arguments) async throws -> String { await automation.listRegisteredShortcuts() }
}

struct RunShortcutTool: Tool {
    let name = "runRegisteredShortcut"
    let description = "Propose dispatching one user-registered Shortcut by opaque handle, with optional bounded text if allowed. Dispatch does not prove completion."
    let runtime: ProductivityRuntime
    @Generable struct Arguments { var handle: String; var textInput: String? }
    func call(arguments: Arguments) async throws -> String {
        await runtime.propose(title: "Run Shortcut", summary: "Dispatch one user-registered Shortcut.",
                              mutations: [.runShortcut(handle: arguments.handle, textInput: arguments.textInput)])
    }
}
