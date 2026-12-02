import Foundation

/// How sure Hira is about what an input means. Internal only; never shown to the user as a number.
enum RoutingConfidence: Int, Comparable, Sendable {
    /// Ask rather than guess (e.g. "open it" when several recent files could be meant).
    case low
    /// Plausible but incomplete: repair with the model/referents, or plan.
    case medium
    /// Obvious and complete: execute the simple action directly.
    case high

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// Result of lightweight obvious-action detection.
struct QuickRoute: Equatable, Sendable {
    var action: RoutedAction
    var confidence: RoutingConfidence
    /// Low confidence: the question to ask instead of guessing, with concrete options.
    var question: String?
    var options: [String] = []
}

/// Lightweight obvious-action detection that runs before any model call. It uses normalised verbs,
/// known entity types (installed apps, paths and file names, well-known folders, dates), and the
/// conversation's referents. It only claims inputs it is sure about; everything else goes to the
/// InteractionRouter. It never executes anything: its output is a typed action that still passes
/// the builder, TaskPolicy, ApprovalPolicy, and PermissionEngine.
enum QuickIntentDetector {
    struct Environment {
        var referents = ConversationReferents()
        /// True when the name is an installed application (cached lookup, no model).
        var isApplication: (String) -> Bool = { _ in false }
        var now = Date()
        var frontmostName: () -> String? = { nil }
    }

    static func isScreenDescription(_ input: String) -> Bool {
        let text = normalized(input).lowercased().replacingOccurrences(of: "’", with: "'")
        return ["what's on my screen", "what is on my screen", "what's on the screen", "what is on the screen",
                "describe my screen", "describe the screen", "describe this window", "describe the current window",
                "what am i looking at", "take a screenshot and describe it"].contains(text)
    }

    static func detect(_ input: String, environment: Environment = Environment()) -> QuickRoute? {
        let text = normalized(input)
        guard !text.isEmpty, text.count <= 300 else { return nil }
        if isScreenDescription(text) {
            return QuickRoute(action: RoutedAction(kind: .uiTask, applicationName: environment.frontmostName(), goal: text),
                              confidence: .high)
        }
        let currentWindow = #/^(?:in (?:this|the current|the active) (?:app|window),?\s+)((?:click|press|focus|type|enter|select)\s+.+)$/#.ignoresCase()
        if let match = text.wholeMatch(of: currentWindow), !isCompound(text) {
            return QuickRoute(action: RoutedAction(kind: .uiTask, applicationName: environment.frontmostName(),
                                                  goal: String(match.1)), confidence: .high)
        }
        if let reminder = reminder(text, now: environment.now) { return reminder }
        // Several operations in one request are the planner's job.
        guard !isCompound(text) else { return nil }
        return createFolder(text) ?? rename(text, environment) ?? delete(text, environment)
            ?? moveOrCopy(text, environment) ?? open(text, environment)
    }

    // MARK: Normalisation

    private static let leadingFillers = ["hey hira", "hira", "please", "can you please", "can you", "could you please",
        "could you", "would you", "will you", "can u", "i want you to", "i'd like you to", "i would like you to",
        "go ahead and", "quickly", "just", "ok so", "ok", "okay", "alright", "now", "then", "also", "and", "so"]
    private static let trailingFillers = ["please", "for me", "thanks", "thank you", "right now", "now", "real quick", "quickly"]

