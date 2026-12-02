import AppKit
import SwiftUI
import XCTest
@testable import Hira

// MARK: - Shared test support

@MainActor
private func freshSettings(_ configure: (HiraSettings) -> Void = { _ in }) -> HiraSettings {
    let settings = HiraSettings(defaults: UserDefaults(suiteName: "HiraV131Tests.\(UUID().uuidString)")!)
    configure(settings)
    return settings
}

@MainActor
private final class ScriptedModel: RoutingModel {
    var results: [RoutingResult] = []
    private(set) var inputs: [String] = []
    private(set) var contexts: [String] = []
    func prepare() {}
    func route(input: String, context: String, onPartialReply: @escaping @MainActor (String) -> Void) async throws -> RoutingResult {
        inputs.append(input)
        contexts.append(context)
        let result = results.isEmpty ? RoutingResult(kind: .conversation, reply: "OK") : results.removeFirst()
        if result.kind == .conversation { onPartialReply(result.reply) }
        return result
    }
    func answer(question: String, document: String, context: String,
                onPartialReply: @escaping @MainActor (String) -> Void) async throws -> String { "" }
}

@MainActor
private final class NoopExecutor: TaskCapabilityExecuting {
    func execute(step: TaskStep, memory: TaskMemory) async throws -> TaskStepResult { TaskStepResult(summary: "ok") }
    func rollback(step: TaskStep, token: String) async throws {}
    func cancelActiveWork() async {}
}

@MainActor
private final class UnusedControl: UIControlBridging {
    func observe(application: ApplicationItem, sessionID: UUID) async throws -> UIObservation { throw ControlRuntimeError.unsupported }
    func action(handle: String, kind: UIControlActionDescriptor.Kind, text: String?) throws -> UIControlActionDescriptor {
        throw ControlRuntimeError.unsupported
    }
    func perform(_ action: UIControlActionDescriptor) async throws { throw ControlRuntimeError.unsupported }
    func endSession(id: UUID) async {}
}

@MainActor
private final class UnusedDecisions: UIAgentDecisionProviding {
    func decision(for context: UIAgentStepContext) async throws -> UIAgentDecision { throw ControlRuntimeError.unsupported }
}

private func scratchFolder(_ name: String = "HiraV131") throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url.resolvingSymlinksInPath()
}

private func put(_ text: String, at url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
}

