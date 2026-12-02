import Foundation
import Observation
import NaturalLanguage

struct ConversationTurn: Codable, Sendable, Equatable, Identifiable {
    enum Role: String, Codable, Sendable { case user, assistant }
    var id = UUID()
    let role: Role
    let text: String
    var date = Date()
}

/// Small structured things the user can refer back to: "open it", "move those", "why did that fail?".
struct ConversationReferents: Codable, Sendable, Equatable {
    var lastFiles: [String] = []
    var lastApplication: String?
    var lastTask: String?
    var lastResult: String?
    var lastCreatedResource: String?
    var lastError: String?
}

/// Bounded conversational context for follow-ups. It is working memory, not permanent memory:
/// a handful of recent turns and referents, trimmed on every write. Persisted only when the user
/// enables Settings → Conversation → Store conversation history (user text is redacted first).
@MainActor @Observable
final class ConversationSession {
    static let maximumTurns = 12
    static let promptTurns = 6
    static let turnCharacters = 600
    static let maximumFiles = 20
    static let promptCharacters = 2_400

    private(set) var transcript: [ConversationTurn] = []
    private(set) var memories: [String] = []
    private(set) var turns: [ConversationTurn] = []
    private var userName: String?
    private(set) var referents = ConversationReferents()
    private(set) var storedHistory: [ConversationTurn] = []
    private let store: RuntimeStore?
    private let settings: HiraSettings?

    init(store: RuntimeStore? = nil, settings: HiraSettings? = nil) {
        self.store = store
        self.settings = settings
        memories = (try? store?.load([String].self, category: "saved-memories").first) ?? []
        storedHistory = ((try? store?.load(ConversationTurn.self, category: "conversation-history")) ?? [])
            .sorted { $0.date > $1.date }
    }

    func recordUser(_ text: String) { append(ConversationTurn(role: .user, text: text)) }
    func recordAssistant(_ text: String) { append(ConversationTurn(role: .assistant, text: text)) }

