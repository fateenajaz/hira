import Foundation
import FoundationModels

/// Hira-owned commands resolved without the model.
enum HiraCommand: Equatable, Sendable {
    case quitApp(String), remember(String), showMemories, clearMemories, newChat, leaveAlone
    case undoLast
    /// "put them back", "move it back": Undo only when the most recent change is a clear match.
    case putBack
    case openSettings, openHistory, listRunningApps, stop, dismiss
}

/// What one submitted input turns into.
enum InteractionIntent: Equatable, Sendable {
    case hiraCommand(HiraCommand)
    case conversation(String)
    case simpleAction(RoutedAction, status: String)
    case task(goal: String)
    case clarification(question: String, options: [String])
    /// Low confidence about which item an action targets: ask, then resume `pending` with the choice.
    case choose(question: String, options: [String], pending: RoutedAction, slot: RoutedAction.Slot)
}

/// Where a routing decision came from (diagnostics, signposts, and tests).
enum RouteSource: String, Equatable, Sendable {
    case deterministic, quick, conversation, model, modelRepaired, modelRetried
}

/// One concrete operation the router asked for. Arguments are model-proposed and are resolved,
/// validated by TaskPolicy, and checked by PermissionEngine before anything runs.
struct RoutedAction: Equatable, Sendable {
    enum Kind: String, Equatable, Sendable, CaseIterable {
        case openApplication, openFile, openURL, findFile, createFolder, move, copy, rename, delete
        case createReminder, readFile, uiTask
    }
    var kind: Kind
    var applicationName: String?
    var path: String?
    var paths: [String] = []
    var destination: String?
    var newName: String?
    var sourceFolder: String?
    var fileExtension: String?
    var nameContains: String?
    var olderThanDays: Int?
    var includeFolders = false
    var usesDefaultFolderName = false
    var newFolderInSource = false
    var screenshotsOnly = false
    var replaceExisting = false
    var url: String?
    var title: String?
    var dueISO8601: String?
    var goal: String?
}

extension RoutedAction {
    /// A mandatory piece of information an action needs before it can be built.
    enum Slot: String, Sendable, Equatable {
        case applicationName, path, sources, destination, newName, title, url
    }

    private var hasSources: Bool {
        !paths.compactMap(\.nonEmpty).isEmpty || path?.nonEmpty != nil || sourceFolder?.nonEmpty != nil
    }

    /// Mandatory fields that are still empty. Model output is never sent to the runtime with these
    /// missing: they are repaired from referents/phrasing, retried once, or asked for.
    var missingSlots: [Slot] {
        switch kind {
        case .openApplication, .uiTask: applicationName?.nonEmpty == nil ? [.applicationName] : []
        case .openFile, .readFile, .delete: (path?.nonEmpty ?? nameContains?.nonEmpty) == nil ? [.path] : []
        case .openURL: url?.nonEmpty == nil ? [.url] : []
        case .createFolder: (path?.nonEmpty ?? destination?.nonEmpty) == nil ? [.path] : []
        case .move, .copy: (hasSources ? [] : [.sources]) + (destination?.nonEmpty == nil ? [.destination] : [])
        case .rename: (path?.nonEmpty == nil ? [.path] : []) + (newName?.nonEmpty == nil ? [.newName] : [])
        case .createReminder: (title?.nonEmpty ?? goal?.nonEmpty) == nil ? [.title] : []
        case .findFile: []
        }
    }

    /// The short question Hira asks for a missing field.
    func question(for slot: Slot) -> String {
        switch slot {
        case .applicationName: kind == .uiTask ? "Which app should I use?" : "Which app should I open?"
        case .path:
            switch kind {
            case .createFolder: "What should I call the folder?"
            case .rename: "What should I rename?"
            case .delete: "What should I delete?"
            case .readFile: "Which document should I read?"
            default: "Which file should I open?"
            }
        case .sources where newFolderInSource: "Which folder contains the items?"
        case .sources: kind == .copy ? "Which files should I copy?" : "Which files should I move?"
        case .destination where newFolderInSource: "What should I call the new folder?"
        case .destination: kind == .copy ? "Where should I copy it?" : "Where should I move it?"
        case .newName: "What should the new name be?"
        case .title: "What should I remind you about?"
        case .url: "Which web address should I open?"
        }
    }