private func present(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

@MainActor
private func eventually(_ timeout: TimeInterval = 10, _ condition: () -> Bool) async {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition(), Date() < deadline { try? await Task.sleep(for: .milliseconds(10)) }
}

@MainActor
private func finished(_ controller: AgentController) -> Bool {
    !controller.isRunning && (controller.taskOrchestrator.activePlan?.status.isTerminal ?? true)
}

@MainActor
private func controller(_ settings: HiraSettings, model: ScriptedModel = ScriptedModel(),
                        delay: Duration = .milliseconds(60)) -> AgentController {
    let controller = AgentController(settings: settings, routingModel: model)
    controller.completionDelay = delay
    return controller
}

// MARK: - Completion behaviour

@MainActor
final class HiraV131CompletionTests: XCTestCase {
    func testPolicyMatrixNeverHidesWhileInputIsNeeded() {
        for behaviour in CompletionBehaviour.allCases {
            XCTAssertEqual(CompletionPolicy.presentation(for: .awaitingUser, behaviour: behaviour), .stayOpen)
            XCTAssertEqual(CompletionPolicy.presentation(for: .conversation, behaviour: behaviour), .stayOpen)
            XCTAssertEqual(CompletionPolicy.presentation(for: .failed, behaviour: behaviour), .stayOpen)
            XCTAssertNotEqual(CompletionPolicy.presentation(for: .cancelled, behaviour: behaviour), .hide)
        }
        XCTAssertEqual(CompletionPolicy.presentation(for: .completed, behaviour: .stayOpen), .stayOpen)
        XCTAssertEqual(CompletionPolicy.presentation(for: .completed, behaviour: .collapse), .collapse)
        XCTAssertEqual(CompletionPolicy.presentation(for: .completed, behaviour: .hide), .hide)
        XCTAssertEqual(freshSettings().completionBehaviour, .collapse, "Collapse is the recommended default")
    }

    func testCreateUnnamedDesktopFolderAndUndoWithoutChangingExistingItems() async throws {
        let root = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let desktop = root.appendingPathComponent("Desktop")
        let existing = desktop.appendingPathComponent("untitled folder")
        try put("original", at: existing)
        let settings = freshSettings {
            $0.filesystemAccessMode = .restricted
            $0.completionBehaviour = .stayOpen
        }
        let hira = AgentController(settings: settings, routingModel: ScriptedModel(),
                                   initialRestrictedPermissions: [RuntimePermission(root: root, mode: .restricted)])
        func submit(_ prompt: String) async {
            hira.prompt = prompt
            await hira.run()
            await eventually { !hira.isBusy }
        }
        let created = desktop.appendingPathComponent("untitled folder 2")
        await submit("make a new folder on desktop")
        var isDirectory: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: created.path, isDirectory: &isDirectory) && isDirectory.boolValue)
        await submit("undo that")
        XCTAssertFalse(present(created))
        await submit("create a folder on my Desktop called Receipts")
        XCTAssertTrue(present(desktop.appendingPathComponent("Receipts")))
        let kept = desktop.appendingPathComponent("budget.txt")
        try put("keep", at: kept)
        for request in ["open Documents/budget.txt", "rename Documents/budget.txt to changed.txt", "delete Documents/budget.txt"] {
            await submit(request)
            XCTAssertTrue(hira.reply.contains("couldn’t find"), request)
            XCTAssertEqual(try String(contentsOf: kept, encoding: .utf8), "keep")
        }
        XCTAssertEqual(try String(contentsOf: existing, encoding: .utf8), "original")
    }

    func testStayOpenKeepsTheResultVisible() async throws {
        let root = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let hira = controller(freshSettings { $0.completionBehaviour = .stayOpen })
        hira.prompt = "make a folder called \(root.appendingPathComponent("Kept").path)"
        await hira.run()
        await eventually { finished(hira) && hira.taskOrchestrator.activePlan != nil }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(hira.taskOrchestrator.activePlan?.status, .completed, "Result stays until dismissed")
        XCTAssertNil(hira.collapsedResult)
    }

    func testCollapseReturnsToCapsuleWithSummaryAndUndo() async throws {
        let root = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let target = root.appendingPathComponent("Collapsed")
        let hira = controller(freshSettings { $0.completionBehaviour = .collapse })
        var dismissed = 0
        hira.onDismiss = { dismissed += 1 }
        hira.prompt = "make a folder called \(target.path)"
        await hira.run()
        await eventually { hira.collapsedResult != nil }
        let collapsed = try XCTUnwrap(hira.collapsedResult)
        XCTAssertTrue(collapsed.text.hasPrefix("Created folder “Collapsed”"), collapsed.text)
        XCTAssertNotNil(collapsed.undoTransactionID, "Undo stays one click away in the capsule")
        XCTAssertNil(hira.taskOrchestrator.activePlan, "Expanded result surface is gone")
        XCTAssertEqual(dismissed, 0, "Collapse never hides the panel")
        XCTAssertEqual(hira.taskOrchestrator.history.first?.origin, .simpleAction, "Result remains in History")
        hira.undo(transactionID: collapsed.undoTransactionID!)
        await eventually { hira.notice != nil }
        XCTAssertFalse(present(target))
    }

    func testHideDismissesPanelOnlyAfterSuccessAndNotWhileTyping() async throws {
        let root = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let hira = controller(freshSettings { $0.completionBehaviour = .hide }, delay: .milliseconds(400))
        var dismissed = 0
        hira.onDismiss = { dismissed += 1 }
        hira.prompt = "make a folder called \(root.appendingPathComponent("Hidden").path)"
        await hira.run()
        await eventually { dismissed == 1 }
        XCTAssertEqual(dismissed, 1, "Hide dismisses the panel; Hira itself keeps running")

        // Typing the next request during the transition collapses instead of hiding under the user.
        hira.prompt = "make a folder called \(root.appendingPathComponent("Second").path)"
        await hira.run()
        await eventually { finished(hira) && hira.taskOrchestrator.activePlan != nil }
        hira.prompt = "next thing"
        await eventually(2) { hira.collapsedResult != nil }
        XCTAssertEqual(dismissed, 1)
        XCTAssertNotNil(hira.collapsedResult)
    }

    func testConversationAnswerIsNeverAutoHidden() async throws {
        let model = ScriptedModel()
        model.results = [RoutingResult(kind: .conversation, reply: "A mutex allows one thread at a time.")]
        let hira = controller(freshSettings { $0.completionBehaviour = .hide }, model: model)
        guard hira.modelAvailable else { throw XCTSkip("Model gate closed") }
        var dismissed = 0
        hira.onDismiss = { dismissed += 1 }
        hira.prompt = "what's a mutex?"
        await hira.run()
        await eventually { !hira.reply.isEmpty && !hira.isRunning }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(dismissed, 0)
        XCTAssertEqual(hira.reply, "A mutex allows one thread at a time.")
        XCTAssertEqual(hira.interactionKind, .conversation)
    }

    func testAwaitingApprovalIsNeverHiddenAndHidesAfterApproval() async throws {
        let root = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let hira = controller(freshSettings { $0.completionBehaviour = .hide; $0.approvalMode = .ask })
        var dismissed = 0
        hira.onDismiss = { dismissed += 1 }
        hira.prompt = "make a folder called \(root.appendingPathComponent("Reviewed").path)"
        await hira.run()
        await eventually { hira.taskOrchestrator.pendingApproval != nil }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(dismissed, 0, "Never hide while approval is required")
        XCTAssertTrue(hira.needsUserAttention)
        let request = try XCTUnwrap(hira.taskOrchestrator.pendingApproval)
        hira.taskOrchestrator.resolvePlanApproval(id: request.id, approved: true)
        await eventually { dismissed == 1 }
        XCTAssertEqual(dismissed, 1)
    }

    func testFailureStaysVisible() async throws {
        let root = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let hira = controller(freshSettings { $0.completionBehaviour = .hide })
        var dismissed = 0
        hira.onDismiss = { dismissed += 1 }
        hira.prompt = "move \(root.appendingPathComponent("missing.pdf").path) into \(root.appendingPathComponent("Box").path)"
        await hira.run()
        await eventually { finished(hira) && hira.taskOrchestrator.activePlan != nil }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(dismissed, 0)
        XCTAssertNotNil(hira.taskOrchestrator.errorMessage)
    }
}

// MARK: - Routing robustness

@MainActor
final class HiraV131RoutingTests: XCTestCase {
    private let environment = QuickIntentDetector.Environment(
        referents: ConversationReferents(lastFiles: ["Downloads/report.pdf"]),
        isApplication: { ["calculator", "safari", "system settings"].contains($0.lowercased()) },
        now: ISO8601DateFormatter().date(from: "2026-09-25T10:00:00Z")!)

    private func detect(_ input: String) -> QuickRoute? { QuickIntentDetector.detect(input, environment: environment) }

    func testObviousAppPhrasingsResolveWithoutTheModel() {
        for phrase in ["launch calculator", "start Calculator", "bring up Calculator", "open the calculator app",
                       "Can you open Calculator please?", "hey hira, fire up safari"] {
            let route = detect(phrase)
            XCTAssertEqual(route?.confidence, .high, phrase)
            XCTAssertEqual(route?.action.kind, .openApplication, phrase)
            XCTAssertNotNil(route?.action.applicationName.map { ["calculator", "safari"].contains($0.lowercased()) }, phrase)
        }
        XCTAssertEqual(detect("open example.com")?.action.url, "https://example.com")
    }

