import AppKit
import SwiftUI
import XCTest
@testable import Hira

// MARK: - Shared test support

@MainActor
private func isolatedSettings(_ configure: (HiraSettings) -> Void = { _ in }) -> HiraSettings {
    let settings = HiraSettings(defaults: UserDefaults(suiteName: "HiraV13Tests.\(UUID().uuidString)")!)
    configure(settings)
    return settings
}

/// Scripted routing model: returns queued results and records the context it was given.
@MainActor
private final class ScriptedRoutingModel: RoutingModel {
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
                onPartialReply: @escaping @MainActor (String) -> Void) async throws -> String {
        onPartialReply("It is about \(document.prefix(20))")
        return "It is about \(document.prefix(20))"
    }
}

@MainActor
private final class UniversalFolders: FolderPermissionProviding {
    let selectedURL: URL? = nil
    func permission() throws -> RuntimePermission { .universal() }
}

@MainActor
private final class NoDecisions: UIAgentDecisionProviding {
    func decision(for context: UIAgentStepContext) async throws -> UIAgentDecision { throw ControlRuntimeError.unsupported }
}

@MainActor
private func makeExecutor(store: RuntimeStore, collision: CollisionPolicy = .keepBoth) -> (HiraRuntime, RuntimeTaskCapabilityExecutor) {
    let logger = ActivityLogger(store: store)
    let folders = UniversalFolders()
    let files = HiraRuntime(folders: folders, logger: logger, store: store)
    let automation = AutomationRuntime(store: store, logger: logger)
    let productivity = ProductivityRuntime(folders: folders, files: files.transactions, store: store,
                                           logger: logger, automation: automation)
    let executor = RuntimeTaskCapabilityExecutor(files: files, photos: PhotosRuntime(store: store, logger: logger),
        productivity: productivity, automation: automation,
        uiAgent: AgentExecutionLoop(control: ControlRuntime(logger: logger), decisions: NoDecisions(), logger: logger, store: store),
        defaultCollision: { collision })
    return (files, executor)
}

private func temporaryFolder(_ name: String = "HiraV13") throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func write(_ text: String, to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
}

private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

@MainActor
private func waitUntil(_ timeout: TimeInterval = 10, _ condition: () -> Bool) async {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition(), Date() < deadline { try? await Task.sleep(for: .milliseconds(10)) }
}

private func step(_ order: Int, _ capability: AgentCapability, _ arguments: TaskStepArguments,
                  domain: TaskDomain = .files) -> TaskStep {
    TaskStep(order: order, domain: domain, capabilityIdentifier: capability.id, arguments: arguments)
}

// MARK: - Conversation and routing

@MainActor
final class HiraV13ConversationTests: XCTestCase {
    func testHiddenPanelResumesBrieflyThenClearsOnlyChatState() async throws {
        let controller = AgentController(settings: isolatedSettings(), routingModel: ScriptedRoutingModel())
        let window = CommandWindowController(controller: controller, settings: controller.settings)
        window.resetDelay = .milliseconds(180)
        window.show()
        controller.prompt = "my name is Alex"
        await controller.run()
        await waitUntil { !controller.isRunning }
        controller.conversation.noteFiles(["Receipts/Train-ticket.pdf"])
        controller.prompt = "unfinished draft"
        window.hide()
        window.show()
        try await Task.sleep(for: .milliseconds(240))
        XCTAssertEqual(controller.prompt, "unfinished draft")
        XCTAssertEqual(controller.reply, "Hello, Alex.")
        window.hide()
        try await Task.sleep(for: .milliseconds(240))
        window.show()
        XCTAssertTrue(controller.prompt.isEmpty)
        XCTAssertTrue(controller.reply.isEmpty)
        XCTAssertTrue(controller.conversation.transcript.isEmpty)
        XCTAssertTrue(controller.conversation.turns.isEmpty)
        XCTAssertEqual(controller.conversation.referents.lastFiles, ["Receipts/Train-ticket.pdf"])
        XCTAssertEqual(controller.conversation.nameAnswer(to: "what is my name"), "Your name is Alex.")
        window.hide()
    }

    func testNameRecallUsesUserIntroductionAndHonorsReset() {
        let session = ConversationSession(settings: isolatedSettings())
        session.recordUser("im fateen")
        XCTAssertEqual(session.nameAnswer(to: "what is my name"), "Your name is Fateen.")
        session.recordAssistant("Hello, Fateen.")
        XCTAssertEqual(session.nameAnswer(to: "whats my name"), "Your name is Fateen.")
        session.recordUser("Call me Noor.")
        XCTAssertEqual(session.nameAnswer(to: "What's my name?"), "Your name is Noor.")
        session.reset()
        XCTAssertFalse(session.nameAnswer(to: "what is my name")!.contains("Noor"))
    }

    func testProviderChoicesFollowMemoryAndPersist() {
        XCTAssertEqual(LocalChatModel.choices(memory: 8 << 30), [.small])
        XCTAssertEqual(LocalChatModel.choices(memory: 16 << 30), [.small, .medium])
        XCTAssertEqual(LocalChatModel.choices(memory: 32 << 30).last, .large)
        XCTAssertEqual(LocalChatModel.choices(memory: 64 << 30).last, .extraLarge)
        let defaults = UserDefaults(suiteName: "ProviderTest-" + UUID().uuidString)!
        let settings = HiraSettings(defaults: defaults)
        settings.chatProvider = .local
        settings.localModel = .small
        XCTAssertEqual(HiraSettings(defaults: defaults).chatProvider, .local)
        XCTAssertEqual(HiraSettings(defaults: defaults).localModel, .small)
    }

    func testLiveAlternativeChatProvider() async throws {
        guard let raw = ProcessInfo.processInfo.environment["HIRA_TEST_CHAT_PROVIDER"],
              let provider = ChatProvider(rawValue: raw) else { throw XCTSkip("Select a live chat provider to test.") }
        let settings = isolatedSettings()
        settings.chatProvider = provider
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = LocalModelLibrary(root: root)
        if provider == .local {
            settings.localModel = .small
            try await library.install(.small)
            XCTAssertTrue(LocalModelLibrary(root: root).installed.contains(.small))
        }
        let model = AlternativeModel(settings: settings, library: library)
        let result = try await model.converse(input: "What is the project called? Reply with its name.", context: "The user named the project Cedar.") { _ in }
        XCTAssertTrue(result.lowercased().contains("cedar"), result)
        let route = try await model.route(input: "What is the project called?", context: "The user named the project Cedar.") { _ in }
        XCTAssertEqual(route.kind, .conversation)
        XCTAssertTrue(route.reply.lowercased().contains("cedar"), route.reply)
        if provider == .local {
            try library.delete(.small)
            XCTAssertTrue(LocalModelLibrary(root: root).installed.isEmpty)
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
        }
    }

    func testTranscriptAndSavedFactsHaveSeparateLifetimes() throws {
        let store = try RuntimeStore(inMemory: true)
        let settings = isolatedSettings()
        let session = ConversationSession(store: store, settings: settings)
        let first = String(repeating: "Cedar ", count: 200)
        session.recordUser(first)
        for index in 0..<20 { session.recordAssistant("Turn " + String(index)) }
        XCTAssertEqual(session.transcript.first?.text, first)
        XCTAssertTrue(session.answerContext(for: "Where was Cedar mentioned?").contains("Cedar"))
        try session.replaceMemories(["My editor is Nova."])
        session.reset()
        XCTAssertTrue(session.transcript.isEmpty)
        let reopened = ConversationSession(store: store, settings: settings)
        XCTAssertTrue(reopened.answerContext(for: "Which editor?").contains("Nova"))
        settings.conversationContextEnabled = false
        XCTAssertEqual(reopened.answerContext(for: "Which editor?"), "")
        try reopened.replaceMemories([])
        XCTAssertTrue(ConversationSession(store: store, settings: settings).memories.isEmpty)
    }