    /// Fills one slot from the user's answer to `question(for:)`.
    func filling(_ slot: Slot, with answer: String) -> RoutedAction {
        var value = self
        let text = answer.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".!?\"“”")))
        switch slot {
        case .applicationName: value.applicationName = text
        case .path: value.path = text
        case .sources where sourceFolder != nil || newFolderInSource: value.sourceFolder = QuickIntentDetector.folderName(text)
        case .sources: value.path = text; value.paths = []
        case .destination where newFolderInSource: value.destination = text.nonEmpty
        case .destination: value.destination = QuickIntentDetector.folderName(text) ?? text
        case .newName: value.newName = text
        case .title: value.title = text
        case .url: value.url = text
        }
        return value
    }
}

/// Plain result of one routing call (model-independent, so routing logic is unit-testable).
struct RoutingResult: Equatable, Sendable {
    enum Kind: String, Equatable, Sendable { case conversation, action, task, clarify }
    var kind: Kind
    var reply: String
    var action: RoutedAction?
    var options: [String] = []
}

@MainActor
protocol RoutingModel: AnyObject {
    /// Loads model resources ahead of use (on summon). Never runs inference.
    func prepare()
    func route(input: String, context: String, onPartialReply: @escaping @MainActor (String) -> Void) async throws -> RoutingResult
    func answer(question: String, document: String, context: String,
                onPartialReply: @escaping @MainActor (String) -> Void) async throws -> String
    /// A plain-text conversational answer (no structured schema: faster first text, better code).
    func converse(input: String, context: String, onPartialReply: @escaping @MainActor (String) -> Void) async throws -> String
}

extension RoutingModel {
    /// Default for models without a dedicated conversation path: route and use the reply.
    func converse(input: String, context: String, onPartialReply: @escaping @MainActor (String) -> Void) async throws -> String {
        try await route(input: input, context: context, onPartialReply: onPartialReply).reply
    }
}

/// Deterministic matching for trivial Hira-owned commands: no model call, no latency.
enum DeterministicCommands {
    static func match(_ input: String) -> HiraCommand? {
        let raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.lowercased().hasPrefix("remember that ") { return .remember(String(raw.dropFirst(14))) }
        let normalized = QuickIntentDetector.normalized(input)
        let lower = normalized.lowercased().replacingOccurrences(of: "’", with: "'")
        if ["what do you remember", "show saved memories", "list saved memories"].contains(lower) { return .showMemories }
        if lower == "forget all saved memories" { return .clearMemories }
        if lower == "new chat" { return .newChat }
        if lower.range(of: #"^(?:don't|do not|never) (?:open|launch|close|quit|delete|move|copy|rename)\b"#, options: .regularExpression) != nil { return .leaveAlone }
        if let match = lower.wholeMatch(of: #/^(?:(?:can|could|would) you (?:please )?)?(?:close|quit|exit) (.+)$/#) {
            return .quitApp(String(match.1))
        }
        var text = input.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        for filler in ["hey hira ", "hira, ", "hira ", "please ", "actually ", "ok ", "okay ", "just ", "no, ", "no "] where text.hasPrefix(filler) {
            text.removeFirst(filler.count)
        }
        for suffix in [" please", " thanks", " right now", " now"] where text.hasSuffix(suffix) { text.removeLast(suffix.count) }
        text = text.trimmingCharacters(in: .whitespaces)
        let appsQuery = #/^(?:(?:what|which) (?:apps|applications) (?:are (?:currently )?(?:open|running)|do i (?:currently )?have open)|(?:list|show)(?: me)? (?:all )?(?:(?:my|the) )?(?:open|running) (?:apps|applications))(?: (?:right now|on my mac))?$/#
        if text.wholeMatch(of: appsQuery) != nil { return .listRunningApps }
        let undo: Set<String> = ["undo", "undo that", "undo it", "undo this", "undo last", "undo the last action",
                                 "undo last action", "undo the last change", "undo what you did", "undo that change",
                                 "reverse that", "reverse it", "reverse the last action", "revert that", "revert it",
                                 "take that back"]
        if undo.contains(text) { return .undoLast }
        let back: Set<String> = ["put it back", "put them back", "put that back", "put those back", "put these back",
                                 "move it back", "move them back", "move that back", "move those back", "move these back",
                                 "put it back where it was", "put them back where they were"]
        if back.contains(text) { return .putBack }
        let settings: Set<String> = ["settings", "open settings", "show settings", "hira settings", "open hira settings",
                                     "preferences", "open preferences"]
        if settings.contains(text) { return .openSettings }
        let history: Set<String> = ["history", "show history", "open history", "show my history", "hira history"]
        if history.contains(text) { return .openHistory }
        if ["stop", "cancel", "stop that", "cancel that", "stop it"].contains(text) { return .stop }
        if ["dismiss", "close", "hide", "never mind", "nevermind"].contains(text) { return .dismiss }
        return nil
    }
}

/// Hybrid routing: deterministic Hira commands → lightweight obvious-action detection → one
/// structured model call (with bounded repair) → TaskPlanner only when the request needs several steps.
@MainActor
final class InteractionRouter {
    private let defaultModel: any RoutingModel
    private let alternative: AlternativeModel?
    var model: any RoutingModel {
        if let alternative, alternative.settings.chatProvider != .apple { return alternative }
        return defaultModel
    }
    private(set) var lastSource: RouteSource = .deterministic
    init(model: any RoutingModel, alternative: AlternativeModel? = nil) {
        self.defaultModel = model
        self.alternative = alternative
    }