    func testObviousFilePhrasingsResolveWithoutTheModel() {
        let put = detect("put report.pdf in Documents")
        XCTAssertEqual(put?.action.kind, .move)
        XCTAssertEqual(put?.action.path, "report.pdf")
        XCTAssertEqual(put?.action.destination, "Documents")
        XCTAssertEqual(detect("move report.pdf over to Documents")?.action.destination, "Documents")
        let stick = detect("stick this PDF in University")
        XCTAssertEqual(stick?.action.paths, ["Downloads/report.pdf"], "“this PDF” is the recent file")
        XCTAssertEqual(stick?.action.destination, "University")
        let send = detect("send this file to my Projects folder")
        XCTAssertEqual(send?.action.kind, .move)
        XCTAssertEqual(send?.action.destination, "Projects")
        XCTAssertEqual(detect("copy report.pdf to Backup")?.action.kind, .copy)
        XCTAssertEqual(detect("make a folder called Coursework")?.action.path, "Coursework")
        XCTAssertEqual(detect("create Coursework on my Desktop")?.action.path, "Desktop/Coursework")
        XCTAssertEqual(detect("make a Coursework folder in Documents")?.action.path, "Documents/Coursework")
        XCTAssertEqual(detect("make a new folder")?.action.kind, .createFolder, "No name: asked for, not planned")
        for phrase in ["make a new folder on desktop", "set up a directory inside my Desktop"] {
            XCTAssertEqual(detect(phrase)?.action.path, "Desktop/untitled folder")
            XCTAssertEqual(detect(phrase)?.action.usesDefaultFolderName, true)
        }
        for phrase in ["set up a folder on my Desktop named v1.2", "add a folder called v1.2 on the desktop"] {
            XCTAssertEqual(detect(phrase)?.action.path, "Desktop/v1.2")
            XCTAssertEqual(detect(phrase)?.action.usesDefaultFolderName, false)
        }
        let rename = detect("rename this to final.pdf")
        XCTAssertEqual(rename?.action.kind, .rename)
        XCTAssertEqual(rename?.action.path, "Downloads/report.pdf")
        XCTAssertEqual(rename?.action.newName, "final.pdf")
        let delete = detect("delete that file")
        XCTAssertEqual(delete?.action.kind, .delete)
        XCTAssertEqual(delete?.action.path, "Downloads/report.pdf")
    }

    func testReminderPhrasingsParseTitleAndTime() throws {
        let calendar = Calendar.current
        let at4 = try XCTUnwrap(detect("remind me tomorrow at 4"))
        XCTAssertEqual(at4.action.kind, .createReminder)
        XCTAssertNil(at4.action.title, "No title yet: Hira asks for it")
        let due = try XCTUnwrap(at4.action.dueISO8601.flatMap { ISO8601DateFormatter().date(from: $0) })
        XCTAssertEqual(calendar.component(.hour, from: due), 16, "“at 4” means the afternoon")
        XCTAssertNotNil(detect("make a reminder for tomorrow")?.action.dueISO8601)
        XCTAssertNil(detect("make a reminder for tomorrow")?.action.title)
        let titled = try XCTUnwrap(detect("remind me to call Sam tomorrow at 4pm"))
        XCTAssertEqual(titled.action.title, "call Sam")
        XCTAssertEqual(detect("remind me in 2 hours to check the oven")?.action.title, "check the oven")
    }

    func testNonActionsAndCompoundRequestsAreLeftToTheRouter() {
        for phrase in ["what is recursion?", "how do I open Calculator?", "send this file to Sam", "start a timer",
                       "open my OOP notes", "remind me what a mutex is", "move the window to the left",
                       "create a new document", "copy this to the clipboard", "open calculator and type 2+2",
                       "make a folder called Reports and move the PDFs into it", "add this file to the Projects folder"] {
            XCTAssertNil(detect(phrase), phrase)
        }
    }

    func testReferentActionsUseStructuredReferentsAndAskWhenAmbiguous() {
        let one = QuickIntentDetector.detect("open it", environment: .init(referents: ConversationReferents(lastFiles: ["Documents/CV.pdf"])))
        XCTAssertEqual(one?.confidence, .high)
        XCTAssertEqual(one?.action.path, "Documents/CV.pdf")
        let two = ConversationReferents(lastFiles: ["Downloads/a.pdf", "Downloads/b.pdf"])
        let ambiguous = QuickIntentDetector.detect("open it", environment: .init(referents: two))
        XCTAssertEqual(ambiguous?.confidence, .low, "Never guess between several recent files")
        XCTAssertEqual(ambiguous?.options, ["Downloads/a.pdf", "Downloads/b.pdf"])
        XCTAssertEqual(QuickIntentDetector.detect("move them to University", environment: .init(referents: two))?.action.paths,
                       ["Downloads/a.pdf", "Downloads/b.pdf"])
        XCTAssertEqual(QuickIntentDetector.detect("rename that to x.pdf", environment: .init(referents: two))?.confidence, .low)
        let app = QuickIntentDetector.detect("open it", environment: .init(referents: ConversationReferents(lastApplication: "Safari")))
        XCTAssertEqual(app?.action.kind, .openApplication)
        XCTAssertEqual(app?.action.applicationName, "Safari")
    }

    func testRouterTakesFastPathWithoutAnyModelCall() async throws {
        let model = ScriptedModel()
        let router = InteractionRouter(model: model)
        let intent = try await router.route("launch calculator", context: "", environment: environment)
        guard case .simpleAction(let action, _) = intent else { return XCTFail("\(intent)") }
        XCTAssertEqual(action.kind, .openApplication)
        XCTAssertTrue(model.inputs.isEmpty)
        XCTAssertEqual(router.lastSource, .quick)
        let low = try await router.route("open it", context: "",
            environment: .init(referents: ConversationReferents(lastFiles: ["a.pdf", "b.pdf"])))
        guard case .choose(_, let options, _, let slot) = low else { return XCTFail("\(low)") }
        XCTAssertEqual(options, ["a.pdf", "b.pdf"])
        XCTAssertEqual(slot, .path)
    }

    func testInvalidRouterOutputIsRepairedDeterministically() async throws {
        let model = ScriptedModel()
        model.results = [RoutingResult(kind: .action, reply: "Moving", action: RoutedAction(kind: .move, path: "report"))]
        let router = InteractionRouter(model: model)
        let intent = try await router.route("could you move my report into the Archive folder", context: "", environment: environment)
        guard case .simpleAction(let action, _) = intent else { return XCTFail("\(intent)") }
        XCTAssertEqual(action.destination, "Archive", "Destination repaired from the phrasing")
        XCTAssertEqual(model.inputs.count, 1, "No retry needed")
        XCTAssertEqual(router.lastSource, .modelRepaired)
    }