    func testQuitCommandCannotFallThroughToLaunch() async {
        let model = ScriptedRoutingModel()
        let controller = AgentController(settings: isolatedSettings(), routingModel: model)
        XCTAssertEqual(DeterministicCommands.match("Close WhatsApp"), .quitApp("whatsapp"))
        XCTAssertEqual(DeterministicCommands.match("Please don’t close WhatsApp"), .leaveAlone)
        controller.prompt = "quit Hira nonexistent test app"
        await controller.run()
        await waitUntil { !controller.isRunning }
        XCTAssertTrue(controller.reply.contains("couldn’t find"))
        XCTAssertEqual(controller.conversation.transcript.map(\.role), [.user, .assistant])
        XCTAssertTrue(model.inputs.isEmpty)
        XCTAssertNil(controller.taskOrchestrator.activePlan)
    }

    func testDeterministicHiraCommandsNeverUseTheModel() {
        for phrase in ["undo", "Undo that", "undo that.", "reverse that", "Hira, undo"] {
            XCTAssertEqual(DeterministicCommands.match(phrase), .undoLast, phrase)
        }
        // "Put them back" undoes only when the latest change is a clear match (see HiraV131UndoUXTests).
        for phrase in ["Actually put them back", "put it back", "move them back"] {
            XCTAssertEqual(DeterministicCommands.match(phrase), .putBack, phrase)
        }
        XCTAssertEqual(DeterministicCommands.match("settings"), .openSettings)
        XCTAssertEqual(DeterministicCommands.match("open Hira settings"), .openSettings)
        XCTAssertEqual(DeterministicCommands.match("show history"), .openHistory)
        XCTAssertEqual(DeterministicCommands.match("stop"), .stop)
        XCTAssertEqual(DeterministicCommands.match("cancel"), .stop)
        for phrase in ["undo the changes to my essay in Pages", "what is undo in git?", "open safari", "stop words in NLP"] {
            XCTAssertNil(DeterministicCommands.match(phrase), phrase)
        }
    }

    func testOpenAppsQuestionUsesCurrentMacApplications() async {
        let controller = AgentController(settings: isolatedSettings(), routingModel: ScriptedRoutingModel())
        controller.prompt = "what apps are open"
        await controller.run()
        await waitUntil { !controller.isRunning && !controller.reply.isEmpty }
        XCTAssertEqual(controller.interactionKind, .hiraCommand)
        for app in controller.automation.runningApplications {
            XCTAssertTrue(controller.reply.contains(app.displayName))
        }
        XCTAssertFalse(controller.reply.isEmpty)
    }

    func testConversationIsAnsweredWithoutPlannerOrExecution() async throws {
        let model = ScriptedRoutingModel()
        model.results = [RoutingResult(kind: .conversation, reply: "Recursion is when a function calls itself.")]
        let controller = AgentController(settings: isolatedSettings(), routingModel: model)
        guard controller.modelAvailable else { throw XCTSkip("Model gate closed") }
        controller.prompt = "What is recursion?"
        await controller.run()
        await waitUntil { !controller.isRunning && !controller.reply.isEmpty }
        XCTAssertEqual(controller.reply, "Recursion is when a function calls itself.")
        XCTAssertNil(controller.taskOrchestrator.activePlan, "No task plan for a conversation")
        XCTAssertTrue(controller.taskOrchestrator.history.isEmpty)
        XCTAssertTrue(controller.undoService.transactions.isEmpty)
        XCTAssertEqual(controller.prompt, "", "Field is ready for the next question")
    }

    func testInformationalAnswerNeverExecutesEvenIfItMentionsActions() {
        let result = RoutingResult(kind: .conversation, reply: "To delete files, drag them to the Trash.",
            action: RoutedAction(kind: .delete, path: "Desktop/important.pdf"))
        XCTAssertEqual(InteractionRouter.intent(from: result, input: "how do I delete files?", context: ""),
                       .conversation("To delete files, drag them to the Trash."))
    }

    func testFollowUpReceivesBoundedPriorContext() async throws {
        let model = ScriptedRoutingModel()
        model.results = [RoutingResult(kind: .conversation, reply: "Recursion is a function calling itself."),
                         RoutingResult(kind: .conversation, reply: "def f(n): return 1 if n == 0 else n * f(n-1)")]
        let controller = AgentController(settings: isolatedSettings(), routingModel: model)
        guard controller.modelAvailable else { throw XCTSkip("Model gate closed") }
        controller.prompt = "What's recursion?"
        await controller.run()
        await waitUntil { !controller.isRunning && !controller.reply.isEmpty }
        controller.prompt = "Give me a Python example."
        await controller.run()
        await waitUntil { !controller.isRunning && controller.reply.hasPrefix("def") }
        XCTAssertTrue(model.contexts[1].contains("What's recursion?"))
        XCTAssertTrue(model.contexts[1].contains("Recursion is a function calling itself."))
        XCTAssertTrue(controller.reply.hasPrefix("def"))
    }

    func testReferentsResolveItAndThem() {
        let single = SimpleActionBuilder(files: HiraRuntime(folders: UniversalFolders(), logger: ActivityLogger()),
            referents: ConversationReferents(lastFiles: ["Documents/CV_2026.pdf"]))
        XCTAssertEqual(single.substitutingReferents(in: RoutedAction(kind: .openFile, path: "it"), input: "Open it.").path,
                       "Documents/CV_2026.pdf")
        let group = SimpleActionBuilder(files: HiraRuntime(folders: UniversalFolders(), logger: ActivityLogger()),
            referents: ConversationReferents(lastFiles: ["Downloads/a.pdf", "Downloads/b.pdf"]))
        let moved = group.substitutingReferents(in: RoutedAction(kind: .move, paths: ["them"], destination: "Documents/University"),
                                                input: "move them into University")
        XCTAssertEqual(moved.paths, ["Downloads/a.pdf", "Downloads/b.pdf"])
        // Ambiguous single reference is never guessed.
        XCTAssertNil(group.substitutingReferents(in: RoutedAction(kind: .openFile, path: "it"), input: "open it").path)
    }

    func testPhrasingFallbackFillsOnlyBlankFields() {
        let open = SimpleActionBuilder.fillingFromPhrasing(RoutedAction(kind: .openApplication), input: "Open Calculator")
        XCTAssertEqual(open.applicationName, "Calculator")
        let kept = SimpleActionBuilder.fillingFromPhrasing(RoutedAction(kind: .openApplication, applicationName: "Safari"),
                                                           input: "open the browser")
        XCTAssertEqual(kept.applicationName, "Safari", "Model-provided fields are never overwritten")
        let move = SimpleActionBuilder.fillingFromPhrasing(RoutedAction(kind: .move),
                                                           input: "Move /tmp/HiraBlackBox/note.txt into /tmp/HiraBlackBox/Archive")
        XCTAssertEqual(move.path, "/tmp/HiraBlackBox/note.txt")
        XCTAssertEqual(move.destination, "/tmp/HiraBlackBox/Archive")
        let filter = SimpleActionBuilder.fillingFromPhrasing(RoutedAction(kind: .move, sourceFolder: "Downloads", fileExtension: "pdf"),
                                                             input: "move all PDFs from Downloads into Documents/PDFs")
        XCTAssertNil(filter.path, "A filter phrase is never mistaken for a file path")
        XCTAssertEqual(filter.destination, "Documents/PDFs")
        let rename = SimpleActionBuilder.fillingFromPhrasing(RoutedAction(kind: .rename), input: "rename the Hira folder to Archive")
        XCTAssertEqual(rename.path, "Hira")
        XCTAssertEqual(rename.newName, "Archive")
    }