    /// Model-free part of routing. Returns nil when the model is needed.
    func quickRoute(_ input: String, environment: QuickIntentDetector.Environment) -> InteractionIntent? {
        if let command = DeterministicCommands.match(input) {
            lastSource = .deterministic
            return .hiraCommand(command)
        }
        let detected = PerformanceMonitor.shared.measure(.runtime, operation: "quick intent") {
            QuickIntentDetector.detect(input, environment: environment)
        }
        guard let detected else { return nil }
        switch detected.confidence {
        case .high:
            lastSource = .quick
            return .simpleAction(detected.action, status: Self.defaultStatus(for: detected.action.kind))
        case .low:
            lastSource = .quick
            return .choose(question: detected.question ?? "Which one do you mean?", options: Array(detected.options.prefix(6)),
                           pending: detected.action, slot: [.move, .copy].contains(detected.action.kind) ? .sources : .path)
        case .medium:
            return nil
        }
    }

    func route(_ input: String, context: String, answerContext: String = "", environment: QuickIntentDetector.Environment = .init(),
               onPartialReply: @escaping @MainActor (String) -> Void = { _ in }) async throws -> InteractionIntent {
        if let quick = quickRoute(input, environment: environment) { return quick }
        let conversationContext = [context, answerContext].filter { !$0.isEmpty }.joined(separator: "\n")
        // Obvious questions and follow-ups skip classification: one plain streamed answer.
        if ConversationDetector.isObviouslyConversational(input) {
            lastSource = .conversation
            let reply = try await PerformanceMonitor.shared.measure(.model, operation: "conversation answer") {
                try await model.converse(input: input, context: conversationContext, onPartialReply: onPartialReply)
            }
            let trimmed = reply.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return .conversation(trimmed) }
        }
        lastSource = .model
        let result = try await PerformanceMonitor.shared.measure(.model, operation: "interaction_router") {
            try await model.route(input: input, context: model is AlternativeModel ? conversationContext : context, onPartialReply: onPartialReply)
        }
        if result.kind == .conversation, !answerContext.isEmpty, !(model is AlternativeModel) {
            let answer = try await model.converse(input: input, context: conversationContext, onPartialReply: onPartialReply)
            return .conversation(answer)
        }
        let intent = Self.intent(from: result, input: input, context: context)
        guard case .simpleAction(let routed, let status) = intent else { return intent }
        return try await repaired(routed, status: status, input: input, context: context, environment: environment)
    }