    /// Hallucinations observed from the real on-device model, repaired from the user's own words.
    func testUngroundedModelDetailsAreReplacedByTheUsersWords() {
        func grounded(_ action: RoutedAction, _ input: String) -> RoutedAction { InteractionRouter.grounded(action, input: input) }
        XCTAssertEqual(grounded(RoutedAction(kind: .move, path: "Desktop/chuck report.pdf", destination: "Archive"),
                                "chuck report.pdf into the Archive folder").path, "report.pdf")
        XCTAssertEqual(grounded(RoutedAction(kind: .move, path: "2026-09-25T15:37:56Z (Asia/Dubai)", destination: "Receipts"),
                                "file this under Receipts").path, "this", "The prompt's timestamp is never a file")
        let notes = grounded(RoutedAction(kind: .openFile, applicationName: "TextEdit", path: "Desktop/OOP notes"), "now open my OOP notes")
        XCTAssertNil(notes.applicationName, "No app the user did not ask for")
        XCTAssertEqual(notes.path, "Desktop/OOP notes", "Name is grounded; the builder searches by it")
        let notesApp = grounded(RoutedAction(kind: .openApplication, applicationName: "Notes", path: "OOP notes"), "now open my OOP notes")
        XCTAssertEqual(notesApp.kind, .openFile, "A named document, not the Notes app")
        XCTAssertNil(notesApp.applicationName)
        XCTAssertEqual(grounded(RoutedAction(kind: .openFile, applicationName: "Preview", path: "report.pdf"),
                                "open report.pdf in Preview").applicationName, "Preview", "An app the user named is kept")
        XCTAssertEqual(grounded(RoutedAction(kind: .move, path: "Budget/spreadsheet.xlsx", destination: "Finance"),
                                "shove the budget spreadsheet into Finance").path, "budget spreadsheet")
        XCTAssertEqual(grounded(RoutedAction(kind: .createFolder, path: "Desktop", destination: "Coursework"),
                                "set up a folder named Coursework on the desktop").path, "Desktop/Coursework")
        XCTAssertEqual(QuickIntentDetector.detect("set up a folder named Coursework on the desktop")?.action.path, "Desktop/Coursework")
        XCTAssertEqual(detect("chuck report.pdf into the Archive folder")?.action.path, "report.pdf")
    }

    func testPlannerDropsInventedParentFolders() {
        let goal = "Create a folder called HiraV1Test, create a reminder, and open the HiraV1Test folder in Hira Acceptance Fixture."
        XCTAssertEqual(FoundationTaskPlanner.groundedFolderPath("home/Documents/HiraV1Test", goal: goal), "HiraV1Test")
        XCTAssertEqual(FoundationTaskPlanner.groundedFolderPath("/Users/me/HiraV1Test", goal: goal), "HiraV1Test")
        XCTAssertEqual(FoundationTaskPlanner.groundedFolderPath("Documents/Reports", goal: "make a Reports folder in Documents"),
                       "Documents/Reports", "Parents the user named are kept")
        XCTAssertEqual(FoundationTaskPlanner.groundedFolderPath("/tmp/x/Reports", goal: "create /tmp/x/Reports"), "/tmp/x/Reports")
    }

    func testMissingFieldsGetExactlyOneRetryThenAreAskedFor() async throws {
        let model = ScriptedModel()
        model.results = [RoutingResult(kind: .action, reply: "Moving", action: RoutedAction(kind: .move)),
                         RoutingResult(kind: .action, reply: "Moving", action: RoutedAction(kind: .move))]
        let router = InteractionRouter(model: model)
        let intent = try await router.route("please tidy things up by moving stuff somewhere sensible", context: "",
                                            environment: environment)
        guard case .simpleAction(let action, _) = intent else { return XCTFail("\(intent)") }
        XCTAssertEqual(model.inputs.count, 2, "One bounded retry, never a loop")
        XCTAssertEqual(action.missingSlots, [.sources, .destination])
        XCTAssertEqual(router.lastSource, .modelRetried)
    }

    func testUnsupportedUIActionGoesToPlannerAndUnknownAppIsCaught() async throws {
        let model = ScriptedModel()
        model.results = [RoutingResult(kind: .action, reply: "Working", action: RoutedAction(kind: .uiTask, goal: "type hello")),
                         RoutingResult(kind: .action, reply: "Working", action: RoutedAction(kind: .uiTask, goal: "type hello"))]
        let intent = try await InteractionRouter(model: model).route("type hello in the frontmost document please", context: "")
        guard case .task = intent else { return XCTFail("A UI task without an app is planned, not guessed: \(intent)") }
        var builder = SimpleActionBuilder(files: HiraRuntime(folders: FolderAccessManager(settings: freshSettings()), logger: ActivityLogger()),
                                          referents: ConversationReferents())
        builder.isApplication = { _ in false }
        let prepared = try await builder.build(RoutedAction(kind: .openApplication, applicationName: "Blorbify"), input: "open Blorbify")
        XCTAssertEqual(prepared, .reply("I couldn’t find an app called “Blorbify”."))
    }

    func testMissingFieldsAreFilledByTheNextAnswer() async throws {
        let root = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let note = root.appendingPathComponent("note.txt")
        try put("hello", at: note)
        let model = ScriptedModel()
        model.results = [RoutingResult(kind: .action, reply: "Moving", action: RoutedAction(kind: .move)),
                         RoutingResult(kind: .action, reply: "Moving", action: RoutedAction(kind: .move))]
        let hira = controller(freshSettings { $0.completionBehaviour = .stayOpen }, model: model)
        guard hira.modelAvailable else { throw XCTSkip("Model gate closed") }
        hira.prompt = "please tidy things up by moving stuff somewhere sensible"
        await hira.run()
        await eventually { hira.awaitingInput != nil }
        XCTAssertEqual(hira.clarification?.question, "Which files should I move?")
        hira.prompt = note.path
        await hira.run()
        await eventually { hira.clarification?.question == "Where should I move it?" }
        hira.prompt = root.appendingPathComponent("Box").path
        await hira.run()
        await eventually { finished(hira) && hira.taskOrchestrator.activePlan?.status == .completed }
        XCTAssertTrue(present(root.appendingPathComponent("Box/note.txt")))
        XCTAssertEqual(model.inputs.count, 2, "Answers fill the pending action without re-routing")
    }

    func testAmbiguousReferentAsksWithoutTheModel() async throws {
        let model = ScriptedModel()
        let hira = controller(freshSettings(), model: model)
        hira.conversation.noteFiles(["Downloads/a.pdf", "Downloads/b.pdf"])
        hira.prompt = "delete it"
        await hira.run()
        await eventually { hira.clarification != nil }
        XCTAssertEqual(hira.clarification?.question, "Which one should I delete?")
        XCTAssertEqual(hira.clarification?.options, ["Downloads/a.pdf", "Downloads/b.pdf"])
        XCTAssertTrue(model.inputs.isEmpty)
        XCTAssertNil(hira.taskOrchestrator.activePlan, "Nothing runs until the user chooses")
    }
}

// MARK: - Conversation quality