    func testOrganisePhrasingSafetyNetAndReminderTitle() {
        let screenshots = SimpleActionBuilder.organiseAction(from: "move all screenshots from my Desktop into Screenshots")
        XCTAssertEqual(screenshots?.kind, .move)
        XCTAssertEqual(screenshots?.sourceFolder, "Desktop")
        XCTAssertEqual(screenshots?.destination, "Screenshots")
        XCTAssertEqual(screenshots?.screenshotsOnly, true)
        let pdfs = SimpleActionBuilder.organiseAction(from: "copy every PDF in Downloads to Documents/PDFs")
        XCTAssertEqual(pdfs?.kind, .copy)
        XCTAssertEqual(pdfs?.fileExtension, "pdf")
        XCTAssertEqual(pdfs?.destination, "Documents/PDFs")
        XCTAssertNil(SimpleActionBuilder.organiseAction(from: "create a folder, add a reminder, and open it"))
        XCTAssertEqual(InteractionRouter.intent(from: RoutingResult(kind: .task, reply: ""),
                                                input: "move all screenshots from my Desktop into Screenshots", context: ""),
                       .simpleAction(screenshots!, status: "Moving…"), "A plain organise request never needs the planner")
        let reminder = SimpleActionBuilder.fillingFromPhrasing(RoutedAction(kind: .createReminder), input: "remind me tomorrow to call mum")
        XCTAssertEqual(reminder.title, "call mum")
    }

    func testWildcardPathBecomesDeterministicFilter() {
        let pdfs = SimpleActionBuilder.fillingFromPhrasing(RoutedAction(kind: .move, path: "Downloads/*.pdf", destination: "Documents/PDFs"),
                                                           input: "Move all the PDFs from Downloads into Documents/PDFs")
        XCTAssertNil(pdfs.path)
        XCTAssertEqual(pdfs.sourceFolder, "Downloads")
        XCTAssertEqual(pdfs.fileExtension, "pdf")
        let named = SimpleActionBuilder.fillingFromPhrasing(RoutedAction(kind: .copy, path: "Desktop/*report*", destination: "Archive"),
                                                            input: "copy the report files on my desktop to Archive")
        XCTAssertEqual(named.sourceFolder, "Desktop")
        XCTAssertEqual(named.nameContains, "report")
    }

    func testBareFolderPathWithFilterPhrasingBecomesFilter() {
        let move = SimpleActionBuilder.fillingFromPhrasing(RoutedAction(kind: .move, path: "Downloads", destination: "Documents/PDFs"),
                                                           input: "Move all the PDFs from Downloads into Documents/PDFs")
        XCTAssertNil(move.path)
        XCTAssertEqual(move.sourceFolder, "Downloads")
        XCTAssertEqual(move.fileExtension, "pdf")
        XCTAssertEqual(move.destination, "Documents/PDFs")
    }

    func testPlannerPrunesUnusedDiscoveryButKeepsRequestedSearch() {
        let list = TaskStep(order: 0, domain: .files, capabilityIdentifier: "file.list", arguments: .none)
        let search = TaskStep(order: 1, domain: .files, capabilityIdentifier: "file.search", arguments: .fileQuery("wiring"))
        let open = TaskStep(order: 2, domain: .applications, capabilityIdentifier: "app.openFile",
                            arguments: .openResource(path: "{{latestFile}}", applicationName: "Preview"), dependencies: [search.id])
        let pruned = FoundationTaskPlanner.pruningUnusedDiscovery([list, search, open], goal: "Find the newest wiring PDF and open it in Preview")
        var openUsingBoth = open
        openUsingBoth.dependencies = [list.id, search.id]
        let superseded = FoundationTaskPlanner.pruningUnusedDiscovery([list, search, openUsingBoth], goal: "Find the newest wiring PDF and open it in Preview")
        XCTAssertEqual(superseded.map(\.capabilityIdentifier), ["file.search", "app.openFile"], "A later search supersedes the listing")
        XCTAssertEqual(superseded.last?.dependencies, [search.id])
        var searchAfterList = search
        searchAfterList.dependencies = [list.id]
        XCTAssertEqual(FoundationTaskPlanner.pruningUnusedDiscovery([list, searchAfterList, open], goal: "Find the newest wiring PDF and open it in Preview")
            .map(\.capabilityIdentifier), ["file.search", "app.openFile"], "A search never consumes a listing")
        XCTAssertEqual(pruned.map(\.capabilityIdentifier), ["file.search", "app.openFile"])
        XCTAssertEqual(pruned.map(\.order), [0, 1])
        let junk = TaskStep(order: 0, domain: .files, capabilityIdentifier: "file.search", arguments: .fileQuery("Trip"))
        let create = TaskStep(order: 1, domain: .files, capabilityIdentifier: "file.createFolder", arguments: .fileMutation(.createFolder(path: "Trip")))
        XCTAssertEqual(FoundationTaskPlanner.pruningUnusedDiscovery([junk, create], goal: "Create a folder called Trip").map(\.capabilityIdentifier),
                       ["file.createFolder"])
        let findOnly = TaskStep(order: 0, domain: .files, capabilityIdentifier: "file.search", arguments: .fileQuery("CV"))
        XCTAssertEqual(FoundationTaskPlanner.pruningUnusedDiscovery([findOnly], goal: "Find my latest CV").count, 1,
                       "A requested search is the outcome, never pruned")
    }

    func testPlannerDropsListingNoStepConsumesAndUnrequestedUIControl() {
        let list = TaskStep(order: 0, domain: .files, capabilityIdentifier: "file.list", arguments: .none)
        var create = TaskStep(order: 1, domain: .files, capabilityIdentifier: "file.createFolder", arguments: .fileMutation(.createFolder(path: "Trip")))
        create.dependencies = [list.id]
        let open = TaskStep(order: 2, domain: .applications, capabilityIdentifier: "app.openFile",
                            arguments: .openResource(path: "Trip", applicationName: "Finder"), dependencies: [create.id])
        let ui = TaskStep(order: 3, domain: .uiControl, capabilityIdentifier: "ui.performTask",
                          arguments: .uiTask(applicationName: "Finder", bundleIdentifier: nil, goal: "Look at the folder"))
        let goal = "Create a folder called Trip and open it in Finder"
        let pruned = FoundationTaskPlanner.pruningUnrequestedUITasks(FoundationTaskPlanner.pruningUnusedDiscovery([list, create, open, ui], goal: goal), goal: goal)
        XCTAssertEqual(pruned.map(\.capabilityIdentifier), ["file.createFolder", "app.openFile"])
        XCTAssertTrue(pruned[0].dependencies.isEmpty)
        let typing = TaskStep(order: 0, domain: .uiControl, capabilityIdentifier: "ui.performTask",
                              arguments: .uiTask(applicationName: "TextEdit", bundleIdentifier: nil, goal: "Type hello"))
        XCTAssertEqual(FoundationTaskPlanner.pruningUnrequestedUITasks([typing], goal: "Write hello into TextEdit").count, 1,
                       "Requested in-app work is kept")
    }