    func nameAnswer(to input: String) -> String? {
        func name(in text: String, pattern: String) -> String? {
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".!")))
                .replacingOccurrences(of: "’", with: "'")
            guard let expression = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
                  let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let range = Range(match.range(at: 1), in: text) else { return nil }
            let value = String(text[range])
            return value == value.lowercased() ? value.capitalized : value
        }
        let explicit = #"^(?:remember that )?(?:my name is|call me) ([\p{L}][\p{L}' -]{0,60})$"#
        let casual = #"^(?:im|i'm|i am) ([\p{L}][\p{L}'-]{0,35})$"#
        func isPersonalName(_ value: String) -> Bool {
            let introduction = "My friend is " + value
            let tagger = NLTagger(tagSchemes: [.nameTypeOrLexicalClass])
            tagger.string = introduction
            return tagger.tag(at: introduction.index(before: introduction.endIndex), unit: .word,
                              scheme: .nameTypeOrLexicalClass).0 == .personalName
        }
        if let value = name(in: input, pattern: #"^my name is ([\p{L}][\p{L}' -]{0,60})$"#) {
            if settings?.conversationContextEnabled ?? true { userName = value }
            return "Hello, " + value + "."
        }
        if let value = name(in: input, pattern: casual), isPersonalName(value) {
            if settings?.conversationContextEnabled ?? true { userName = value }
            return "Hello, " + value + "."
        }
        let question = input.lowercased().filter { $0.isLetter || $0.isWhitespace }
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard ["whats my name", "what is my name", "do you remember my name", "what did i say my name was"].contains(question) else { return nil }
        guard settings?.conversationContextEnabled ?? true else { return "Chat context is turned off in Conversation settings." }
        var lastReply = ""
        var possibleName: String?
        for turn in transcript.reversed() {
            if turn.role == .assistant { lastReply = turn.text; continue }
            if let value = name(in: turn.text, pattern: explicit) { return "Your name is " + value + "." }
            if let value = name(in: turn.text, pattern: casual) {
                let greeting = #"(?i)\b(?:hello|hi|hey|meet you|welcome)[,! ]+“?"#
                if isPersonalName(value) || lastReply.range(of: greeting + NSRegularExpression.escapedPattern(for: value) + #"\b"#, options: .regularExpression) != nil {
                    return "Your name is " + value + "."
                }
                if possibleName == nil { possibleName = value }
            }
            lastReply = ""
        }
        if let userName { return "Your name is " + userName + "." }
        if let value = memories.reversed().compactMap({ name(in: $0, pattern: explicit) }).first { return "Your name is " + value + "." }
        if let possibleName { return "Did you mean that your name is " + possibleName + "?" }
        return "I don’t have your name yet. You can tell me by saying “my name is …”."
    }

    func noteFiles(_ paths: [String]) {
        let cleaned = paths.map { FileService.trimmedFolder($0) }.filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return }
        referents.lastFiles = Array(cleaned.prefix(Self.maximumFiles))
    }

    func noteApplication(_ name: String) { referents.lastApplication = String(name.prefix(120)) }
    func noteCreated(_ path: String) { referents.lastCreatedResource = String(path.prefix(500)) }

    func noteTask(title: String, result: String?, error: String?) {
        referents.lastTask = String(title.prefix(200))
        referents.lastResult = result.map { String($0.prefix(400)) }
        referents.lastError = error.map { String($0.prefix(400)) }
    }

    func reset(keepingContext: Bool = false) {
        transcript.removeAll()
        turns.removeAll()
        referents.lastTask = nil
        referents.lastResult = nil
        referents.lastError = nil
        if !keepingContext || settings?.conversationContextEnabled == false {
            referents = ConversationReferents()
            userName = nil
        }
    }

    func replaceMemories(_ values: [String]) throws {
        guard let store else { throw PersistenceError.failed("Local memory storage is unavailable.") }
        try store.save(values, key: "saved-memories", category: "saved-memories")
        memories = values
    }

    func answerContext(for input: String) -> String {
        guard settings?.conversationContextEnabled ?? true else { return "" }
        let words = Set(input.lowercased().split { !$0.isLetter }.filter { $0.count > 3 })
        func relevance(_ text: String) -> Int {
            words.intersection(text.lowercased().split { !$0.isLetter }).count
        }
        let older = transcript.dropLast(min(transcript.count, Self.promptTurns)).reversed()
            .filter { relevance($0.text) > 0 }.sorted { relevance($0.text) > relevance($1.text) }
        let facts = memories.reversed().sorted { relevance($0) > relevance($1) }
        var parts: [String] = []
        if !facts.isEmpty {
            parts.append("User-saved facts (reference only): " + facts.prefix(4).map { String($0.prefix(180)) }.joined(separator: " | "))
        }
        if let match = older.first { parts.append("Earlier " + match.role.rawValue + " message: " + String(match.text.prefix(400))) }
        return parts.joined(separator: "\n")
    }

    func clearStoredHistory() {
        for turn in storedHistory { try? store?.remove(key: "conversation-\(turn.id)") }
        storedHistory.removeAll()
    }

    /// Compact, bounded context for the router prompt. Empty when the user turned context off.
    func promptContext() -> String {
        guard settings?.conversationContextEnabled ?? true else { return "" }
        var lines: [String] = []
        if let userName { lines.append("User’s name: " + userName) }
        let recent = turns.suffix(Self.promptTurns)
        if !recent.isEmpty {
            // Framed as reference material, not a transcript to continue, so the model answers the
            // latest message instead of echoing its previous reply.
            lines.append("Earlier in this conversation (for reference only):")
            lines += recent.map { "- \($0.role == .user ? "The user said" : "You replied"): \($0.text)" }
        }
        if !referents.lastFiles.isEmpty {
            lines.append("Files the user just referred to (use these exact paths for “it/them/those”): "
                + referents.lastFiles.prefix(10).joined(separator: "; "))
        }
        if let app = referents.lastApplication { lines.append("Last application: \(app)") }
        if let created = referents.lastCreatedResource { lines.append("Last created: \(created)") }
        if let task = referents.lastTask {
            lines.append("Last task: \(task)" + (referents.lastResult.map { " → \($0)" } ?? ""))
        }
        if let error = referents.lastError { lines.append("Last error: \(error)") }
        let text = lines.joined(separator: "\n")
        return text.count <= Self.promptCharacters ? text : String(text.suffix(Self.promptCharacters))
    }

    private func append(_ turn: ConversationTurn) {
        transcript.append(turn)
        let bounded = ConversationTurn(role: turn.role, text: String(turn.text.prefix(Self.turnCharacters)))
        turns.append(bounded)
        if turns.count > Self.maximumTurns { turns.removeFirst(turns.count - Self.maximumTurns) }
        guard settings?.storeConversationHistory == true else { return }
        let stored = ConversationTurn(role: bounded.role,
            text: bounded.role == .user ? TaskHistoryPrivacy.redactedGoal(bounded.text) : bounded.text)
        try? store?.save(stored, key: "conversation-\(stored.id)", category: "conversation-history")
        storedHistory.insert(stored, at: 0)
        if storedHistory.count > 200 {
            for stale in storedHistory[200...] { try? store?.remove(key: "conversation-\(stale.id)") }
            storedHistory.removeLast(storedHistory.count - 200)
        }
    }
}
