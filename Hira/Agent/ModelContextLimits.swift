import Foundation

enum ModelContextLimits {
    static let promptCharacters = 4_000
    static let fileResults = 100
    static let fileScanEntries = 10_000
    static let calendarResults = 50
    static let reminderResults = 50
    static let photoSimilarityCandidates = 500
    static let eventKitWindowDays = 366
    static let titleCharacters = 300
    static let notesCharacters = 1_000
    static let modelFieldCharacters = 400
    static let filePathCharacters = 512
    static let toolResultCharacters = 24_000
    // Foundation Models structured generation has a smaller effective budget than plain text.
    // Keep the AX slice compact enough to leave room for the typed decision schema and instructions.
    static let uiObservationCharacters = 2_400

    static func boundedText(_ value: String, limit: Int) -> String {
        String(value.prefix(max(0, limit)))
    }
}