    func testRepeatedReplyIsDetected() {
        let context = "Earlier in this conversation (for reference only):\n- You replied: Recursion is a programming concept where a function calls itself to solve problems."
        XCTAssertTrue(FoundationRoutingModel.repeatsContext("Recursion is a programming concept where a function calls itself to solve problems.", context: context))
        XCTAssertFalse(FoundationRoutingModel.repeatsContext("def factorial(n): return 1 if n == 0 else n * factorial(n - 1)", context: context))
        XCTAssertFalse(FoundationRoutingModel.repeatsContext(
            "Recursion is a programming concept where a function calls itself to solve problems. For example: def f(n): return 1 if n == 0 else n * f(n - 1)",
            context: context), "Restating and then adding an example is a real answer")
    }

    func testApplicationNameIndexFindsSystemApps() {
        let index = ApplicationService.buildNameIndex()
        XCTAssertEqual(index["calculator"]?.lastPathComponent, "Calculator.app")
        XCTAssertNotNil(ApplicationService().installedApplication(named: "Calculator"))
    }

    func testConversationToActionToExplanation() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = ScriptedRoutingModel()
        let target = root.appendingPathComponent("Reports").path
        // The two actions are obvious (explicit paths), so they take the model-free fast path.
        model.results = [
            RoutingResult(kind: .conversation, reply: "A folder groups files."),
            RoutingResult(kind: .conversation, reply: "It failed because the file does not exist.")
        ]
        let controller = AgentController(settings: isolatedSettings { $0.approvalMode = .smart }, routingModel: model)
        guard controller.modelAvailable else { throw XCTSkip("Model gate closed") }
        for input in ["What is a folder?", "Make a folder called \(target)",
                      "Move \(root.appendingPathComponent("missing.pdf").path) into \(target)"] {
            controller.prompt = input
            await controller.run()
            await waitUntil { !controller.isRunning && (controller.taskOrchestrator.activePlan?.status.isTerminal ?? true) }
        }
        XCTAssertTrue(exists(URL(fileURLWithPath: target)), "Smart mode created the folder without a review")
        controller.prompt = "why did that fail?"
        await controller.run()
        await waitUntil { !controller.isRunning && controller.reply.contains("failed") }
        XCTAssertTrue(model.contexts.last?.contains("Last error:") == true, "Explanation sees the failure")
        XCTAssertEqual(model.inputs.count, 2, "Only the two questions used the model")
    }

    func testConversationContextIsBounded() {
        let session = ConversationSession(settings: isolatedSettings())
        for index in 0..<80 {
            session.recordUser("Question \(index) " + String(repeating: "x", count: 2_000))
            session.recordAssistant("Answer \(index)")
        }
        session.noteFiles((0..<100).map { "Documents/file\($0).txt" })
        XCTAssertLessThanOrEqual(session.turns.count, ConversationSession.maximumTurns)
        XCTAssertTrue(session.turns.allSatisfy { $0.text.count <= ConversationSession.turnCharacters })
        XCTAssertLessThanOrEqual(session.referents.lastFiles.count, ConversationSession.maximumFiles)
        XCTAssertLessThanOrEqual(session.promptContext().count, ConversationSession.promptCharacters)
        XCTAssertTrue(session.promptContext().contains("Answer 79"))
    }

    func testConversationHistoryIsStoredOnlyWhenEnabledAndRedacted() throws {
        let store = try RuntimeStore(inMemory: true)
        let off = ConversationSession(store: store, settings: isolatedSettings())
        off.recordUser("hello")
        XCTAssertTrue(off.storedHistory.isEmpty)
        let on = ConversationSession(store: store, settings: isolatedSettings { $0.storeConversationHistory = true })
        on.recordUser("my password is hunter2")
        XCTAssertEqual(on.storedHistory.first?.text, "[Sensitive request omitted]")
    }
}

// MARK: - Approval modes

@MainActor
private final class OnePlanPlanner: TaskPlanning {
    var plan: TaskPlan
    init(_ plan: TaskPlan) { self.plan = plan }
    func plan(goal: String) async throws -> TaskPlan { plan }
}

@MainActor
private final class RecordingExecutor: TaskCapabilityExecuting {
    private(set) var executed: [String] = []
    func execute(step: TaskStep, memory: TaskMemory) async throws -> TaskStepResult {
        executed.append(step.capabilityIdentifier)
        return TaskStepResult(summary: "done \(step.capabilityIdentifier)", rollbackToken: step.reversible ? "t" : nil)
    }
    func rollback(step: TaskStep, token: String) async throws {}
    func cancelActiveWork() async {}
}

@MainActor
final class HiraV13ApprovalTests: XCTestCase {
    private let createFolder = step(0, CapabilityRegistry.createFolder, .fileMutation(.createFolder(path: "Reports")))
    private func submit(_ order: Int) -> TaskStep {
        step(order, CapabilityRegistry.performUITask,
             .uiTask(applicationName: "Hira Acceptance Fixture", bundleIdentifier: nil, goal: "Press Submit"), domain: .uiControl)
    }

    func testPolicyMatrix() throws {
        let plan = try TaskPolicy.validate(TaskPlan(title: "t", userGoal: "g", steps: [createFolder, submit(1)]))
        let (safe, external) = (plan.steps[0], plan.steps[1])
        let delete = try TaskPolicy.validate(TaskPlan(title: "d", userGoal: "g",
            steps: [step(0, CapabilityRegistry.delete, .fileMutation(.delete(source: "a.txt")))])).steps[0]
        XCTAssertTrue(ApprovalPolicy.requiresPlanReview(plan, mode: .ask))
        XCTAssertFalse(ApprovalPolicy.requiresPlanReview(plan, mode: .smart))
        XCTAssertFalse(ApprovalPolicy.requiresPlanReview(plan, mode: .auto))
        for mode in ApprovalMode.allCases {
            XCTAssertFalse(ApprovalPolicy.requiresStepApproval(safe, mode: mode, autoIrreversible: false), "\(mode)")
        }
        XCTAssertTrue(ApprovalPolicy.requiresStepApproval(external, mode: .ask, autoIrreversible: true))
        XCTAssertTrue(ApprovalPolicy.requiresStepApproval(external, mode: .smart, autoIrreversible: true))
        XCTAssertTrue(ApprovalPolicy.requiresStepApproval(external, mode: .auto, autoIrreversible: false))
        XCTAssertFalse(ApprovalPolicy.requiresStepApproval(external, mode: .auto, autoIrreversible: true))
        XCTAssertTrue(ApprovalPolicy.requiresStepApproval(delete, mode: .smart, autoIrreversible: false))
        XCTAssertFalse(ApprovalPolicy.requiresStepApproval(delete, mode: .auto, autoIrreversible: false),
                       "Hira's delete is recoverable, so Auto performs it")
    }