    /// Bounded repair of a model-proposed action: deterministic normalisation and referents first,
    /// then at most one structured retry. Whatever is still missing is asked for by the builder, and
    /// actions the fast path cannot complete go to the planner. There are no retry loops.
    private func repaired(_ routed: RoutedAction, status: String, input: String, context: String,
                          environment: QuickIntentDetector.Environment) async throws -> InteractionIntent {
        var action = Self.normalised(routed, input: input, context: context, environment: environment)
        if action != routed { lastSource = .modelRepaired }
        let missing = action.missingSlots
        if !missing.isEmpty, input.split(separator: " ").count > 3 {
            let hint = "\(input)\n(For this \(action.kind.rawValue) action, fill in: \(missing.map(\.rawValue).joined(separator: ", ")), "
                + "using the user's words or the context paths; leave a field empty if it was not stated.)"
            let retry = try await PerformanceMonitor.shared.measure(.model, operation: "interaction_router retry") {
                try await model.route(input: hint, context: context, onPartialReply: { _ in })
            }
            if retry.kind == .action, let second = retry.action, second.kind == action.kind {
                action = Self.merging(action, with: Self.normalised(second, input: input, context: context, environment: environment))
                action = EntityGroundingValidator.validate(action, input: input, context: context, environment: environment)
                lastSource = .modelRetried
            }
        }
        if action.kind == .uiTask, !action.missingSlots.isEmpty {
            return .task(goal: context.isEmpty ? input : "\(input)\n\nContext from the conversation:\n\(context)")
        }
        return .simpleAction(action, status: status)
    }

    /// Deterministic normalisation of model output: phrasing fallback, wildcard filters, and an
    /// obvious-action reading of the same input filling any blank field.
    static func normalised(_ action: RoutedAction, input: String, context: String = "",
                           environment: QuickIntentDetector.Environment) -> RoutedAction {
        var value = SimpleActionBuilder.fillingFromPhrasing(grounded(action, input: input, context: context,
                                                                      environment: environment),
                                                            input: QuickIntentDetector.normalized(input))
        if let detected = QuickIntentDetector.detect(input, environment: environment), detected.action.kind == value.kind {
            value = merging(value, with: detected.action)
        }
        return EntityGroundingValidator.validate(value, input: input, context: context, environment: environment)
    }

    /// Model-proposed names must come from the user's words. The on-device model sometimes invents
    /// details (a "Desktop/" prefix, an app nobody asked for, the prompt's timestamp as a file name);
    /// ungrounded values are replaced by the user's own phrase or referent, or dropped so Hira asks.
    static func grounded(_ action: RoutedAction, input: String, context: String = "",
                         environment: QuickIntentDetector.Environment = .init()) -> RoutedAction {
        var value = action
        let text = QuickIntentDetector.normalized(input)
        let lower = text.lowercased()
        func mentioned(_ candidate: String) -> Bool {
            let name = (candidate as NSString).lastPathComponent.lowercased()
            // Grounded: in the user's words, in the conversation context (referents), or an existing item.
            return !name.isEmpty && (lower.contains(candidate.lowercased()) || lower.contains(name)
                || (!context.isEmpty && context.contains(candidate)) || Self.existsOnDisk(candidate))
        }
        // "open my OOP notes" is a document, not the Notes app: an app plus an item name means open the item.
        if value.kind == .openApplication, value.path?.nonEmpty != nil {
            value.kind = .openFile
        }
        // Only keep an app for a document when the user said which ("open report.pdf in Preview").
        if [.openFile, .readFile].contains(value.kind), let app = value.applicationName?.lowercased(),
           !(lower.contains(" in \(app)") || lower.contains(" with \(app)") || lower.contains(" using \(app)")) {
            value.applicationName = nil
        }
        if value.kind == .createFolder, let path = value.path?.nonEmpty, let name = value.destination?.nonEmpty, !name.contains("/") {
            // "a folder named Coursework on the desktop" sometimes comes back as path=Desktop, destination=Coursework.
            value.path = (QuickIntentDetector.folderName(path) ?? path) + "/" + name
            value.destination = nil
        }
        guard [.openFile, .readFile, .move, .copy, .rename, .delete].contains(value.kind),
              let path = value.path?.nonEmpty, !QuickIntentDetector.isReferentPhrase(path) else {
            return EntityGroundingValidator.validate(value, input: input, context: context, environment: environment)
        }
        if let token = QuickIntentDetector.fileToken(in: text) {
            if (path as NSString).lastPathComponent.caseInsensitiveCompare((token as NSString).lastPathComponent) != .orderedSame {
                value.path = token
            }
            return EntityGroundingValidator.validate(value, input: input, context: context, environment: environment)
        }
        guard !mentioned(path) else { return value }
        if [.move, .copy].contains(value.kind), let object = QuickIntentDetector.moveComponents(text)?.object {
            value.path = QuickIntentDetector.isReferentPhrase(object) ? object : QuickIntentDetector.cleanEntity(object)
        } else if [.openFile, .readFile].contains(value.kind), let object = QuickIntentDetector.openObject(text) {
            value.path = object
        } else {
            value.path = nil
        }
        return EntityGroundingValidator.validate(value, input: input, context: context, environment: environment)
    }