@MainActor
final class HiraV131ConversationTests: XCTestCase {
    func testMultiTurnSimplifyThenLanguageExampleThenAction() async throws {
        let root = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let notes = root.appendingPathComponent("OOP notes.txt")
        try put("classes", at: notes)
        let model = ScriptedModel()
        model.results = [
            RoutingResult(kind: .conversation, reply: "Polymorphism lets one interface work with many types."),
            RoutingResult(kind: .conversation, reply: "Simply: one name, many forms."),
            RoutingResult(kind: .conversation, reply: "class Dog extends Animal { void speak() { System.out.println(\"Woof\"); } }"),
            RoutingResult(kind: .action, reply: "Opening", action: RoutedAction(kind: .openFile, path: notes.path))
        ]
        let hira = controller(freshSettings { $0.approvalMode = .ask }, model: model)
        guard hira.modelAvailable else { throw XCTSkip("Model gate closed") }
        for (input, expected) in [("what's polymorphism?", "Polymorphism"), ("explain it more simply", "Simply"),
                                  ("give me an example in Java", "class Dog")] {
            hira.prompt = input
            await hira.run()
            await eventually { !hira.isRunning && hira.reply.hasPrefix(expected) }
            XCTAssertTrue(hira.reply.hasPrefix(expected), hira.reply)
        }
        XCTAssertTrue(model.contexts[1].contains("what's polymorphism?"), "“it” = the previous topic")
        XCTAssertTrue(model.contexts[2].contains("Simply: one name"), "The example continues the same conversation")
        XCTAssertTrue(model.contexts[2].contains("what's polymorphism?"))
        hira.prompt = "now open my OOP notes"
        await hira.run()
        await eventually { hira.taskOrchestrator.pendingApproval != nil }
        let plan = try XCTUnwrap(hira.taskOrchestrator.activePlan)
        XCTAssertEqual(plan.origin, .simpleAction, "Conversation → action without the planner")
        guard case .openResource(let path, _) = plan.steps.first?.arguments else { return XCTFail("\(plan.steps)") }
        XCTAssertEqual(path, notes.path)
        XCTAssertTrue(model.contexts[3].contains("Polymorphism"), "The action sees the conversation too")
        hira.taskOrchestrator.stop()
        await eventually { finished(hira) }
        XCTAssertTrue(hira.taskOrchestrator.history.allSatisfy { $0.origin == .simpleAction },
                      "Conversation answers never appear as tasks")
    }

    func testObviousConversationSkipsClassificationButPersonalRequestsDoNot() async throws {
        for phrase in ["What is recursion?", "what's a mutex?", "explain it more simply", "make that simpler",
                       "Give me a Python example.", "give me an example in Java", "why?", "tell me a joke",
                       "write a function that reverses a string in Swift", "what's polymorphism", "how does mathematics help?"] {
            XCTAssertTrue(ConversationDetector.isObviouslyConversational(phrase), phrase)
        }
        for phrase in ["what's in this PDF?", "where is my report", "what's on my calendar today?", "how do I open Calculator?",
                       "now open my OS notes", "move them to University", "is Safari running?", "what's in report.pdf?",
                       "undo that", "remind me to call Sam", "open Calculator"] {
            XCTAssertFalse(ConversationDetector.isObviouslyConversational(phrase), phrase)
        }
        let model = ScriptedModel()
        model.results = [RoutingResult(kind: .conversation, reply: "A mutex lets one thread in at a time.")]
        let router = InteractionRouter(model: model)
        let intent = try await router.route("what's a mutex?", context: "")
        XCTAssertEqual(intent, .conversation("A mutex lets one thread in at a time."))
        XCTAssertEqual(router.lastSource, .conversation)
    }

    func testDegenerateRepliesAreDetectedForTheOneRetry() {
        XCTAssertTrue(FoundationRoutingModel.isDegenerate("void.interface.interface.interface"))
        XCTAssertTrue(FoundationRoutingModel.isDegenerate("the the the the the"))
        XCTAssertFalse(FoundationRoutingModel.isDegenerate("def factorial(n): return 1 if n == 0 else n * factorial(n - 1)"))
        XCTAssertFalse(FoundationRoutingModel.isDegenerate("Polymorphism lets one interface work with many types."))
    }

    func testCodeFencesRenderAsCodeNotMarkdown() {
        let reply = "Here you go:\n```python\ndef f(n):\n    return n\n```\nThat's it."
        XCTAssertEqual(ReplyFormatting.segments(reply), [.prose("Here you go:"), .code("def f(n):\n    return n"), .prose("That's it.")])
        XCTAssertFalse(ReplyFormatting.plainText(reply).contains("```"))
        XCTAssertEqual(ReplyFormatting.segments("```java\nclass A {"), [.code("class A {")], "Streaming, unterminated fence")
        XCTAssertEqual(ReplyFormatting.segments("Plain answer."), [.prose("Plain answer.")])
        XCTAssertEqual(ReplyFormatting.segments("Use <code>def f()</code> here."), [.prose("Use `def f()` here.")])
        XCTAssertTrue(ConversationDetector.isObviouslyConversational("write a python function for factorial"))
    }

    func testAnswersAreAskedToBeConcise() {
        XCTAssertTrue(FoundationRoutingModel.instructions.contains("Keep answers short"))
        XCTAssertTrue(FoundationRoutingModel.instructions.contains("more simply"))
    }
}

// MARK: - Settings effectiveness