    private func run(_ steps: [TaskStep], mode: ApprovalMode, irreversible: Bool = false)
        async -> (TaskOrchestrator, RecordingExecutor) {
        let settings = isolatedSettings { $0.approvalMode = mode; $0.autoIrreversibleActions = irreversible }
        let executor = RecordingExecutor()
        let orchestrator = TaskOrchestrator(planner: OnePlanPlanner(TaskPlan(title: "t", userGoal: "g", steps: steps)),
                                            executor: executor, store: try? RuntimeStore(inMemory: true), settings: settings)
        orchestrator.start(goal: "g")
        await waitUntil(3) {
            orchestrator.pendingApproval != nil || orchestrator.pendingEffectApproval != nil
                || orchestrator.activePlan?.status.isTerminal == true
        }
        return (orchestrator, executor)
    }

    func testAskShowsReview() async {
        let (orchestrator, executor) = await run([createFolder], mode: .ask)
        XCTAssertNotNil(orchestrator.pendingApproval)
        XCTAssertTrue(executor.executed.isEmpty)
        orchestrator.stop()
    }

    func testSmartRunsSafeActionsAndPausesExternalEffect() async {
        let (orchestrator, executor) = await run([createFolder, submit(1)], mode: .smart)
        XCTAssertNil(orchestrator.pendingApproval, "No plan review in Smart")
        XCTAssertNotNil(orchestrator.pendingEffectApproval, "Submit still pauses for Allow Once")
        XCTAssertEqual(executor.executed, ["file.createFolder"])
        orchestrator.stop()
    }

    func testAutoSkipsConfirmationsButPausesExternalWhenIrreversibleOff() async {
        let (safe, safeExecutor) = await run([createFolder], mode: .auto)
        XCTAssertEqual(safe.activePlan?.status, .completed)
        XCTAssertEqual(safeExecutor.executed, ["file.createFolder"])
        let (external, _) = await run([createFolder, submit(1)], mode: .auto, irreversible: false)
        XCTAssertNotNil(external.pendingEffectApproval)
        external.stop()
    }

    func testAutoWithIrreversibleOnProceedsForPolicyPermittedEffect() async {
        let (orchestrator, executor) = await run([createFolder, submit(1)], mode: .auto, irreversible: true)
        XCTAssertEqual(orchestrator.activePlan?.status, .completed)
        XCTAssertEqual(executor.executed, ["file.createFolder", "ui.performTask"])
    }

    func testCredentialsAreBlockedInEveryMode() async throws {
        let credential = step(0, CapabilityRegistry.performUITask,
            .uiTask(applicationName: "Safari", bundleIdentifier: nil, goal: "Type my password into the login form"), domain: .uiControl)
        XCTAssertThrowsError(try TaskPolicy.validate(TaskPlan(title: "c", userGoal: "g", steps: [credential])))
        for mode in ApprovalMode.allCases {
            let (orchestrator, executor) = await run([credential], mode: mode, irreversible: true)
            await waitUntil(3) { orchestrator.activePlan == nil && !orchestrator.isPreparing }
            XCTAssertTrue(executor.executed.isEmpty, "\(mode) must never execute credential entry")
            XCTAssertNotNil(orchestrator.errorMessage)
        }
    }
}

// MARK: - File management

@MainActor
final class HiraV13FileManagementTests: XCTestCase {
    private func execute(_ executor: RuntimeTaskCapabilityExecutor, _ arguments: TaskStepArguments,
                         capability: AgentCapability) async throws -> (TaskStep, TaskStepResult) {
        let plan = try TaskPolicy.validate(TaskPlan(title: "t", userGoal: "g", steps: [step(0, capability, arguments)]))
        let result = try await executor.execute(step: plan.steps[0], memory: TaskMemory(rootTaskID: UUID()))
        return (plan.steps[0], result)
    }

    func testMoveAndRenameFilesAndFolders() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        try write("report", to: root.appendingPathComponent("report.pdf"))
        try write("nested", to: root.appendingPathComponent("Project/src/main.swift"))
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Archive"), withIntermediateDirectories: true)
        let (_, executor) = makeExecutor(store: try RuntimeStore(inMemory: true))

        _ = try await execute(executor, .fileMutation(.move(source: root.appendingPathComponent("report.pdf").path,
                                                           destination: root.appendingPathComponent("Archive/report.pdf").path)),
                              capability: CapabilityRegistry.move)
        XCTAssertTrue(exists(root.appendingPathComponent("Archive/report.pdf")))

        _ = try await execute(executor, .fileMutation(.move(source: root.appendingPathComponent("Project").path,
                                                           destination: root.appendingPathComponent("Archive/Project").path)),
                              capability: CapabilityRegistry.move)
        XCTAssertTrue(exists(root.appendingPathComponent("Archive/Project/src/main.swift")), "Folder moved with nested contents")

        _ = try await execute(executor, .fileMutation(.move(source: root.appendingPathComponent("Archive/report.pdf").path,
                                                           destination: root.appendingPathComponent("Archive/Final.pdf").path)),
                              capability: CapabilityRegistry.rename)
        XCTAssertTrue(exists(root.appendingPathComponent("Archive/Final.pdf")))