    /// Routing hint only (PermissionEngine still authorises every access): does this path name an item?
    private static func existsOnDisk(_ path: String) -> Bool {
        let expanded = (path as NSString).expandingTildeInPath
        let absolute = expanded.hasPrefix("/") ? expanded : NSHomeDirectory() + "/" + expanded
        return FileManager.default.fileExists(atPath: absolute)
    }

    /// Fills only blank fields of `base` from `other`.
    static func merging(_ base: RoutedAction, with other: RoutedAction) -> RoutedAction {
        var value = base
        if value.applicationName?.nonEmpty == nil { value.applicationName = other.applicationName }
        if value.path?.nonEmpty == nil, value.paths.isEmpty, value.sourceFolder?.nonEmpty == nil {
            value.path = other.path
            value.paths = other.paths
            value.sourceFolder = other.sourceFolder
        }
        if value.destination?.nonEmpty == nil { value.destination = other.destination }
        if value.newName?.nonEmpty == nil { value.newName = other.newName }
        if value.url?.nonEmpty == nil { value.url = other.url }
        if value.title?.nonEmpty == nil { value.title = other.title }
        if value.dueISO8601?.nonEmpty == nil { value.dueISO8601 = other.dueISO8601 }
        if value.fileExtension?.nonEmpty == nil { value.fileExtension = other.fileExtension }
        if value.nameContains?.nonEmpty == nil { value.nameContains = other.nameContains }
        value.screenshotsOnly = value.screenshotsOnly || other.screenshotsOnly
        return value
    }

    /// Pure mapping from a routing result to an intent. An informational answer never executes.
    static func intent(from result: RoutingResult, input: String, context: String) -> InteractionIntent {
        switch result.kind {
        case .conversation:
            let reply = result.reply.trimmingCharacters(in: .whitespacesAndNewlines)
            return .conversation(reply.isEmpty ? "I’m not sure how to answer that." : reply)
        case .clarify:
            return .clarification(question: result.reply.isEmpty ? "Could you say a bit more?" : result.reply,
                                  options: Array(result.options.prefix(6)))
        case .task:
            if let organise = SimpleActionBuilder.organiseAction(from: input) {
                return .simpleAction(organise, status: defaultStatus(for: organise.kind))
            }
            return .task(goal: context.isEmpty ? input : "\(input)\n\nContext from the conversation:\n\(context)")
        case .action:
            guard let action = result.action else {
                return .task(goal: context.isEmpty ? input : "\(input)\n\nContext from the conversation:\n\(context)")
            }
            return .simpleAction(action, status: result.reply.isEmpty ? defaultStatus(for: action.kind) : result.reply)
        }
    }

    static func defaultStatus(for kind: RoutedAction.Kind) -> String {
        switch kind {
        case .openApplication, .openFile, .openURL: "Opening…"
        case .findFile: "Searching…"
        case .move: "Moving…"
        case .copy: "Copying…"
        case .rename: "Renaming…"
        case .delete: "Moving to Hira recovery…"
        case .createFolder: "Creating folder…"
        case .createReminder: "Adding reminder…"
        case .readFile: "Reading…"
        case .uiTask: "Working…"
        }
    }
}

/// On-device Foundation Models routing. One streamed structured call returns either a conversational
/// answer or a typed action, so simple requests never pay for classify → plan → answer round trips.
@MainActor
final class FoundationRoutingModel: RoutingModel {
    @Generable enum GeneratedKind { case conversation, action, task, clarify }

