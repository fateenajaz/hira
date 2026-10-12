import Foundation
import Observation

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

    private(set) var turns: [ConversationTurn] = []
    private(set) var referents = ConversationReferents()
    private(set) var storedHistory: [ConversationTurn] = []
    private let store: RuntimeStore?
    private let settings: HiraSettings?

    init(store: RuntimeStore? = nil, settings: HiraSettings? = nil) {
        self.store = store
        self.settings = settings
        storedHistory = ((try? store?.load(ConversationTurn.self, category: "conversation-history")) ?? [])
            .sorted { $0.date > $1.date }
    }

    func recordUser(_ text: String) { append(ConversationTurn(role: .user, text: text)) }
    func recordAssistant(_ text: String) { append(ConversationTurn(role: .assistant, text: text)) }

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

    func reset() {
        turns.removeAll()
        referents = ConversationReferents()
    }

    func clearStoredHistory() {
        for turn in storedHistory { try? store?.remove(key: "conversation-\(turn.id)") }
        storedHistory.removeAll()
    }

    /// Compact, bounded context for the router prompt. Empty when the user turned context off.
    func promptContext() -> String {
        guard settings?.conversationContextEnabled ?? true else { return "" }
        var lines: [String] = []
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