        _ = try await execute(executor, .fileMutation(.move(source: root.appendingPathComponent("Archive/Project").path,
                                                           destination: root.appendingPathComponent("Archive/Old Project").path)),
                              capability: CapabilityRegistry.rename)
        XCTAssertTrue(exists(root.appendingPathComponent("Archive/Old Project/src/main.swift")))
        XCTAssertThrowsError(try TaskPolicy.validate(TaskPlan(title: "r", userGoal: "g", steps: [
            step(0, CapabilityRegistry.rename, .fileMutation(.move(source: "a/b.txt", destination: "c/b.txt")))])),
            "Rename stays in the same folder")
    }

    func testEverythingIntoNamedChildMovesContentsAndUndoes() async throws {
        let request = #"move everything in desktop into a new folder called "meow""#
        let detected = try XCTUnwrap(QuickIntentDetector.detect(request)?.action)
        XCTAssertEqual(detected.sourceFolder, "Desktop")
        XCTAssertEqual(detected.destination, "meow")
        XCTAssertTrue(detected.includeFolders)
        let unspecified = try XCTUnwrap(QuickIntentDetector.detect("copy everything into a new folder named Backup")?.action)
        XCTAssertEqual(unspecified.missingSlots, [.sources])
        XCTAssertEqual(unspecified.filling(.sources, with: "my downloads").sourceFolder, "Downloads")
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        try write("visible", to: root.appendingPathComponent("a.txt"))
        try write("nested", to: root.appendingPathComponent("Project/b.txt"))
        try write("hidden", to: root.appendingPathComponent(".hidden"))
        let (runtime, executor) = makeExecutor(store: try RuntimeStore(inMemory: true))
        let builder = SimpleActionBuilder(files: runtime, referents: .init())
        let input = "put everything in \(root.path) into a new folder"
        let action = try XCTUnwrap(QuickIntentDetector.detect(input)?.action)
        guard case .needsInput(_, let pending, .destination) = try await builder.build(action, input: input),
              case .plan(let plan) = try await builder.build(pending.filling(.destination, with: "meow"), input: input)
        else { return XCTFail("Expected a folder-name question followed by a plan") }
        let (step, result) = try await execute(executor, plan.steps[0].arguments, capability: CapabilityRegistry.organize)
        XCTAssertTrue(exists(root.appendingPathComponent("meow/a.txt")))
        XCTAssertTrue(exists(root.appendingPathComponent("meow/Project/b.txt")))
        XCTAssertTrue(exists(root.appendingPathComponent(".hidden")))
        guard case .needsInput(_, _, .destination) = try await builder.build(pending.filling(.destination, with: "meow"), input: input)
        else { return XCTFail("An existing folder needs a fresh name") }
        try await executor.rollback(step: step, token: try XCTUnwrap(result.rollbackToken))
        XCTAssertTrue(exists(root.appendingPathComponent("Project/b.txt")))
        XCTAssertTrue(exists(root.appendingPathComponent("a.txt")))
        XCTAssertFalse(exists(root.appendingPathComponent("meow")))
    }

    func testBatchOrganiseIsOneTransactionAndUndoesCompletely() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["a.pdf", "b.pdf", "c.PDF", "notes.txt"] { try write(name, to: root.appendingPathComponent("Downloads/\(name)")) }
        let (_, executor) = makeExecutor(store: try RuntimeStore(inMemory: true))
        let spec = FileOrganizeSpec(sourceFolder: root.appendingPathComponent("Downloads").path, extensions: ["pdf"],
                                    destinationFolder: root.appendingPathComponent("Documents/PDFs").path)
        let (organizeStep, result) = try await execute(executor, .organize(spec), capability: CapabilityRegistry.organize)
        XCTAssertEqual(result.summary, "Moved 3 PDFs to PDFs.")
        for name in ["a.pdf", "b.pdf", "c.PDF"] { XCTAssertTrue(exists(root.appendingPathComponent("Documents/PDFs/\(name)"))) }
        XCTAssertTrue(exists(root.appendingPathComponent("Downloads/notes.txt")), "Non-matching file untouched")
        let token = try XCTUnwrap(result.rollbackToken)
        let record = try JSONDecoder().decode(OrganizeRollbackToken.self, from: Data(token.utf8))
        XCTAssertEqual(record.transactions.count, 5, "Created Documents, Documents/PDFs, and three moves in one record")
        try await executor.rollback(step: organizeStep, token: token)
        for name in ["a.pdf", "b.pdf", "c.PDF"] { XCTAssertTrue(exists(root.appendingPathComponent("Downloads/\(name)"))) }
        XCTAssertFalse(exists(root.appendingPathComponent("Documents")), "Created folders removed once empty")
    }

    func testCollisionKeepBothSkipAndExplicitReplace() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let destination = root.appendingPathComponent("Reports")
        try write("existing", to: destination.appendingPathComponent("report.pdf"))
        try write("new", to: root.appendingPathComponent("report.pdf"))
        let store = try RuntimeStore(inMemory: true)
        let (runtime, keepBoth) = makeExecutor(store: store, collision: .keepBoth)
        _ = try await execute(keepBoth, .fileMutation(.move(source: root.appendingPathComponent("report.pdf").path,
                                                           destination: destination.appendingPathComponent("report.pdf").path)),
                              capability: CapabilityRegistry.move)
        XCTAssertEqual(try String(contentsOf: destination.appendingPathComponent("report.pdf"), encoding: .utf8), "existing")
        XCTAssertEqual(try String(contentsOf: destination.appendingPathComponent("report 2.pdf"), encoding: .utf8), "new")

        try write("third", to: root.appendingPathComponent("report.pdf"))
        let (_, skip) = makeExecutor(store: store, collision: .skip)
        let (_, skipped) = try await execute(skip, .fileMutation(.move(source: root.appendingPathComponent("report.pdf").path,
                                                                      destination: destination.appendingPathComponent("report.pdf").path)),
                                             capability: CapabilityRegistry.move)
        XCTAssertTrue(skipped.summary.hasPrefix("Skipped"))
        XCTAssertTrue(exists(root.appendingPathComponent("report.pdf")))

        let spec = FileOrganizeSpec(sources: [root.appendingPathComponent("report.pdf").path], includeFolders: true,
                                    destinationFolder: destination.path, collision: .replace)
        let (_, replaced) = try await execute(keepBoth, .organize(spec), capability: CapabilityRegistry.organize)
        XCTAssertEqual(replaced.summary, "Moved “report.pdf” to Reports.")
        XCTAssertEqual(try String(contentsOf: destination.appendingPathComponent("report.pdf"), encoding: .utf8), "third")
        XCTAssertEqual(runtime.transactions.recoveryStore.items.filter { $0.state == .undoable }.count, 1)
        let recovery = try XCTUnwrap(runtime.transactions.recoveryStore.items.first.map { URL(fileURLWithPath: $0.recoveryPath) })
        defer { try? FileManager.default.removeItem(at: recovery.deletingLastPathComponent()) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: recovery.path), "Replaced file went to managed recovery, not deleted")
        XCTAssertFalse(recovery.path.hasPrefix(FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".hira-recovery").path), "Tests never use the real user recovery store")
    }

    func testUndoMoveAndFolderMoveAndRefuseAfterExternalModification() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        try write("v1", to: root.appendingPathComponent("a.txt"))
        try write("x", to: root.appendingPathComponent("Folder/inner.txt"))
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Dest"), withIntermediateDirectories: true)
        let (_, executor) = makeExecutor(store: try RuntimeStore(inMemory: true))

        let (folderStep, folderResult) = try await execute(executor, .fileMutation(.move(
            source: root.appendingPathComponent("Folder").path, destination: root.appendingPathComponent("Dest/Folder").path)),
            capability: CapabilityRegistry.move)
        try write("added later", to: root.appendingPathComponent("Dest/Folder/added.txt"))
        try await executor.rollback(step: folderStep, token: try XCTUnwrap(folderResult.rollbackToken))
        XCTAssertTrue(exists(root.appendingPathComponent("Folder/inner.txt")), "Folder undo restores it (identity-guarded)")
        XCTAssertTrue(exists(root.appendingPathComponent("Folder/added.txt")), "Nothing inside is lost")

        let (fileStep, fileResult) = try await execute(executor, .fileMutation(.move(
            source: root.appendingPathComponent("a.txt").path, destination: root.appendingPathComponent("Dest/a.txt").path)),
            capability: CapabilityRegistry.move)
        try write("edited by user", to: root.appendingPathComponent("Dest/a.txt"))
        do {
            try await executor.rollback(step: fileStep, token: try XCTUnwrap(fileResult.rollbackToken))
            XCTFail("Undo must refuse after external modification")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("modified"), error.localizedDescription)
        }
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("Dest/a.txt"), encoding: .utf8), "edited by user",
                       "The user's newer version is untouched")
    }

    func testCrossVolumeMoveCopiesVerifiesAndUndoes() async throws {
        let root = try temporaryFolder()
        let image = root.appendingPathComponent("volume.dmg")
        let mount = root.appendingPathComponent("mnt")
        func hdiutil(_ arguments: [String]) throws -> Int32 {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        }
        guard (try? hdiutil(["create", "-size", "16m", "-fs", "HFS+", "-volname", "HiraXVol", image.path])) == 0,
              (try? hdiutil(["attach", "-nobrowse", "-mountpoint", mount.path, image.path])) == 0 else {
            try? FileManager.default.removeItem(at: root)
            throw XCTSkip("Could not create a second volume for the cross-volume test.")
        }
        defer {
            _ = try? hdiutil(["detach", mount.path, "-force"])
            try? FileManager.default.removeItem(at: root)
        }
        try write("cross volume", to: root.appendingPathComponent("doc.txt"))
        try write("tree", to: root.appendingPathComponent("Tree/a/b.txt"))
        let (_, executor) = makeExecutor(store: try RuntimeStore(inMemory: true))

        let (fileStep, fileResult) = try await execute(executor, .fileMutation(.move(
            source: root.appendingPathComponent("doc.txt").path, destination: mount.appendingPathComponent("doc.txt").path)),
            capability: CapabilityRegistry.move)
        XCTAssertEqual(try String(contentsOf: mount.appendingPathComponent("doc.txt"), encoding: .utf8), "cross volume")
        XCTAssertFalse(exists(root.appendingPathComponent("doc.txt")), "Original set aside after the verified copy")
        let (folderStep, folderResult) = try await execute(executor, .fileMutation(.move(
            source: root.appendingPathComponent("Tree").path, destination: mount.appendingPathComponent("Tree").path)),
            capability: CapabilityRegistry.move)
        XCTAssertTrue(exists(mount.appendingPathComponent("Tree/a/b.txt")))

        try await executor.rollback(step: folderStep, token: try XCTUnwrap(folderResult.rollbackToken))
        try await executor.rollback(step: fileStep, token: try XCTUnwrap(fileResult.rollbackToken))
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("doc.txt"), encoding: .utf8), "cross volume")
        XCTAssertTrue(exists(root.appendingPathComponent("Tree/a/b.txt")))
        XCTAssertFalse(exists(mount.appendingPathComponent("doc.txt")))
        XCTAssertFalse(exists(mount.appendingPathComponent("Tree")))
    }

    func testMoveIntoExistingFolderPlacesItInsideButRenameDoesNot() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        try write("n", to: root.appendingPathComponent("note.txt"))
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Archive"), withIntermediateDirectories: true)
        let (_, executor) = makeExecutor(store: try RuntimeStore(inMemory: true))
        _ = try await execute(executor, .fileMutation(.move(source: root.appendingPathComponent("note.txt").path,
                                                           destination: root.appendingPathComponent("Archive").path)),
                              capability: CapabilityRegistry.move)
        XCTAssertTrue(exists(root.appendingPathComponent("Archive/note.txt")), "Moved into the folder, not renamed to Archive 2")
        XCTAssertFalse(exists(root.appendingPathComponent("Archive 2")))
        try write("r", to: root.appendingPathComponent("draft.txt"))
        _ = try await execute(executor, .fileMutation(.move(source: root.appendingPathComponent("draft.txt").path,
                                                           destination: root.appendingPathComponent("Archive").path)),
                              capability: CapabilityRegistry.rename)
        XCTAssertTrue(exists(root.appendingPathComponent("Archive 2")), "A rename onto an existing name keeps both")
    }

    func testKeepBothNamingIsFinderStyle() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["report.pdf", "report 2.pdf", "Archive"] {
            if name == "Archive" { try FileManager.default.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true) }
            else { try write("x", to: root.appendingPathComponent(name)) }
        }
        let files = FileService()
        let permission = RuntimePermission.universal()
        let next = try await files.keepBothDestination(for: root.appendingPathComponent("report.pdf").path, permission: permission)
        XCTAssertEqual((next as NSString).lastPathComponent, "report 3.pdf")
        let folder = try await files.keepBothDestination(for: root.appendingPathComponent("Archive").path, permission: permission)
        XCTAssertEqual((folder as NSString).lastPathComponent, "Archive 2")
    }
}