@MainActor
final class HiraV131SettingsTests: XCTestCase {
    /// Every control in Settings is live: no constant bindings, no permanently disabled placeholders.
    func testSettingsViewHasNoDeadControls() throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Hira/UI/SettingsView.swift")
        let text = try String(contentsOf: source, encoding: .utf8)
        XCTAssertFalse(text.contains(".constant("), "A Settings control is bound to a constant")
        XCTAssertFalse(text.contains(".disabled(true)"), "A Settings control is permanently disabled")
        // Every persisted setting a view binds to has a consumer outside Settings.
        let bound = Set(text.matches(of: /\$settings\.([A-Za-z]+)/).map { String($0.1) })
        XCTAssertEqual(bound, ["launchAtLogin", "showInMenuBar", "showInDock", "globalShortcut", "completionBehaviour",
                               "approvalMode", "maximumTaskSteps", "filesystemAccessMode", "collisionPolicy",
                               "semanticControlEnabled", "visualFallbackEnabled", "conversationContextEnabled",
                               "storeConversationHistory", "historyEnabled", "actionSummariesEnabled", "appearance",
                               "detailedProgress", "undoRecoveryRetention", "panelTransparency", "localModel", "chatProvider"], "New settings need an effect test here")
    }

    func testPresenceAndAppearanceSettingsTakeEffect() {
        let settings = freshSettings()
        XCTAssertEqual(HiraAppModel.activationPolicy(for: settings), .accessory)
        settings.showInDock = true
        XCTAssertEqual(HiraAppModel.activationPolicy(for: settings), .regular)
        for change in [{ settings.showInMenuBar = false }, { settings.appearance = .dark }] {
            let posted = expectation(forNotification: .hiraPresenceChanged, object: nil)
            change()
            wait(for: [posted], timeout: 1)
        }
        XCTAssertEqual(HiraAppModel.appearance(for: .dark)?.name, .darkAqua)
        XCTAssertNil(HiraAppModel.appearance(for: .system))
        let window = CommandWindowController(controller: AgentController(settings: settings, routingModel: ScriptedModel()),
                                             settings: settings)
        window.applyAppearance()
        XCTAssertEqual(window.panel.appearance?.name, .darkAqua)
        XCTAssertEqual(CommandSurfaceView.stepLineLimit(detailed: true), 3)
        XCTAssertEqual(CommandSurfaceView.stepLineLimit(detailed: false), 1)
        XCTAssertFalse(settings.launchAtLoginStatus.isEmpty, "Launch at login reports the SMAppService state")
        let menu = StatusItemController(settings: settings, onToggle: {}, onHistory: {}, onSettings: {})
        settings.approvalMode = .auto
        XCTAssertTrue(menu.menuTitles.contains("Approval Mode: Auto"))
    }

    func testFileAndApprovalSettingsTakeEffect() throws {
        let settings = freshSettings()
        let folders = FolderAccessManager(settings: settings)
        XCTAssertEqual(try folders.permission().mode, .universal)
        settings.filesystemAccessMode = .restricted
        XCTAssertThrowsError(try folders.permission(), "Restricted mode needs a chosen folder")
        XCTAssertEqual(ApprovalPolicy.requiresPlanReview(TaskPlan(title: "t", userGoal: "g", steps: []), mode: .ask), true)
        XCTAssertEqual(ApprovalPolicy.requiresPlanReview(TaskPlan(title: "t", userGoal: "g", steps: []), mode: .smart), false)
        let composition = TaskOrchestrationComposition(files: HiraRuntime(folders: folders, logger: ActivityLogger()),
            photos: PhotosRuntime(store: nil, logger: ActivityLogger()),
            productivity: ProductivityRuntime(folders: folders, files: HiraRuntime(folders: folders, logger: ActivityLogger()).transactions,
                                              store: nil, logger: ActivityLogger(), automation: AutomationRuntime(store: nil, logger: ActivityLogger())),
            automation: AutomationRuntime(store: nil, logger: ActivityLogger()),
            uiAgent: AgentExecutionLoop(control: UnusedControl(), decisions: UnusedDecisions(), logger: ActivityLogger(), store: nil),
            planner: FoundationTaskPlanner(), refiner: nil, store: nil, settings: settings)
        settings.collisionPolicy = .skip
        XCTAssertEqual(composition.executor.defaultCollisionPolicy, .skip, "Collision choice reaches the executor")
        settings.collisionPolicy = .replace
        XCTAssertEqual(composition.executor.defaultCollisionPolicy, .replace)
    }

    func testControlSettingsApplyToTheNextTaskWithoutRelaunch() async throws {
        let settings = freshSettings { $0.maximumTaskSteps = 12 }
        // Regression: the stepper's didSet clamp used to recurse forever and crash Hira.
        settings.maximumTaskSteps = 40
        XCTAssertEqual(settings.maximumTaskSteps, 25)
        settings.maximumTaskSteps = 0
        XCTAssertEqual(settings.maximumTaskSteps, 1)
        settings.maximumTaskSteps = 12
        let loop = AgentExecutionLoop(control: UnusedControl(), decisions: UnusedDecisions(), logger: ActivityLogger(),
                                      store: nil, settings: settings)
        let target = ApplicationItem(displayName: "Disposable", bundleIdentifier: "com.example.Disposable",
                                     isRunning: true, isFrontmost: true)
        settings.maximumTaskSteps = 3
        settings.visualFallbackEnabled = false
        let task = Task { await loop.start(request: "Press OK", target: target) }
        for _ in 0..<500 where loop.pendingTaskApproval == nil { await Task.yield() }
        XCTAssertEqual(loop.session?.maximumSteps, 3, "Changed limit applies to the next task")
        XCTAssertEqual(loop.session?.allowsVisualFallback, false)
        loop.stop()
        _ = await task.value
        settings.semanticControlEnabled = false
        let blocked = await loop.start(request: "Press OK", target: target)
        XCTAssertEqual(blocked.status, .blocked)
    }

    func testHistoryAndConversationSettingsTakeEffect() async throws {
        let root = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let off = controller(freshSettings { $0.historyEnabled = false })
        off.prompt = "make a folder called \(root.appendingPathComponent("NoHistory").path)"
        await off.run()
        await eventually { finished(off) && off.taskOrchestrator.activePlan != nil }
        XCTAssertTrue(off.taskOrchestrator.history.isEmpty, "History off: nothing recorded")
        let terse = controller(freshSettings { $0.actionSummariesEnabled = false })
        terse.prompt = "make a folder called \(root.appendingPathComponent("Terse").path)"
        await terse.run()
        await eventually { finished(terse) && !terse.taskOrchestrator.history.isEmpty }
        XCTAssertEqual(terse.taskOrchestrator.history.first?.stepSummaries, [])

        // Context off: "open it" has no referent to use, so it is not resolved from memory.
        let model = ScriptedModel()
        let forgetful = controller(freshSettings { $0.conversationContextEnabled = false }, model: model)
        guard forgetful.modelAvailable else { throw XCTSkip("Model gate closed") }
        forgetful.conversation.noteFiles(["Downloads/a.pdf", "Downloads/b.pdf"])
        forgetful.prompt = "open it"
        await forgetful.run()
        await eventually { !forgetful.isRunning }
        XCTAssertEqual(model.inputs.count, 1)
        XCTAssertEqual(forgetful.conversation.promptContext(), "")
        XCTAssertNil(forgetful.clarification?.options.first, "No referent choices offered from disabled context")
    }
}