    @Generable enum GeneratedAction {
        case none
        case openApplication, openFile, openURL, findFile, createFolder, move, copy, rename, delete
        case createReminder, readFile, uiTask
    }

    /// Kept deliberately small: the schema is part of every prompt, and prefill time is most of the
    /// time to first text (the full v1.3 schema cost ~0.7 s per request). Details the user states
    /// precisely (dates, "older than", "screenshots", "replace") are parsed deterministically instead.
    @Generable struct GeneratedRoute {
        @Guide(description: "conversation: anything answered in words: questions, explanations, examples, code, chat, follow-ups like “give me a Python example”. action: one operation on the Mac now, even on many files, e.g. “open Calculator”, “move X into Y”, “remind me to call Sam”. task: several different operations together. clarify: genuinely ambiguous.")
        var kind: GeneratedKind
        // Required (the on-device model often omits optional fields): which action, or none.
        @Guide(description: "The operation for kind action; none otherwise.")
        var action: GeneratedAction
        @Guide(description: "conversation: the answer. When the user asks for code or an example in a programming language, the answer must contain real code: a short program in that language's syntax about the topic being discussed, not a description of one. Otherwise 2-4 short sentences unless asked for detail. action: a 2-4 word status. clarify: the question.")
        var reply: String
        // Core fields are required strings (empty when not applicable): the on-device model reliably
        // fills required fields, but often leaves optional ones out.
        @Guide(description: "App the user named, else empty.")
        var applicationName: String
        @Guide(description: "The file or folder acted on, as written or from the context paths for it/that; else empty.")
        var path: String
        @Guide(description: "move/copy destination folder as written; else empty.")
        var destination: String
        @Guide(description: "Several explicit items, or the context paths for them/those.")
        var paths: [String]?
        var newName: String?
        @Guide(description: "Folder filtered when moving by type, e.g. Downloads.")
        var sourceFolder: String?
        @Guide(description: "Extension filter without dot, e.g. pdf.")
        var fileExtension: String?
        @Guide(description: "Words the name must contain.")
        var nameContains: String?
        var url: String?
        @Guide(description: "Reminder title.")
        var title: String?
        @Guide(description: "uiTask: what to do inside the app.")
        var goal: String?
    }

    static let instructions = """
        You are Hira, a private on-device macOS assistant. Classify the latest message and respond in one result.
        Answer questions yourself as kind=conversation; never claim to have done an action in a reply.
        Use the earlier conversation for follow-ups: “give me an example” means of what was just discussed; \
        “explain it more simply” or “make that shorter” re-explains the last topic in fewer, plainer words. \
        Never repeat the previous answer, and never ask for clarification the conversation already answers.
        Keep answers short and plain (small panel); expand only when asked. When asked for an example, give it; \
        an example “in Java/Python/Swift/…” is a short code snippet in that language.
        Actions: openApplication(applicationName) launches an app; openFile(path) opens a named document or item, \
        even if its name contains an app's name (“open my OOP notes”); openURL(url); findFile(nameContains); \
        createFolder(path); move or copy (paths or path, or sourceFolder with fileExtension/nameContains, and destination); \
        rename(path, newName); delete(path), recoverable; createReminder(title); readFile(path) when asked what a \
        document says; uiTask(applicationName, goal) to type or click inside an app.
        Moving or copying any number of files into one folder is one action. Keep names and paths exactly as written; \
        never invent files or folders. it/that/them/those mean the context paths. \
        Use kind=task only for several different dependent steps.
        """

    /// Route the complete input accepted by the command field, including trailing instructions.
    static let maximumInputCharacters = ModelContextLimits.promptCharacters
    /// Sampling temperature for routing and answers.
    static var temperature = 0.2
    /// Tokens kept free for the structured answer itself.
    static let reservedResponseTokens = 600

    static let conversationInstructions = """
        You are Hira, a private on-device macOS assistant; your answer appears in a small panel. Answer the latest \
        message directly in plain text: 2-4 short sentences unless the user asks for more detail. When asked for code \
        or an example in a programming language, reply with a short, correct code snippet in that language. \
        Use the earlier conversation for follow-ups: “it” and “that” mean what was just discussed, “explain it more \
        simply” re-explains it in plainer words, and “give me an example” is an example of it. Never repeat your \
        previous answer. Never claim to have done anything on the Mac.
        """