// MARK: - Undo

@MainActor
final class HiraV13UndoTests: XCTestCase {
    private func finishedPlan(_ steps: [TaskStep], executor: RuntimeTaskCapabilityExecutor) async throws
        -> (TaskPlan, [UUID: String]) {
        var plan = try TaskPolicy.validate(TaskPlan(title: "Organise", userGoal: "g", steps: steps))
        var tokens: [UUID: String] = [:]
        var memory = TaskMemory(rootTaskID: plan.id)
        for index in plan.steps.indices {
            let result = try await executor.execute(step: plan.steps[index], memory: memory)
            memory.merge(result.resolvedResources, summary: result.summary)
            plan.steps[index].status = .completed
            plan.steps[index].resultSummary = result.summary
            if let token = result.rollbackToken, plan.steps[index].reversible { tokens[plan.steps[index].id] = token }
        }
        plan.status = .completed
        plan.finishedAt = Date()
        return (plan, tokens)
    }

    func testMultiStepUndoReversesInOrderAndCannotRunTwice() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        try write("1", to: root.appendingPathComponent("a.txt"))
        try write("2", to: root.appendingPathComponent("b.txt"))
        let store = try RuntimeStore(inMemory: true)
        let (_, executor) = makeExecutor(store: store)
        let folder = root.appendingPathComponent("Box").path
        let (plan, tokens) = try await finishedPlan([
            step(0, CapabilityRegistry.createFolder, .fileMutation(.createFolder(path: folder))),
            step(1, CapabilityRegistry.organize, .organize(FileOrganizeSpec(
                sources: [root.appendingPathComponent("a.txt").path, root.appendingPathComponent("b.txt").path],
                includeFolders: true, destinationFolder: folder)))
        ], executor: executor)
        let undo = UndoService(store: store, executor: executor)
        undo.record(plan: plan, tokens: tokens)
        XCTAssertEqual(undo.lastUndoable?.reversibility, .reversible)
        let outcome = await undo.undoLast()
        XCTAssertTrue(outcome.succeeded, outcome.message)
        XCTAssertTrue(exists(root.appendingPathComponent("a.txt")) && exists(root.appendingPathComponent("b.txt")))
        XCTAssertFalse(exists(URL(fileURLWithPath: folder)), "Folder removed after its contents moved back")
        XCTAssertEqual(undo.transaction(id: plan.id)?.status, .undone)
        let again = await undo.undo(id: plan.id)
        XCTAssertFalse(again.succeeded, "An undone transaction cannot be undone twice")
        XCTAssertNil(undo.lastUndoable)
    }

    func testPartialRollbackIsReportedAccurately() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        try write("1", to: root.appendingPathComponent("a.txt"))
        try write("2", to: root.appendingPathComponent("b.txt"))
        let store = try RuntimeStore(inMemory: true)
        let (_, executor) = makeExecutor(store: store)
        let destination = root.appendingPathComponent("Dest").path
        let (plan, tokens) = try await finishedPlan([
            step(0, CapabilityRegistry.move, .fileMutation(.move(source: root.appendingPathComponent("a.txt").path,
                                                                destination: root.appendingPathComponent("a-moved.txt").path))),
            step(1, CapabilityRegistry.organize, .organize(FileOrganizeSpec(
                sources: [root.appendingPathComponent("b.txt").path], includeFolders: true, destinationFolder: destination)))
        ], executor: executor)
        try write("user edit", to: root.appendingPathComponent("a-moved.txt"))
        let undo = UndoService(store: store, executor: executor)
        undo.record(plan: plan, tokens: tokens)
        let outcome = await undo.undoLast()
        XCTAssertFalse(outcome.succeeded)
        XCTAssertTrue(outcome.message.hasPrefix("Partly undone"), outcome.message)
        XCTAssertEqual(undo.transaction(id: plan.id)?.status, .partiallyUndone)
        XCTAssertTrue(exists(root.appendingPathComponent("b.txt")), "The safe part was reversed")
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("a-moved.txt"), encoding: .utf8), "user edit")
    }

    func testUndoSurvivesRestart() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        try write("persist", to: root.appendingPathComponent("p.txt"))
        let storeURL = root.appendingPathComponent("history.store")
        var planID = UUID()
        do {
            let store = try RuntimeStore(url: storeURL)
            let (_, executor) = makeExecutor(store: store)
            let (plan, tokens) = try await finishedPlan([
                step(0, CapabilityRegistry.move, .fileMutation(.move(source: root.appendingPathComponent("p.txt").path,
                                                                    destination: root.appendingPathComponent("q.txt").path)))
            ], executor: executor)
            planID = plan.id
            UndoService(store: store, executor: executor).record(plan: plan, tokens: tokens)
        }
        let reopened = try RuntimeStore(url: storeURL)
        let (_, executor) = makeExecutor(store: reopened)
        let undo = UndoService(store: reopened, executor: executor)
        XCTAssertEqual(undo.lastUndoable?.id, planID)
        let outcome = await undo.undoLast()
        XCTAssertTrue(outcome.succeeded, outcome.message)
        XCTAssertTrue(exists(root.appendingPathComponent("p.txt")))
    }

    func testNonReversibleTaskIsMarkedAndNotOfferedForUndo() throws {
        var plan = try TaskPolicy.validate(TaskPlan(title: "Submit", userGoal: "g", steps: [
            step(0, CapabilityRegistry.performUITask, .uiTask(applicationName: "Mail", bundleIdentifier: nil, goal: "Send the draft"),
                 domain: .uiControl)]))
        plan.steps[0].status = .completed
        let record = try XCTUnwrap(HiraTransaction.make(plan: plan, tokens: [:]))
        XCTAssertEqual(record.reversibility, .notReversible)
        XCTAssertFalse(record.canUndo)
        XCTAssertEqual(record.statusLabel, "Not Reversible")
        var readOnly = try TaskPolicy.validate(TaskPlan(title: "Open", userGoal: "g", steps: [
            step(0, CapabilityRegistry.launchApplication, .application(name: "Calculator", bundleIdentifier: nil), domain: .applications)]))
        readOnly.steps[0].status = .completed
        XCTAssertNil(HiraTransaction.make(plan: readOnly, tokens: [:]), "Opening an app changes nothing to undo")
    }

    func testNaturalLanguageUndoThatReversesLastAction() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = ScriptedRoutingModel()
        let target = root.appendingPathComponent("Made").path
        let controller = AgentController(settings: isolatedSettings { $0.approvalMode = .smart }, routingModel: model)
        guard controller.modelAvailable else { throw XCTSkip("Model gate closed") }
        controller.prompt = "make a folder called \(target)"
        await controller.run()
        await waitUntil { controller.taskOrchestrator.activePlan?.status.isTerminal == true && !controller.isRunning }
        XCTAssertTrue(exists(URL(fileURLWithPath: target)))
        controller.prompt = "undo that"
        await controller.run()
        await waitUntil { controller.notice != nil || controller.errorMessage != nil }
        XCTAssertEqual(model.inputs.count, 0, "Neither the obvious action nor “undo that” reaches the model")
        XCTAssertFalse(exists(URL(fileURLWithPath: target)))
        XCTAssertTrue(controller.notice?.hasPrefix("↶ Removed folder “Made” from ") == true, controller.notice ?? controller.errorMessage ?? "")
    }

    func testCommandZUndoesTextFirstThenHiraAction() throws {
        let panel = CommandPanel()
        var hiraUndos = 0, textUndos = 0
        panel.onUndoHiraAction = { hiraUndos += 1 }
        func commandZ() -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                             windowNumber: panel.windowNumber, context: nil, characters: "z",
                             charactersIgnoringModifiers: "z", isARepeat: false, keyCode: 6)!
        }
        let target = NSObject()
        panel.undoManager?.registerUndo(withTarget: target) { _ in textUndos += 1 }
        XCTAssertTrue(panel.performKeyEquivalent(with: commandZ()))
        XCTAssertEqual(textUndos, 1, "While typing, Cmd+Z undoes the text edit")
        XCTAssertEqual(hiraUndos, 0)
        XCTAssertTrue(panel.performKeyEquivalent(with: commandZ()))
        XCTAssertEqual(hiraUndos, 1, "With nothing to undo in the field, Cmd+Z undoes Hira's last action")
    }
}