// MARK: - Undo UX

@MainActor
final class HiraV131UndoUXTests: XCTestCase {
    func testExpandedDeterministicUndoPhrases() {
        for phrase in ["undo", "undo that", "reverse that", "Undo the last change", "revert it"] {
            XCTAssertEqual(DeterministicCommands.match(phrase), .undoLast, phrase)
        }
        for phrase in ["put it back", "put them back", "move it back", "move them back", "Please move those back."] {
            XCTAssertEqual(DeterministicCommands.match(phrase), .putBack, phrase)
        }
        for phrase in ["put the report back in Documents", "move it back to Downloads", "undo my essay edits in Pages"] {
            XCTAssertNil(DeterministicCommands.match(phrase), phrase)
        }
    }

    private func completedPlan(_ capability: AgentCapability, _ arguments: TaskStepArguments, summary: String,
                               finished: Date) throws -> (TaskPlan, [UUID: String]) {
        var plan = try TaskPolicy.validate(TaskPlan(title: summary, userGoal: summary, steps: [
            TaskStep(order: 0, domain: .files, capabilityIdentifier: capability.id, arguments: arguments)]))
        plan.steps[0].status = .completed
        plan.steps[0].resultSummary = summary
        plan.status = .completed
        plan.finishedAt = finished
        return (plan, [plan.steps[0].id: UUID().uuidString])
    }

    func testPutBackUndoesOnlyAClearMostRecentMove() throws {
        let undo = UndoService(store: nil, executor: NoopExecutor())
        XCTAssertEqual(undo.putBackCandidate(), .nothing)
        let (move, moveTokens) = try completedPlan(CapabilityRegistry.organize,
            .organize(FileOrganizeSpec(sources: ["a.pdf"], includeFolders: true, destinationFolder: "Box")),
            summary: "Moved “a.pdf” to Box", finished: Date(timeIntervalSinceNow: -10))
        undo.record(plan: move, tokens: moveTokens)
        guard case .undo(let latest) = undo.putBackCandidate() else { return XCTFail("Most recent move is put back") }
        XCTAssertEqual(latest.id, move.id)
        let (folder, folderTokens) = try completedPlan(CapabilityRegistry.createFolder, .fileMutation(.createFolder(path: "New")),
                                                       summary: "Created folder “New”", finished: Date())
        undo.record(plan: folder, tokens: folderTokens)
        guard case .confirm(let other) = undo.putBackCandidate() else { return XCTFail("Not a move: confirm first") }
        XCTAssertEqual(other.id, folder.id)
    }

    func testAlreadyUndoneStateHidesUndoAndSaysWhatHappened() async throws {
        let root = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        try put("hi", at: root.appendingPathComponent("note.txt"))
        let hira = controller(freshSettings { $0.completionBehaviour = .stayOpen })
        hira.prompt = "move \(root.appendingPathComponent("note.txt").path) into \(root.appendingPathComponent("Archive").path)"
        await hira.run()
        await eventually { finished(hira) && hira.taskOrchestrator.activePlan?.status == .completed }
        let id = try XCTUnwrap(hira.lastTaskID)
        XCTAssertEqual(AgentController.resultSummary(for: hira.taskOrchestrator.activePlan!, memory: [:]),
                       "Moved “note.txt” to Archive.")
        XCTAssertEqual(hira.undoService.transaction(id: id)?.statusLabel, "Undo Available")
        hira.prompt = "put it back"
        await hira.run()
        await eventually { hira.notice != nil || hira.errorMessage != nil }
        XCTAssertEqual(hira.notice, "↶ Moved “note.txt” back")
        XCTAssertNil(hira.lastTaskID, "No active Undo button for an undone change")
        XCTAssertTrue(present(root.appendingPathComponent("note.txt")))
        let record = try XCTUnwrap(hira.undoService.transaction(id: id))
        XCTAssertEqual(record.statusLabel, "Undone")
        XCTAssertFalse(record.canUndo)
        XCTAssertEqual(record.affectedResources, ["note.txt"])
        hira.undo(transactionID: id)
        await eventually { hira.errorMessage != nil }
        XCTAssertEqual(hira.errorMessage, "That can’t be undone.")
    }

    func testBatchSummariesAggregate() {
        let spec = FileOrganizeSpec(sourceFolder: "Downloads", extensions: ["pdf"], destinationFolder: "University")
        XCTAssertEqual(RuntimeTaskCapabilityExecutor.itemPhrase(moved: ["a.pdf"], folders: 0, spec: spec), "“a.pdf”")
        XCTAssertEqual(RuntimeTaskCapabilityExecutor.itemPhrase(moved: Array(repeating: "x.pdf", count: 14), folders: 0, spec: spec), "14 PDFs")
        let screenshots = FileOrganizeSpec(sourceFolder: "Desktop", screenshotsOnly: true, destinationFolder: "Screenshots")
        XCTAssertEqual(RuntimeTaskCapabilityExecutor.itemPhrase(moved: Array(repeating: "s.png", count: 23), folders: 0, spec: screenshots),
                       "23 screenshots")
        let mixed = FileOrganizeSpec(sources: ["a"], includeFolders: true, destinationFolder: "X")
        XCTAssertEqual(RuntimeTaskCapabilityExecutor.itemPhrase(moved: Array(repeating: "i", count: 42), folders: 4, spec: mixed),
                       "42 items (38 files, 4 folders)")
        XCTAssertEqual(RuntimeTaskCapabilityExecutor.displayFolder("Documents/University"), "University")
    }

    func testResultWordingIsPlainLanguage() {
        typealias Executor = RuntimeTaskCapabilityExecutor
        XCTAssertEqual(Executor.resultSummary(for: .move(source: "Downloads/a.pdf", destination: "Documents/University/a.pdf"), renaming: false),
                       "Moved “a.pdf” to University")
        XCTAssertEqual(Executor.resultSummary(for: .move(source: "Desktop/a.pdf", destination: "Desktop/final.pdf"), renaming: true),
                       "Renamed “a.pdf” to “final.pdf”")
        XCTAssertEqual(Executor.resultSummary(for: .createFolder(path: "Desktop/Coursework"), renaming: false),
                       "Created folder “Coursework” in Desktop")
        XCTAssertEqual(Executor.resultSummary(for: .delete(source: "Desktop/old.txt"), renaming: false), "Moved “old.txt” to Hira recovery")
        XCTAssertFalse(Executor.resultSummary(for: .copy(source: "a.txt", destination: "Backup/a.txt"), renaming: false).contains("→"))
    }