    private var prepared: LanguageModelSession?
    private var preparedConversation: LanguageModelSession?

    func prepare() {
        guard SystemLanguageModel.default.isAvailable else { return }
        if prepared == nil {
            let session = LanguageModelSession(model: .default, instructions: Self.instructions)
            session.prewarm()
            prepared = session
        }
        if preparedConversation == nil {
            preparedConversation = LanguageModelSession(model: .default, instructions: Self.conversationInstructions)
        }
    }

    func converse(input: String, context: String, onPartialReply: @escaping @MainActor (String) -> Void) async throws -> String {
        func stream(_ session: LanguageModelSession, _ prompt: String) async throws -> String {
            var text = ""
            for try await snapshot in session.streamResponse(to: prompt, options: GenerationOptions(
                temperature: Self.temperature, maximumResponseTokens: Self.reservedResponseTokens)) {
                text = snapshot.content
                onPartialReply(text)
            }
            return text
        }
        let session = preparedConversation ?? LanguageModelSession(model: .default, instructions: Self.conversationInstructions)
        preparedConversation = nil
        PerformanceMonitor.shared.event(.model, "conversation_session_start")
        let bounded = ModelContextLimits.boundedText(input, limit: Self.maximumInputCharacters)
        var reply: String
        do {
            reply = try await stream(session, "\(context.isEmpty ? "" : context + "\n")Latest message to answer: \(bounded)")
        } catch LanguageModelError.contextSizeExceeded {
            try Task.checkCancellation()
            let fresh = LanguageModelSession(model: .default, instructions: Self.conversationInstructions)
            reply = try await stream(fresh, "Recent context: \(context.suffix(320))\nLatest message: \(bounded)")
        }
        if Self.repeatsContext(reply, context: context) || Self.isDegenerate(reply) {
            // One retry with the topics only, never the reply text it copied.
            let topics = context.split(separator: "\n").filter { $0.hasPrefix("- The user said: ") }
                .map { $0.dropFirst("- The user said: ".count) }.joined(separator: "; ")
            let retry = LanguageModelSession(model: .default, instructions: Self.conversationInstructions)
            reply = try await stream(retry, "The conversation so far was about: \(topics)\nLatest message to answer "
                                     + "(answer it directly; do not restate earlier answers): \(bounded)")
        }
        return reply
    }

    func route(input: String, context: String,
               onPartialReply: @escaping @MainActor (String) -> Void) async throws -> RoutingResult {
        // Each request gets a fresh single-use session (prepared on summon when possible) so the
        // transcript never grows; conversational continuity comes from the bounded context instead.
        let session = prepared ?? LanguageModelSession(model: .default, instructions: Self.instructions)
        prepared = nil
        let prompt = """
            Now: \(ISO8601DateFormatter().string(from: Date())) (\(TimeZone.current.identifier))
            \(context.isEmpty ? "" : context + "\n")Latest message to answer: \(ModelContextLimits.boundedText(input, limit: Self.maximumInputCharacters))
            """
        PerformanceMonitor.shared.event(.model, "conversation_session_start")
        let stream = session.streamResponse(to: prompt, generating: GeneratedRoute.self,
                                            options: GenerationOptions(temperature: Self.temperature,
                                                                       maximumResponseTokens: Self.reservedResponseTokens))
        var last: GeneratedContent?
        var streamingReply = false
        var route: GeneratedRoute
        do {
            for try await snapshot in stream {
                last = snapshot.rawContent
                if snapshot.content.kind == .conversation, let partial = snapshot.content.reply, !partial.isEmpty {
                    streamingReply = true
                    onPartialReply(partial)
                }
            }
            guard let last else { throw RoutingError.empty }
            route = try GeneratedRoute(last)
        } catch LanguageModelError.contextSizeExceeded {
            try Task.checkCancellation()
            streamingReply = false
            let fresh = LanguageModelSession(model: .default, instructions: Self.instructions)
            let compact = "Recent context: \(context.suffix(320))\nLatest request: \(input)"
            route = try await fresh.respond(to: compact, generating: GeneratedRoute.self,
                options: GenerationOptions(temperature: Self.temperature, maximumResponseTokens: Self.reservedResponseTokens),
                contextOptions: ContextOptions(includeSchemaInPrompt: false)).content
        }
        // Guard: a reply that just repeats the previous answer, or degenerates into a loop of the same
        // token (an occasional small-model failure), gets exactly one direct retry.
        if route.kind == .conversation, Self.repeatsContext(route.reply, context: context) || Self.isDegenerate(route.reply) {
            // Retry with the topic only (the user's earlier messages), not the reply text it copied.
            let topics = context.split(separator: "\n").filter { $0.hasPrefix("- The user said: ") }
                .map { $0.dropFirst("- The user said: ".count) }.joined(separator: "; ")
            let retry = LanguageModelSession(model: .default, instructions: Self.instructions)
            let response = try await retry.respond(to: """
                Now: \(ISO8601DateFormatter().string(from: Date())) (\(TimeZone.current.identifier))
                The conversation so far was about: \(topics)
                Latest message to answer (answer it directly; do not restate earlier answers): \(ModelContextLimits.boundedText(input, limit: Self.maximumInputCharacters))
                """, generating: GeneratedRoute.self,
                options: GenerationOptions(temperature: 0.4, maximumResponseTokens: Self.reservedResponseTokens))
            route = response.content
            streamingReply = false
        }
        if !streamingReply, route.kind == .conversation { onPartialReply(route.reply) }
        return Self.result(from: route)
    }