    /// Strips politeness and filler so the verb comes first. Case is preserved for entity names.
    static func normalized(_ input: String) -> String {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".!?")))
        var changed = true
        while changed {
            changed = false
            for filler in leadingFillers {
                let lower = text.lowercased()
                guard lower.hasPrefix(filler) else { continue }
                let rest = text.dropFirst(filler.count)
                guard let next = rest.first, next == " " || next == "," else { continue }
                text = String(rest).trimmingCharacters(in: CharacterSet(charactersIn: " ,"))
                changed = true
            }
            for filler in trailingFillers {
                let lower = text.lowercased()
                guard lower.hasSuffix(" " + filler) || lower.hasSuffix("," + filler) else { continue }
                text = String(text.dropLast(filler.count)).trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?"))
                changed = true
            }
        }
        return text
    }

    private static func isCompound(_ text: String) -> Bool {
        let lower = " " + text.lowercased() + " "
        return [" and ", " then ", ";", " after that ", " afterwards ", " also "].contains(where: lower.contains)
    }

    private static func capture(_ pattern: String, in text: String) -> [String?]? {
        guard let expression = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1..<match.numberOfRanges).map { Range(match.range(at: $0), in: text).map { String(text[$0]) } }
    }

    // MARK: Entities

    private static let wellKnownFolders: [String: String] = [
        "desktop": "Desktop", "documents": "Documents", "downloads": "Downloads", "pictures": "Pictures",
        "movies": "Movies", "music": "Music", "home": "~", "home folder": "~"
    ]

    /// "the Projects folder" → "Projects"; "my desktop" → "Desktop".
    static func folderName(_ raw: String) -> String? {
        var value = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”‘’"))
        for prefix in ["the ", "my ", "our ", "a ", "an "] where value.lowercased().hasPrefix(prefix) {
            value.removeFirst(prefix.count)
        }
        for suffix in [" folder", " directory"] where value.lowercased().hasSuffix(suffix) { value.removeLast(suffix.count) }
        value = value.trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”‘’"))
        if let known = wellKnownFolders[value.lowercased()] { return known }
        return value.nonEmpty
    }

    private static func isFolderish(_ raw: String) -> Bool {
        let lower = raw.lowercased()
        return lower.contains("folder") || lower.contains("directory") || raw.contains("/")
            || wellKnownFolders[folderName(raw)?.lowercased() ?? ""] != nil
            || wellKnownFolders.values.contains(folderName(raw) ?? "")
    }

    /// A path or a file name with an extension: "report.pdf", "Desktop/notes.txt", "~/x", "/tmp/a".
    static func looksLikeFile(_ raw: String) -> Bool {
        let value = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”‘’"))
        guard !value.isEmpty, value.count <= 400 else { return false }
        if value.hasPrefix("/") || value.hasPrefix("~") || value.contains("/") { return true }
        return value.range(of: #"\.[A-Za-z0-9]{1,6}$"#, options: .regularExpression) != nil
    }

    static func cleanEntity(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”‘’"))
        for prefix in ["the ", "my "] where value.lowercased().hasPrefix(prefix) { value.removeFirst(prefix.count) }
        return value.trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”‘’"))
    }

    private static func applicationName(_ raw: String) -> String {
        var value = cleanEntity(raw)
        for suffix in [" app", " application", " window"] where value.lowercased().hasSuffix(suffix) { value.removeLast(suffix.count) }
        return value.trimmingCharacters(in: .whitespaces)
    }

    enum Referent: Equatable {
        case single(String)
        case group([String])
        case ambiguous([String])
        case none
    }

    private static let referentNouns = "one|ones|file|files|document|documents|doc|docs|pdf|pdfs|folder|folders|image|images|"
        + "picture|pictures|photo|photos|screenshot|screenshots|item|items|thing|things|note|notes"

    /// "it", "that file", "these PDFs", "them": resolved only from structured referents, never guessed.
    static func referent(_ raw: String, referents: ConversationReferents) -> Referent? {
        let phrase = raw.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”‘’"))
        let isPhrase = phrase.range(of: #"^(it|this|that|these|those|them|they|both|both of them|all of them)$"#,
                                    options: .regularExpression) != nil
            || phrase.range(of: "^(this|that|these|those|the|both)( (\(referentNouns)))$", options: .regularExpression) != nil
        guard isPhrase else { return nil }
        let words = phrase.split(separator: " ").map(String.init)
        let plural = ["these", "those", "them", "they", "both", "all"].contains(words[0])
            || (words.count > 1 && words.last!.hasSuffix("s") && words.last! != "this")
        let files = referents.lastFiles
        if files.isEmpty { return Referent.none }
        if plural { return .group(files) }
        return files.count == 1 ? .single(files[0]) : .ambiguous(files)
    }

    // MARK: Actions

    private static func open(_ text: String, _ environment: Environment) -> QuickRoute? {
        let parts = capture(#"^(?:open up|open|launch|start|run|bring up|fire up|pull up|switch to|go to|get)\s+(.+?)(?:\s+up)?$"#, in: text)
        guard let parts, let object = parts[0]?.nonEmpty else { return nil }
        if object.lowercased().hasPrefix("whatever "), !environment.referents.lastFiles.isEmpty {
            let hint = object.lowercased().replacingOccurrences(of: "whatever ", with: "")
                .replacingOccurrences(of: " i was using earlier", with: "")
            let matches = environment.referents.lastFiles.filter { path in
                let name = (path as NSString).lastPathComponent.lowercased()
                return hint.split(separator: " ").contains { token in name.contains(token) }
            }
            if matches.count == 1 { return QuickRoute(action: RoutedAction(kind: .openFile, path: matches[0]), confidence: .high) }
            if matches.count > 1 { return QuickRoute(action: RoutedAction(kind: .openFile), confidence: .low,
                question: "Which one should I open?", options: matches) }
        }
        if let match = referent(object, referents: environment.referents) {
            switch match {
            case .single(let path): return QuickRoute(action: RoutedAction(kind: .openFile, path: path), confidence: .high)
            case .group(let files), .ambiguous(let files):
                return QuickRoute(action: RoutedAction(kind: .openFile), confidence: .low,
                                  question: "Which one should I open?", options: files)
            case .none:
                guard let app = environment.referents.lastApplication else { return nil }
                return QuickRoute(action: RoutedAction(kind: .openApplication, applicationName: app), confidence: .high)
            }
        }
        let trimmed = cleanEntity(object)
        if trimmed.range(of: #"^(https?://|www\.)\S+$"#, options: [.regularExpression, .caseInsensitive]) != nil
            || trimmed.range(of: #"^[a-z0-9-]+(\.[a-z0-9-]+)*\.(com|org|net|io|dev|edu|gov|co|uk|ai|app|me)(/\S*)?$"#,
                             options: [.regularExpression, .caseInsensitive]) != nil {
            let url = trimmed.lowercased().hasPrefix("http") ? trimmed : "https://" + trimmed
            return QuickRoute(action: RoutedAction(kind: .openURL, url: url), confidence: .high)
        }
        let app = applicationName(object)
        if !app.isEmpty, environment.isApplication(app) {
            return QuickRoute(action: RoutedAction(kind: .openApplication, applicationName: app), confidence: .high)
        }
        if looksLikeFile(trimmed) {
            return QuickRoute(action: RoutedAction(kind: .openFile, path: trimmed), confidence: .high)
        }
        return nil
    }

    private static func moveOrCopy(_ text: String, _ environment: Environment) -> QuickRoute? {
        if let organise = SimpleActionBuilder.organiseAction(from: text) {
            return QuickRoute(action: organise, confidence: .high)
        }
        guard let (verb, object, rawDestination) = moveComponents(text) else { return nil }
        guard let destination = folderName(rawDestination), !["clipboard", "the clipboard"].contains(destination.lowercased()) else {
            return nil
        }
        // Loose verbs ("send this to Sam") only mean a file move when the target is clearly a folder.
        if ["send", "drop", "file", "transfer", "shift"].contains(verb), !isFolderish(rawDestination) { return nil }
        let kind: RoutedAction.Kind = ["copy", "duplicate"].contains(verb) ? .copy : .move
        var action = RoutedAction(kind: kind, destination: destination)
        if let match = referent(object, referents: environment.referents) {
            switch match {
            case .single(let path): action.paths = [path]
            case .group(let files): action.paths = files
            case .ambiguous(let files):
                return QuickRoute(action: action, confidence: .low,
                                  question: kind == .move ? "Which one should I move?" : "Which one should I copy?", options: files)
            case .none: return nil
            }
            return QuickRoute(action: action, confidence: .high)
        }
        let source = cleanEntity(object)
        guard looksLikeFile(source) else { return nil }
        action.path = source
        return QuickRoute(action: action, confidence: .high)
    }

    private static let moveVerbs = "move|put|stick|place|drop|send|shift|transfer|file|chuck|shove|toss|stash|pop|slide|throw|copy|duplicate"

    /// "put X in Y" → ("put", "X", "Y"), for any move/copy verb, whatever X is.
    static func moveComponents(_ text: String) -> (verb: String, object: String, destination: String)? {
        guard let parts = capture("^(\(moveVerbs))\\s+(.+?)\\s+(?:over\\s+|across\\s+|back\\s+)?(?:into|in|to|onto|inside|under)\\s+(.+)$", in: text),
              let verb = parts[0]?.lowercased(), let object = parts[1]?.nonEmpty, let destination = parts[2]?.nonEmpty else { return nil }
        return (verb, object, destination)
    }

    /// "open my OOP notes" → "OOP notes".
    static func openObject(_ text: String) -> String? {
        guard let parts = capture(#"^(?:open up|open|show me|pull up|bring up)\s+(.+)$"#, in: text), let object = parts[0] else { return nil }
        return cleanEntity(object).nonEmpty
    }

    /// The one file name written in the input, e.g. "report.pdf" in "chuck report.pdf into Archive".
    static func fileToken(in text: String) -> String? {
        guard let expression = try? NSRegularExpression(pattern: #"(?<![\w.])[~/\w.\-]*[\w\-]\.[A-Za-z0-9]{1,6}(?![\w.])"#) else { return nil }
        var tokens: [String] = []
        for match in expression.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text) else { continue }
            let token = String(text[range])
            // Version-like numbers ("2.5") are not file names.
            if token.range(of: #"^\d+(\.\d+)+$"#, options: .regularExpression) == nil { tokens.append(token) }
        }
        return tokens.count == 1 ? tokens[0] : nil
    }

    /// Referent phrases ("this", "those files") the builder resolves from structured referents.
    static func isReferentPhrase(_ raw: String) -> Bool {
        referent(raw, referents: ConversationReferents(lastFiles: ["x"])) != nil
    }

    private static func rename(_ text: String, _ environment: Environment) -> QuickRoute? {
        let parts = capture(#"^rename\s+(.+?)\s+(?:to|as)\s+(.+)$"#, in: text)
            ?? capture(#"^(?:call|name)\s+(it|this|that|this file|that file|this folder|that folder)\s+(.+)$"#, in: text)
        guard let parts, let object = parts[0]?.nonEmpty,
              let newName = parts[1].map({ $0.trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”‘’")) })?.nonEmpty,
              !newName.contains("/") else { return nil }
        var action = RoutedAction(kind: .rename, newName: newName)
        if let match = referent(object, referents: environment.referents) {
            switch match {
            case .single(let path): action.path = path
            case .group(let files), .ambiguous(let files):
                return QuickRoute(action: action, confidence: .low, question: "Which one should I rename?", options: files)
            case .none: return nil
            }
            return QuickRoute(action: action, confidence: .high)
        }
        let source = cleanEntity(object)
        guard looksLikeFile(source) else { return nil }
        action.path = source
        return QuickRoute(action: action, confidence: .high)
    }

    private static func delete(_ text: String, _ environment: Environment) -> QuickRoute? {
        guard let parts = capture(#"^(?:delete|trash|remove|bin|get rid of|throw away|throw out)\s+(.+)$"#, in: text),
              let object = parts[0]?.nonEmpty else { return nil }
        var action = RoutedAction(kind: .delete)
        if let match = referent(object, referents: environment.referents) {
            switch match {
            case .single(let path): action.path = path
            case .ambiguous(let files):
                return QuickRoute(action: action, confidence: .low, question: "Which one should I delete?", options: files)
            case .group, .none: return nil
            }
            return QuickRoute(action: action, confidence: .high)
        }
        let source = cleanEntity(object)
        guard looksLikeFile(source) else { return nil }
        action.path = source
        return QuickRoute(action: action, confidence: .high)
    }

    private static func createFolder(_ text: String) -> QuickRoute? {
        func route(name: String?, parent: String?) -> QuickRoute? {
            let cleaned = name.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”‘’")) }?.nonEmpty
            guard let cleaned else {
                return QuickRoute(action: RoutedAction(kind: .createFolder), confidence: .high)
            }
            let folder = parent.flatMap(folderName)
            let path = folder.map { $0 == "~" ? cleaned : "\($0)/\(cleaned)" } ?? cleaned
            return QuickRoute(action: RoutedAction(kind: .createFolder, path: path), confidence: .high)
        }
        let prefix = #"^(?:make|create|add|new|set up|setup)\s+(?:me\s+)?(?:an?\s+)?(?:new\s+)?(?:folder|directory)"#
        let inParent = #"\s+(?:on|in|inside|under|at)\s+"#
        if let parts = capture(prefix + inParent + #"(.+?)\s+(?:called|named|titled)\s+(.+)$"#, in: text) {
            return route(name: parts[1], parent: parts[0])
        }
        if let parts = capture(prefix + inParent + #"(.+)$"#, in: text),
           var unnamed = route(name: "untitled folder", parent: parts[0]) {
            unnamed.action.usesDefaultFolderName = true
            return unnamed
        }
        let location = "(?:" + inParent + "(.+))?$"
        if let parts = capture(prefix + #"(?:\s+(?:called|named|titled))?\s+(.+?)"# + location, in: text) {
            return route(name: parts[0], parent: parts[1])
        }
        if capture(prefix + "$", in: text) != nil {
            return route(name: nil, parent: nil)
        }
        if let parts = capture(#"^(?:make|create)\s+(?:me\s+)?(?:a\s+|an\s+)?(?:new\s+)?(.+?)\s+(?:folder|directory)"# + location, in: text),
           let name = parts[0],
           // "make this file into a folder", "create it in the folder" are not folder names.
           name.range(of: #"(^(this|that|these|those|it|them)\b)|\s(to|into|in|from|with)\s"#,
                      options: [.regularExpression, .caseInsensitive]) == nil {
            return route(name: name, parent: parts[1])
        }
        // "create Coursework on my Desktop": a bare name placed in a clearly named folder.
        if let parts = capture(#"^create\s+(.+?)\s+(?:on|in|inside)\s+(.+)$"#, in: text), let name = parts[0], let parent = parts[1],
           isFolderish(parent), !looksLikeFile(name),
           name.range(of: #"^(a|an|the|some|new)\s"#, options: [.regularExpression, .caseInsensitive]) == nil {
            return route(name: name, parent: parent)
        }
        return nil
    }

    private static func reminder(_ text: String, now: Date) -> QuickRoute? {
        guard let parts = capture(#"^(?:remind me|set (?:a |me a )?reminder|make (?:a |me a )?reminder|create (?:a )?reminder|add (?:a )?reminder|new reminder)\b\s*(.*)$"#, in: text) else {
            return nil
        }
        var rest = parts[0] ?? ""
        // "remind me what a mutex is" is a question, not a reminder.
        if rest.range(of: #"^(what|how|why|who|where|which|when (?:is|was|did|does))\b"#,
                      options: [.regularExpression, .caseInsensitive]) != nil { return nil }
        var due: Date?
        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue),
           let match = detector.firstMatch(in: rest, range: NSRange(rest.startIndex..., in: rest)),
           let range = Range(match.range, in: rest), let date = match.date {
            due = date
            rest.removeSubrange(range)
        } else if let time = capture(#"\b(?:at|by)\s+(\d{1,2})(?::(\d{2}))?\s*(am|pm)?\b"#, in: rest), let hourText = time[0],
                  var hour = Int(hourText), hour <= 23 {
            let minute = time[1].flatMap(Int.init) ?? 0
            let meridiem = time[2]?.lowercased()
            if meridiem == "pm", hour < 12 { hour += 12 }
            if meridiem == "am", hour == 12 { hour = 0 }
            if meridiem == nil, (1...7).contains(hour) { hour += 12 }   // "at 4" means the afternoon
            var date = Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: now) ?? now
            if date <= now { date = Calendar.current.date(byAdding: .day, value: 1, to: date) ?? date }
            due = date
            rest = rest.replacingOccurrences(of: #"\b(?:at|by)\s+\d{1,2}(?::\d{2})?\s*(?:am|pm)?\b"#, with: " ",
                                             options: [.regularExpression, .caseInsensitive])
        } else if let delay = capture(#"\bin\s+(\d{1,3})\s+(minutes?|mins?|hours?|hrs?)\b"#, in: rest),
                  let amount = delay[0].flatMap(Int.init), let unit = delay[1]?.lowercased() {
            due = now.addingTimeInterval(TimeInterval(amount) * (unit.hasPrefix("h") ? 3_600 : 60))
            rest = rest.replacingOccurrences(of: #"\bin\s+\d{1,3}\s+(?:minutes?|mins?|hours?|hrs?)\b"#, with: " ",
                                             options: [.regularExpression, .caseInsensitive])
        }
        var title = rest.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " ,.:"))
        var changed = true
        while changed {
            changed = false
            for prefix in ["to ", "that ", "about ", "for ", "of ", "on ", "at "] where title.lowercased().hasPrefix(prefix) {
                title.removeFirst(prefix.count); changed = true
            }
            for suffix in [" for", " at", " on", " by", " to"] where title.lowercased().hasSuffix(suffix) {
                title.removeLast(suffix.count); changed = true
            }
            if ["to", "for", "that", "about", "at", "on"].contains(title.lowercased()) { title = ""; changed = false }
            title = title.trimmingCharacters(in: CharacterSet(charactersIn: " ,.:"))
        }
        var action = RoutedAction(kind: .createReminder)
        action.title = title.nonEmpty
        action.dueISO8601 = due.map { ISO8601DateFormatter().string(from: $0) }
        return QuickRoute(action: action, confidence: .high)
    }
}

/// Inputs that are unmistakably conversation (questions, explanations, follow-ups, code examples) and
/// never touch the user's files, apps, or personal data. They skip classification and get one plain
/// streamed answer. Anything else, including anything mentioning the user's things, goes to the router.
enum ConversationDetector {
    private static let starters = #"^(what|what's|whats|what is|what are|why|how|who|whom|whose|when|where|which|is|are|was|were|does|do|did|can|could|should|would|will|explain|define|describe|compare|tell me|give me an example|give me a|give me some|show me an example|show me some code|show me how|write (a|an|some|me a|me an|me some) ([a-z+#]+ )?(function|program|script|snippet|example|class|method|query|regex|haiku|poem|sentence)|example|summari[sz]e (that|it)|elaborate|go on|continue|more|why not|simplify|in simpler terms|make (that|it) (simpler|shorter|clearer|longer|more detailed|easier)|and (what|why|how)|ok but|but why)\b"#

    /// Words that point at the user's own data or at something Hira could do on the Mac (whole words).
    private static let routerWords = #"\b(my|mine|this (file|pdf|document|folder|one)|that (file|pdf|document|folder)|these|those|them|calendar|reminders?|remind|meetings?|events?|schedule|folders?|desktop|downloads?|documents?|screenshots?|photos?|pictures?|e-?mails?|mail|messages?|open|launch|start|move|copy|delete|rename|trash|undo|settings?|hira|files?|apps?|applications?|windows?|screen|click|type|send|today|tomorrow|running)\b"#

    static func isObviouslyConversational(_ input: String) -> Bool {
        let text = QuickIntentDetector.normalized(input).lowercased()
        guard !text.isEmpty, text.count <= 400, QuickIntentDetector.fileToken(in: text) == nil else { return false }
        guard text.range(of: starters, options: .regularExpression) != nil else { return false }
        return text.range(of: routerWords, options: .regularExpression) == nil
    }
}
