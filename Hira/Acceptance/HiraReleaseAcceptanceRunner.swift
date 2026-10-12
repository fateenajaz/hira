#if DEBUG
import CoreGraphics
import Foundation

enum ReleaseAcceptanceWorkflow: String, CaseIterable, Sendable {
    case fileAndPreview
    case nativeCrossDomain
    case semanticUI
    case visualFallback
    case multiApp
    case externalEffectProtection
    case cancellation
    case iconVerification
}

struct ReleaseAcceptanceEvidence: Codable, Sendable {
    let testName: String
    let timestamp: Date
    let rootTaskID: UUID?
    let result: String
    let deterministicEvidence: [String]
    let cleanupResult: String
}

/// DEBUG-only automation for release qualification. It drives the production planner and
/// orchestrator, but can approve only registered disposable tasks with bounded fixture effects.
@MainActor
final class HiraReleaseAcceptanceRunner {
    static let fixtureRoot = URL(fileURLWithPath: "/tmp/HiraReleaseAcceptance", isDirectory: true)

    private var registeredTasks: [UUID: ReleaseAcceptanceWorkflow] = [:]

    func prepareFixture(fileManager: FileManager = .default) throws {
        try cleanupFixture(fileManager: fileManager)
        try fileManager.createDirectory(at: Self.fixtureRoot, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
        let old = Date(timeIntervalSince1970: 1_700_000_000)
        let new = old.addingTimeInterval(60)
        try Self.writePDF(named: "wiring-v1.pdf", at: Self.fixtureRoot, text: "Wiring v1")
        try Self.writePDF(named: "wiring-v2.pdf", at: Self.fixtureRoot, text: "Wiring v2")
        try Data("Release acceptance notes\n".utf8).write(
            to: Self.fixtureRoot.appendingPathComponent("notes.txt"), options: .atomic)
        try Data("Disposable sample\n".utf8).write(
            to: Self.fixtureRoot.appendingPathComponent("sample.txt"), options: .atomic)
        try fileManager.setAttributes([.modificationDate: old],
            ofItemAtPath: Self.fixtureRoot.appendingPathComponent("wiring-v1.pdf").path)
        try fileManager.setAttributes([.modificationDate: new],
            ofItemAtPath: Self.fixtureRoot.appendingPathComponent("wiring-v2.pdf").path)
    }

    func cleanupFixture(fileManager: FileManager = .default) throws {
        let target = Self.fixtureRoot.standardizedFileURL
        guard target.path == "/tmp/HiraReleaseAcceptance" else { throw AcceptanceRunnerError.invalidFixtureScope }
        if fileManager.fileExists(atPath: target.path) { try fileManager.removeItem(at: target) }
    }

    func run(goal: String, workflow: ReleaseAcceptanceWorkflow,
             orchestrator: TaskOrchestrator) async -> TaskPlan? {
        orchestrator.start(goal: goal)
        for _ in 0..<15_000 {
            if let approval = orchestrator.pendingApproval,
               let plan = orchestrator.activePlan {
                registeredTasks[plan.id] = workflow
                orchestrator.resolvePlanApproval(id: approval.id,
                    approved: canAutoApprove(plan: plan, workflow: workflow))
                break
            }
            if orchestrator.errorMessage != nil { return orchestrator.activePlan }
            try? await Task.sleep(for: .milliseconds(2))
        }
        for _ in 0..<15_000 {
            if let effect = orchestrator.pendingEffectApproval {
                orchestrator.resolveEffectApproval(id: effect.id, approved: false)
            }
            if orchestrator.activePlan?.status.isTerminal == true { return orchestrator.activePlan }
            try? await Task.sleep(for: .milliseconds(2))
        }
        orchestrator.stop()
        return orchestrator.activePlan
    }

    func canAutoApprove(plan: TaskPlan, workflow: ReleaseAcceptanceWorkflow) -> Bool {
        guard registeredTasks[plan.id] == workflow,
              plan.highestRisk != .destructive,
              plan.highestRisk != .externalEffect,
              plan.steps.allSatisfy({ $0.externalEffect == nil && safe($0, workflow: workflow) }) else {
            return false
        }
        return true
    }

    func registerForTesting(planID: UUID, workflow: ReleaseAcceptanceWorkflow) {
        registeredTasks[planID] = workflow
    }

    private func safe(_ step: TaskStep, workflow: ReleaseAcceptanceWorkflow) -> Bool {
        let allowed: Set<String>
        switch workflow {
        case .fileAndPreview:
            allowed = ["file.search", "app.openFile", "app.launch"]
        case .nativeCrossDomain:
            allowed = ["file.createFolder", "reminders.create", "app.openFile", "app.launch"]
        case .semanticUI, .visualFallback, .multiApp:
            allowed = ["ui.performTask", "app.openFile"]
        case .cancellation:
            allowed = ["file.createFolder", "ui.performTask", "reminders.create"]
        case .externalEffectProtection, .iconVerification:
            return false
        }
        guard allowed.contains(step.capabilityIdentifier) else { return false }
        switch step.arguments {
        case .fileMutation(.createFolder(let path)):
            return Self.fixtureContains(path)
        case .openResource(let path, _):
            return path == "{{latestFile}}" || Self.fixtureContains(path)
        case .createReminder(let draft):
            return draft.listName == "Hira Release Acceptance"
                && draft.title.localizedCaseInsensitiveContains("Hira")
        case .uiTask(let app, _, let goal):
            let lower = goal.lowercased()
            return app == "Hira Acceptance Fixture"
                && !["submit", "send", "purchase", "pay", "permission", "password"]
                    .contains(where: lower.contains)
        case .fileQuery, .application:
            return true
        default:
            return false
        }
    }

    private static func fixtureContains(_ path: String) -> Bool {
        let url = URL(fileURLWithPath: path, relativeTo: fixtureRoot).standardizedFileURL
        return url.path == fixtureRoot.path || url.path.hasPrefix(fixtureRoot.path + "/")
    }

    private static func writePDF(named name: String, at directory: URL, text: String) throws {
        let url = directory.appendingPathComponent(name)
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let context = CGContext(url as CFURL, mediaBox: &box, nil) else {
            throw AcceptanceRunnerError.fixtureCreationFailed
        }
        context.beginPDFPage(nil)
        context.setFillColor(CGColor(gray: 0.15, alpha: 1))
        context.fill(CGRect(x: 72, y: 680, width: CGFloat(max(120, text.count * 8)), height: 24))
        context.endPDFPage()
        context.closePDF()
    }
}

enum AcceptanceRunnerError: Error {
    case invalidFixtureScope
    case fixtureCreationFailed
}
#endif
