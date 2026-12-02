import Foundation

/// The result of preparing one routed action for execution.
enum PreparedInteraction: Equatable {
    case plan(TaskPlan)
    /// Pick one option; it fills `slot` of `pending`, which then resumes.
    case clarification(question: String, options: [String], pending: RoutedAction, slot: RoutedAction.Slot)
    /// A mandatory field is missing: the user's next input fills `slot` of `pending`.
    case needsInput(question: String, pending: RoutedAction, slot: RoutedAction.Slot)
    case readThenAnswer(path: String, followUp: TaskPlan?)
    case reply(String)
}

/// Simple-action fast path: one routed action → a one- or two-step typed plan, no planner call.
/// Loose references ("my report", "it", "University") are resolved here; everything still runs
/// through the orchestrator, TaskPolicy, ApprovalPolicy, and PermissionEngine.
@MainActor
struct SimpleActionBuilder {
    let files: HiraRuntime
    let referents: ConversationReferents
    /// Cached, model-free app lookup; an unknown app is caught here instead of failing at runtime.
    var isApplication: (String) -> Bool = { _ in true }

    private static let pronouns: Set<String> = ["it", "that", "this", "them", "those", "these", "the file", "that file",
                                                "this file", "the folder", "that folder", "they"]

    func build(_ original: RoutedAction, input: String) async throws -> PreparedInteraction {
        let action = substitutingReferents(in: Self.fillingFromPhrasing(original, input: input), input: input)
        if let slot = action.missingSlots.first {
            return .needsInput(question: action.question(for: slot), pending: action, slot: slot)
        }
        let title = Self.title(for: action)
        func plan(_ steps: [TaskStep]) -> PreparedInteraction {
            .plan(TaskPlan(origin: .simpleAction, title: title, userGoal: input, steps: steps))
        }
        switch action.kind {
        case .openApplication:
            let name = action.applicationName ?? ""
            guard isApplication(name) else {
                if QuickIntentDetector.looksLikeFile(name) {
                    var file = action
                    file.kind = .openFile
                    file.path = name
                    file.applicationName = nil
                    return try await build(file, input: input)
                }
                return .reply("I couldn’t find an app called “\(name)”.")
            }
            return plan([TaskStep(order: 0, domain: .applications, capabilityIdentifier: CapabilityRegistry.launchApplication.id,
                                  arguments: .application(name: name, bundleIdentifier: nil))])
        case .openURL:
            return plan([TaskStep(order: 0, domain: .applications, capabilityIdentifier: CapabilityRegistry.openURL.id,
                                  arguments: .openURL(action.url ?? ""))])
        case .findFile:
            let query = action.nameContains?.nonEmpty ?? action.path?.nonEmpty ?? input
            return plan([TaskStep(order: 0, domain: .files, capabilityIdentifier: CapabilityRegistry.search.id,
                                  arguments: .fileQuery(query))])
        case .openFile:
            let reference = action.path?.nonEmpty ?? action.nameContains ?? ""
            switch try await files.resolveLooseItem(reference) {
            case .found(let path):
                return plan([TaskStep(order: 0, domain: .applications, capabilityIdentifier: CapabilityRegistry.openResource.id,
                                      arguments: .openResource(path: path, applicationName: action.applicationName))])
            case .ambiguous(let candidates):
                return .clarification(question: "Which one should I open?", options: candidates, pending: action, slot: .path)
            case .notFound:
                if reference.contains("/") { return .reply("I couldn’t find “\(reference)”.") }
                // Search for it, then open the newest match: still no planner round trip.
                let search = TaskStep(order: 0, domain: .files, capabilityIdentifier: CapabilityRegistry.search.id,
                                      arguments: .fileQuery((reference as NSString).lastPathComponent))
                let open = TaskStep(order: 1, domain: .applications, capabilityIdentifier: CapabilityRegistry.openResource.id,
                                    arguments: .openResource(path: "{{latestFile}}", applicationName: action.applicationName),
                                    dependencies: [search.id])
                return plan([search, open])
            }
        case .createFolder:
            var path = FileService.trimmedFolder(action.path?.nonEmpty ?? action.destination ?? "")
            let (parent, name) = FileService.split(path)
            if !parent.isEmpty {
                switch try await resolveFolder(parent) {
                case .path(let resolved): path = resolved + "/" + name
                case .ambiguous(let candidates):
                    var pending = action
                    pending.path = name
                    return .clarification(question: "Which “\((parent as NSString).lastPathComponent)” folder?",
                                          options: candidates.map { $0 + "/" + name }, pending: pending, slot: .path)
                }
            }
            if action.usesDefaultFolderName { path = try await files.keepBothDestination(for: path) }
            return plan([TaskStep(order: 0, domain: .files, capabilityIdentifier: CapabilityRegistry.createFolder.id,
                                  arguments: .fileMutation(.createFolder(path: path)))])
        case .move, .copy:
            var destination = action.destination ?? ""
            var sourceFolder = action.sourceFolder
            if let source = sourceFolder {
                switch try await resolveFolder(source) {
                case .path(let path): sourceFolder = path
                case .ambiguous(let candidates):
                    return .clarification(question: "Which “\(source)” folder contains the items?", options: candidates,
                                          pending: action, slot: .sources)
                }
            }
            if action.newFolderInSource, let sourceFolder {
                guard !destination.contains("/"), !destination.contains("\\"), ![".", ".."].contains(destination) else {
                    return .needsInput(question: "What single name should I use for the folder in \(sourceFolder)?",
                                       pending: action, slot: .destination)
                }
                destination = sourceFolder + "/" + destination
                if try await files.itemExists(destination) {
                    return .needsInput(question: "“\(destination)” already exists. What should I call the new folder?",
                                       pending: action, slot: .destination)
                }
            } else {
                switch try await resolveFolder(destination) {
                case .path(let resolved): destination = resolved
                case .ambiguous(let candidates):
                    return .clarification(question: "Which “\(destination)” folder?", options: candidates,
                                          pending: action, slot: .destination)
                }
            }
            var sources = action.paths.compactMap(\.nonEmpty)
            if sources.isEmpty, action.sourceFolder?.nonEmpty == nil, let single = action.path?.nonEmpty { sources = [single] }
            let spec = FileOrganizeSpec(operation: action.kind == .move ? .move : .copy, sources: sources,
                sourceFolder: sources.isEmpty ? sourceFolder : nil,
                extensions: action.fileExtension.map { [$0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". "))] } ?? [],
                nameContains: action.nameContains?.nonEmpty, olderThanDays: action.olderThanDays,
                screenshotsOnly: action.screenshotsOnly, includeFolders: action.includeFolders || !sources.isEmpty,
                destinationFolder: destination, requireNewDestination: action.newFolderInSource ? true : nil, collision: action.replaceExisting ? .replace : nil)
            return plan([TaskStep(order: 0, domain: .files, capabilityIdentifier: CapabilityRegistry.organize.id,
                                  arguments: .organize(spec))])
        case .rename:
            guard let reference = action.path?.nonEmpty, let newName = action.newName?.nonEmpty,
                  !newName.contains("/") else { return .reply("What should I rename, and to what?") }
            switch try await files.resolveLooseItem(reference) {
            case .found(let path):
                let parent = FileService.split(path).parent
                let target = parent.isEmpty ? newName : parent + "/" + newName
                return plan([TaskStep(order: 0, domain: .files, capabilityIdentifier: CapabilityRegistry.rename.id,
                                      arguments: .fileMutation(.move(source: path, destination: target)))])
            case .ambiguous(let candidates):
                return .clarification(question: "Which one should I rename?", options: candidates, pending: action, slot: .path)
            case .notFound:
                return .reply("I couldn’t find “\(reference)”.")
            }
        case .delete:
            let reference = action.path ?? ""
            switch try await files.resolveLooseItem(reference) {
            case .found(let path):
                return plan([TaskStep(order: 0, domain: .files, capabilityIdentifier: CapabilityRegistry.delete.id,
                                      arguments: .fileMutation(.delete(source: path)))])
            case .ambiguous(let candidates):
                return .clarification(question: "Which one should I delete?", options: candidates, pending: action, slot: .path)
            case .notFound:
                return .reply("I couldn’t find “\(reference)”.")
            }
        case .createReminder:
            let title = action.title?.nonEmpty ?? action.goal ?? ""
            let due = Self.dueDate(action.dueISO8601, input: input)
            let draft = ReminderDraft(title: title, dueDate: due, dueIsDateOnly: false,
                                      timeZoneIdentifier: TimeZone.current.identifier, listName: "", notes: nil, priority: 0)
            return plan([TaskStep(order: 0, domain: .reminders, capabilityIdentifier: CapabilityRegistry.createReminder.id,
                                  arguments: .createReminder(draft))])
        case .readFile:
            let reference = action.path ?? ""
            switch try await files.resolveLooseItem(reference) {
            case .found(let path):
                var followUp: TaskPlan?
                if let destination = action.destination?.nonEmpty {
                    let spec = FileOrganizeSpec(sources: [path], includeFolders: true, destinationFolder: destination)
                    followUp = TaskPlan(origin: .simpleAction, title: "Move \((path as NSString).lastPathComponent) to \(destination)", userGoal: input,
                        steps: [TaskStep(order: 0, domain: .files, capabilityIdentifier: CapabilityRegistry.organize.id,
                                         arguments: .organize(spec))])
                }
                return .readThenAnswer(path: path, followUp: followUp)
            case .ambiguous(let candidates):
                return .clarification(question: "Which document do you mean?", options: candidates, pending: action, slot: .path)
            case .notFound:
                return .reply("I couldn’t find “\(reference)”.")
            }
        case .uiTask:
            let app = action.applicationName ?? ""
            return plan([TaskStep(order: 0, domain: .uiControl, capabilityIdentifier: CapabilityRegistry.performUITask.id,
                                  arguments: .uiTask(applicationName: app, bundleIdentifier: nil, goal: action.goal?.nonEmpty ?? input))])
        }
    }

    enum FolderResolution: Equatable {
        case path(String)
        case ambiguous([String])
    }

    /// "University" → the one existing folder with that name (e.g. Documents/University). The literal
    /// path is kept when it exists, when it is an explicit path, or when no folder by that name exists
    /// (organise then creates it, as an undoable change).
    func resolveFolder(_ reference: String) async throws -> FolderResolution {
        let trimmed = FileService.trimmedFolder(reference)
        guard !trimmed.isEmpty, !trimmed.contains("/"), trimmed != "~",
              try await !files.itemExists(trimmed) else { return .path(trimmed) }
        let matches = try await files.existingFolders(named: trimmed)
        switch matches.count {
        case 0: return .path(trimmed)
        case 1: return .path(matches[0])
        default: return .ambiguous(Array(matches.prefix(6)))
        }
    }

    /// "open it" / "move those": the model should already use context paths; this is the safety net
    /// when it echoes the pronoun instead. Only unambiguous referents are substituted.
    func substitutingReferents(in action: RoutedAction, input: String) -> RoutedAction {
        var value = action
        let files = referents.lastFiles
        func isPronoun(_ text: String?) -> Bool {
            guard let text = text?.lowercased().trimmingCharacters(in: .whitespaces) else { return false }
            return Self.pronouns.contains(text)
        }
        if isPronoun(value.path) || (value.path == nil && [.openFile, .rename, .delete, .readFile].contains(value.kind)) {
            if files.count == 1 { value.path = files[0] }
            else if isPronoun(value.path) { value.path = nil }
        }
        let lower = input.lowercased()
        let refersToGroup = ["them", "those", "these", " it", "that"].contains(where: lower.contains)
        if [.move, .copy].contains(value.kind), refersToGroup, value.sourceFolder?.nonEmpty == nil,
           value.paths.allSatisfy({ isPronoun($0) }), value.path == nil || isPronoun(value.path), !files.isEmpty {
            value.paths = files
            value.path = nil
        }
        if value.kind == .openApplication, isPronoun(value.applicationName), let app = referents.lastApplication {
            value.applicationName = app
        }
        return value
    }

    /// Deterministic safety net for common phrasings when the model leaves a field blank:
    /// "open Calculator", "move X into Y", "copy X to Y", "rename X to Y". Only fills empty fields.
    nonisolated static func fillingFromPhrasing(_ action: RoutedAction, input: String) -> RoutedAction {
        if action.newFolderInSource { return action }
        var value = action
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".!?")))
        func capture(_ pattern: String) -> [String]? {
            guard let expression = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
                  let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
            return (1..<match.numberOfRanges).compactMap { Range(match.range(at: $0), in: text).map { String(text[$0]) } }
        }
        func clean(_ value: String) -> String? {
            var result = value.trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”‘’"))
            for article in ["the ", "my "] where result.lowercased().hasPrefix(article) { result.removeFirst(article.count) }
            for suffix in [" folder", " app", " application"] where result.lowercased().hasSuffix(suffix) {
                result.removeLast(suffix.count)
            }
            return result.nonEmpty
        }
        // A wildcard path ("Downloads/*.pdf") is a filter, not a file: turn it into folder + filter.
        if [.move, .copy].contains(value.kind), let path = value.path, path.contains("*"), value.sourceFolder?.nonEmpty == nil {
            let (folder, pattern) = FileService.split(path)
            value.sourceFolder = folder.nonEmpty ?? value.sourceFolder
            let lowered = pattern.lowercased()
            if lowered.hasPrefix("*."), !lowered.dropFirst(2).contains("*") {
                value.fileExtension = String(lowered.dropFirst(2))
            } else {
                let words = lowered.replacingOccurrences(of: "*", with: " ").trimmingCharacters(in: .whitespaces)
                if !words.isEmpty { value.nameContains = words }
            }
            value.path = nil
        }
        // "move all the PDFs from Downloads into X": the phrasing states the selection precisely, so it
        // fills whatever the model left out (a bare folder in `path` becomes the source folder).
        if [.move, .copy].contains(value.kind), value.paths.isEmpty, value.sourceFolder?.nonEmpty == nil,
           let parsed = organiseAction(from: input) {
            if value.path.map(FileService.trimmedFolder)?.lowercased() == parsed.sourceFolder?.lowercased() || value.path == nil {
                value.path = nil
                value.sourceFolder = parsed.sourceFolder
                value.fileExtension = value.fileExtension?.nonEmpty ?? parsed.fileExtension
                value.nameContains = value.nameContains?.nonEmpty ?? parsed.nameContains
                value.screenshotsOnly = value.screenshotsOnly || parsed.screenshotsOnly
            }
            if value.destination?.nonEmpty == nil { value.destination = parsed.destination }
        }
        // Details stated precisely in the user's words are parsed here, not by the model.
        let lowered = text.lowercased()
        if [.move, .copy].contains(value.kind) {
            if lowered.contains("screenshot") || lowered.contains("screen shot") { value.screenshotsOnly = true }
            if lowered.range(of: #"\b(replace|replacing|overwrite|overwriting)\b"#, options: .regularExpression) != nil {
                value.replaceExisting = true
            }
            if value.olderThanDays == nil, let age = capture(#"older than\s+(\d{1,4})\s+(day|days|week|weeks|month|months)"#),
               age.count == 2, let amount = Int(age[0]) {
                value.olderThanDays = amount * (age[1].hasPrefix("week") ? 7 : age[1].hasPrefix("month") ? 30 : 1)
            }
        }
        if value.kind == .createReminder, value.dueISO8601 == nil {
            value.dueISO8601 = QuickIntentDetector.detect("remind me " + text)?.action.dueISO8601
                ?? QuickIntentDetector.detect(text)?.action.dueISO8601
        }
        switch value.kind {
        case .openApplication where value.applicationName?.nonEmpty == nil:
            if let parts = capture(#"^(?:please\s+)?(?:open|launch|start|run|switch to)\s+(.+)$"#) {
                value.applicationName = clean(parts[0])
            }
        case .move, .copy:
            if let parts = capture(#"^(?:please\s+)?(?:move|copy|put)\s+(.+?)\s+(?:into|in|to)\s+(.+)$"#), parts.count == 2 {
                if value.destination?.nonEmpty == nil { value.destination = clean(parts[1]) }
                let source = clean(parts[0])
                let isFilter = source.map { ["all ", "every", "the ", "these", "those", "them"].contains(where: $0.lowercased().hasPrefix) } ?? true
                if value.path?.nonEmpty == nil, value.paths.isEmpty, value.sourceFolder?.nonEmpty == nil, !isFilter,
                   let source, source.contains("/") || source.contains(".") {
                    value.path = source
                }
            }
        case .createReminder where (value.title?.nonEmpty ?? value.goal?.nonEmpty) == nil:
            if let parts = capture(#"^(?:please\s+)?remind me(?:\s+(?:tomorrow|today|tonight|later))?\s+to\s+(.+?)(?:\s+(?:tomorrow|today|tonight))?$"#) {
                value.title = clean(parts[0])
            }
        case .rename:
            if let parts = capture(#"^(?:please\s+)?rename\s+(.+?)\s+(?:to|as)\s+(.+)$"#), parts.count == 2 {
                if value.path?.nonEmpty == nil { value.path = clean(parts[0]) }
                if value.newName?.nonEmpty == nil { value.newName = clean(parts[1]) }
            }
        default:
            break
        }
        return value
    }

    /// Safety net when the model calls a plain organise request a multi-step task:
    /// "move all screenshots from my Desktop into Screenshots", "copy every PDF in Downloads to Documents/PDFs".
    nonisolated static func organiseAction(from input: String) -> RoutedAction? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".!?")))
        let pattern = #"^(?:please\s+)?(move|copy|put|place|transfer)\s+(everything|(?:the\s+)?contents|(?:all|every|each)\s+(?:of\s+)?(?:the\s+|my\s+)?[^/]+?)(?:\s+(?:from|in|on|of)\s+(?:the\s+|my\s+)?(.+?))?\s+(?:into|to)\s+(?:the\s+|my\s+)?(.+)$"#
        guard let expression = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), match.numberOfRanges == 5,
              let verb = Range(match.range(at: 1), in: text), let what = Range(match.range(at: 2), in: text),
              let to = Range(match.range(at: 4), in: text) else { return nil }
        var action = RoutedAction(kind: text[verb].lowercased() == "copy" ? .copy : .move)
        action.sourceFolder = Range(match.range(at: 3), in: text).flatMap { QuickIntentDetector.folderName(String(text[$0])) }
        let target = String(text[to])
        let newFolder = #/^(?:a\s+)?new\s+(?:folder|directory)(?:\s+(?:called|named|titled)\b)?(?:\s+(.+))?$/#.ignoresCase()
        if let match = target.wholeMatch(of: newFolder) {
            action.newFolderInSource = true
            action.destination = match.output.1.map(String.init)?
                .trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”‘’")).nonEmpty
        } else {
            action.destination = QuickIntentDetector.folderName(target)
        }
        let filter = text[what].lowercased().replacingOccurrences(
            of: #"^(?:all|each|every)\s+(?:of\s+)?(?:the\s+|my\s+)?"#, with: "", options: .regularExpression)
        action.includeFolders = ["everything", "contents", "the contents", "items", "item", "things", "stuff"].contains(filter)
        guard action.sourceFolder != nil || (action.newFolderInSource && action.includeFolders) else { return nil }
        let extensions: [(String, String)] = [("pdf", "pdf"), ("png", "png"), ("jpg", "jpg"), ("jpeg", "jpeg"), ("txt", "txt"),
            ("docx", "docx"), ("zip", "zip"), ("dmg", "dmg"), ("mov", "mov"), ("mp4", "mp4"), ("csv", "csv")]
        if filter.contains("screenshot") || filter.contains("screen shot") { action.screenshotsOnly = true }
        else if let match = extensions.first(where: { filter.contains($0.0) }) { action.fileExtension = match.1 }
        else if !action.includeFolders && !["file", "files", "document", "documents"].contains(filter) {
            action.nameContains = filter.hasSuffix("s") ? String(filter.dropLast()) : filter
        }
        return action
    }

    static func title(for action: RoutedAction) -> String {
        switch action.kind {
        case .openApplication: "Open \(action.applicationName ?? "app")"
        case .openFile: "Open \((action.path.map { ($0 as NSString).lastPathComponent }) ?? "file")"
        case .openURL: "Open web address"
        case .findFile: "Find \(action.nameContains ?? action.path ?? "files")"
        case .createFolder: "Create folder \(action.path ?? action.destination ?? "")"
        case .move: "Move to \(action.destination ?? "folder")"
        case .copy: "Copy to \(action.destination ?? "folder")"
        case .rename: "Rename to \(action.newName ?? "")"
        case .delete: "Delete \((action.path.map { ($0 as NSString).lastPathComponent }) ?? "item")"
        case .createReminder: "Reminder: \(action.title ?? "")"
        case .readFile: "Read \((action.path.map { ($0 as NSString).lastPathComponent }) ?? "document")"
        case .uiTask: "Work in \(action.applicationName ?? "app")"
        }
    }

    /// Explicit ISO-8601 wins; "tomorrow" is resolved deterministically in the local calendar.
    static func dueDate(_ iso: String?, input: String, now: Date = Date()) -> Date? {
        if let iso, let date = ISO8601DateFormatter().date(from: iso) { return date }
        if input.localizedCaseInsensitiveContains("tomorrow"),
           let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: now) {
            return Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow)
        }
        return nil
    }
}

extension String {
    var nonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