    func answer(question: String, document: String, context: String,
                onPartialReply: @escaping @MainActor (String) -> Void) async throws -> String {
        let session = LanguageModelSession(model: .default, instructions: """
            You are Hira. Answer the user's question about the supplied document concisely and accurately. \
            If the document text is empty or unrelated, say what you can and cannot tell.
            """)
        let stream = session.streamResponse(to: """
            \(context.isEmpty ? "" : context + "\n")Question: \(question)
            Document text (may be truncated):
            \(ModelContextLimits.boundedText(document, limit: 6_000))
            """, options: GenerationOptions(maximumResponseTokens: Self.reservedResponseTokens))
        var text = ""
        for try await snapshot in stream {
            text = snapshot.content
            onPartialReply(text)
        }
        return text
    }

    /// True when a conversational reply adds nothing: it is already wholly contained in the context.
    /// (Restating the definition and then adding an example is a legitimate answer, not an echo.)
    static func repeatsContext(_ reply: String, context: String) -> Bool {
        let trimmed = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 40, !context.isEmpty else { return false }
        return context.contains(String(trimmed.prefix(300)))
    }

    /// "void.interface.interface.interface": a few distinct tokens repeated, with little else.
    static func isDegenerate(_ reply: String) -> Bool {
        let tokens = reply.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        guard tokens.count >= 4 else { return false }
        return Double(Set(tokens).count) / Double(tokens.count) <= 0.5 && reply.count < 120
    }

    static func result(from route: GeneratedRoute) -> RoutingResult {
        let kind: RoutingResult.Kind = switch route.kind {
        case .conversation: .conversation
        case .action: .action
        case .task: .task
        case .clarify: .clarify
        }
        var action: RoutedAction?
        if kind == .action, route.action != .none {
            let actionKind: RoutedAction.Kind = switch route.action {
            case .none: .openApplication
            case .openApplication: .openApplication
            case .openFile: .openFile
            case .openURL: .openURL
            case .findFile: .findFile
            case .createFolder: .createFolder
            case .move: .move
            case .copy: .copy
            case .rename: .rename
            case .delete: .delete
            case .createReminder: .createReminder
            case .readFile: .readFile
            case .uiTask: .uiTask
            }
            action = RoutedAction(kind: actionKind, applicationName: route.applicationName.nonEmpty, path: route.path.nonEmpty,
                paths: route.paths ?? [], destination: route.destination.nonEmpty, newName: route.newName,
                sourceFolder: route.sourceFolder, fileExtension: route.fileExtension, nameContains: route.nameContains,
                url: route.url, title: route.title, goal: route.goal)
        }
        return RoutingResult(kind: kind, reply: route.reply, action: action)
    }
}

enum RoutingError: LocalizedError {
    case empty
    var errorDescription: String? { "Hira didn’t get a response. Try again." }
}