    func testUndoneDescriptionsMirrorTheResult() {
        XCTAssertEqual(HiraTransaction.undoneDescription(forSummary: "Moved 14 PDFs to University."), "Moved 14 PDFs back")
        XCTAssertEqual(HiraTransaction.undoneDescription(forSummary: "Renamed “a.pdf” to “final.pdf”"),
                       "Renamed “final.pdf” back to “a.pdf”")
        XCTAssertEqual(HiraTransaction.undoneDescription(forSummary: "Moved “a.pdf” to Hira recovery"), "Restored “a.pdf”")
        XCTAssertEqual(HiraTransaction.undoneDescription(forSummary: "Created folder “Box” in Desktop"),
                       "Removed folder “Box” from Desktop")
        XCTAssertEqual(HiraTransaction.undoneDescription(forSummary: "Copied 3 files to Backup"), "Removed the copied 3 files")
    }
}

// MARK: - Menu bar

@MainActor
final class HiraV131MenuBarTests: XCTestCase {
    func testRoundTemplateAssetsAreCrispAtEveryScale() throws {
        for name in [StatusItemController.imageName, StatusItemController.attentionImageName] {
            let image = try XCTUnwrap(NSImage(named: name), name)
            XCTAssertTrue(image.isTemplate, "\(name) adapts to light and dark menu bars")
            XCTAssertEqual(image.size, NSSize(width: 18, height: 18))
            XCTAssertTrue(Set(image.representations.map(\.pixelsWide)).isSuperset(of: [18, 36]))
            let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Hira/Assets.xcassets/\(name).imageset")
            for (suffix, pixels) in [("", 18), ("@2x", 36), ("@3x", 54)] {
                let source = try XCTUnwrap(NSImage(contentsOf: folder.appendingPathComponent("\(name)\(suffix).png")))
                XCTAssertEqual(source.representations.first?.pixelsWide, pixels,
                               "\(name)\(suffix): native art per scale, not a downscaled app icon")
            }
            let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 36, pixelsHigh: 36, bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            image.draw(in: NSRect(x: 0, y: 0, width: 36, height: 36))
            NSGraphicsContext.restoreGraphicsState()
            func alpha(_ x: Int, _ y: Int) -> CGFloat { rep.colorAt(x: x, y: y)?.alphaComponent ?? 0 }
            for corner in [(0, 0), (35, 0), (0, 35), (35, 35), (2, 2), (2, 33)] {
                XCTAssertEqual(alpha(corner.0, corner.1), 0, "\(name): round, never a square plate")
            }
            XCTAssertGreaterThan(alpha(18, 30), 0.9, "\(name): solid orb body")
            XCTAssertGreaterThan(alpha(26, 26), 0.9, "\(name): solid orb body")
            XCTAssertGreaterThan(alpha(3, 18), 0.3, "\(name): fills nearly the full canvas (not too small)")
        }
    }

    func testClicksMenuAndStaticAttentionState() throws {
        let settings = freshSettings()
        var toggles = 0
        let item = StatusItemController(settings: settings, onToggle: { toggles += 1 }, onHistory: {}, onSettings: {})
        item.setVisible(true)
        defer { item.setVisible(false) }
        let button = try XCTUnwrap(item.statusItem?.button)
        button.performClick(nil)
        XCTAssertEqual(toggles, 1, "Left click toggles the panel")
        XCTAssertEqual(item.menuTitles, ["Show Hira", "History", "Settings…", "—", "Approval Mode: Smart", "—", "Quit Hira"],
                       "Right click shows the small menu")
        XCTAssertNil(item.statusItem?.menu, "Left click stays a direct toggle")
        item.setState(.needsAttention)
        XCTAssertEqual(item.state, .needsAttention)
        XCTAssertEqual(button.toolTip, "Hira needs your attention")
        item.setState(.idle)
        XCTAssertEqual(button.toolTip, "Ask Hira")
        XCTAssertFalse(HiraAppModel.needsAttention(AgentController(settings: settings, routingModel: ScriptedModel())))
        XCTAssertEqual(HiraAppModel.activationPolicy(for: settings), .accessory, "No Dock icon by default")
    }
}

// MARK: - Verifier cleanup ownership

@MainActor
final class HiraV131VerifierCleanupTests: XCTestCase {
    func testFixtureOwnershipNeverMatchesUserDocuments() {
        let root = URL(fileURLWithPath: "/tmp/HiraReleaseAcceptance", isDirectory: true)
        XCTAssertTrue(FixtureWindowCleanup.isOwned(document: "file:///private/tmp/HiraReleaseAcceptance/wiring-v2.pdf", fixtureRoot: root))
        XCTAssertTrue(FixtureWindowCleanup.isOwned(document: "/tmp/HiraReleaseAcceptance/Sub/a.pdf", fixtureRoot: root))
        XCTAssertFalse(FixtureWindowCleanup.isOwned(document: "file:///private/tmp/HiraReleaseAcceptanceOther/a.pdf", fixtureRoot: root))
        XCTAssertFalse(FixtureWindowCleanup.isOwned(document: "file:///Users/someone/Documents/Thesis.pdf", fixtureRoot: root))
        XCTAssertFalse(FixtureWindowCleanup.isOwned(document: nil, fixtureRoot: root), "Untitled windows are never closed")
    }
}

// MARK: - UI effects (libraries.dev Beam port, Siri glow)

@MainActor
final class HiraV131EffectsTests: XCTestCase {
    func testCompactInputHint() {
        XCTAssertEqual(CommandSurfaceLayout.inlineHint, "Ask Hira")
    }

    func testBorderBeamUsesTheMdPresetNumbers() {
        let dark = BeamTuning(dark: true, variant: .colorful)
        XCTAssertEqual(dark.strokeOpacity, 0.26)
        XCTAssertEqual(dark.innerOpacity, 0.42)
        XCTAssertEqual(dark.bloomOpacity, 0.24)
        XCTAssertEqual(dark.borderBlobs.count, 9)
        XCTAssertEqual(BeamTuning(dark: true, variant: .mono).strokeOpacity, 0.13, accuracy: 1e-9, "mono halves opacity")
        for variant in BorderBeam.ColorVariant.allCases { XCTAssertEqual(BeamTuning.palettes[variant]?.count, 9) }
        XCTAssertEqual(CommandSurfaceLayout.beamStrength, 0.24)
    }
}