// MARK: - Menu-bar architecture

@MainActor
final class HiraV13MenuBarTests: XCTestCase {
    func testFreshDefaultsAreMenuBarFirstAndSmart() {
        let settings = isolatedSettings()
        XCTAssertFalse(settings.showInDock)
        XCTAssertTrue(settings.showInMenuBar)
        XCTAssertEqual(settings.approvalMode, .smart)
        XCTAssertFalse(settings.autoIrreversibleActions)
        XCTAssertEqual(settings.collisionPolicy, .keepBoth)
        XCTAssertFalse(settings.storeConversationHistory)
        XCTAssertFalse(settings.launchAtLogin, "Login item stays off unless the user chose it")
        XCTAssertEqual(HiraAppModel.activationPolicy(for: settings), .accessory, "No Dock icon by default")
        settings.showInDock = true
        XCTAssertEqual(HiraAppModel.activationPolicy(for: settings), .regular)
    }

    func testRoundTemplateStatusAssetAndItem() throws {
        let image = try XCTUnwrap(NSImage(named: StatusItemController.imageName), "HiraMenuBar asset exists")
        XCTAssertTrue(image.isTemplate, "Template rendering adapts to light and dark menu bars")
        XCTAssertEqual(image.size.width, image.size.height, "Round mark: square canvas, never the app icon's plate")
        XCTAssertLessThanOrEqual(image.size.width, 22)
        let settings = isolatedSettings()
        var toggles = 0
        let controller = StatusItemController(settings: settings, onToggle: { toggles += 1 }, onHistory: {}, onSettings: {})
        controller.setVisible(true)
        defer { controller.setVisible(false) }
        XCTAssertTrue(controller.isInstalled)
        XCTAssertEqual(controller.statusItem?.button?.image?.isTemplate, true)
        XCTAssertEqual(controller.menuTitles, ["Show Hira", "History", "Settings…", "—", "Approval Mode: Smart", "—", "Quit Hira"])
        controller.setVisible(false)
        XCTAssertFalse(controller.isInstalled)
    }

    func testCommandWindowToggleUsesOnePanel() {
        let model = HiraAppModel.shared
        model.commandWindow.panel.alphaValue = 0
        defer { model.commandWindow.panel.orderOut(nil) }
        XCTAssertTrue(model.commandWindow.panel.styleMask.contains(.nonactivatingPanel),
                      "Summoning never activates Hira or takes over the menu bar")
        model.summon(); model.summon()
        XCTAssertEqual(NSApp.windows.filter { $0 is CommandPanel && $0.isVisible }.count, 1)
    }

    func testHistoryAndSettingsWindowsOpenAndCloseWithoutQuitting() {
        let window = AuxiliaryWindowController(title: "Test", size: NSSize(width: 300, height: 200)) { AnyView(Text("x")) }
        window.show()
        XCTAssertTrue(window.isVisible)
        window.nsWindow?.close()
        XCTAssertFalse(window.isVisible)
        XCTAssertFalse(HiraAppDelegate().applicationShouldTerminateAfterLastWindowClosed(NSApp), "Hira stays resident")
    }

    func testGlobalShortcutRegistersAndReconfigures() {
        let manager = GlobalShortcutManager.shared
        manager.register(GlobalShortcut(modifier: .commandShift))
        defer { manager.unregister() }
        XCTAssertTrue(manager.isRegistered, manager.statusMessage)
        XCTAssertEqual(manager.requestedShortcut?.modifier, .commandShift)
    }
}
