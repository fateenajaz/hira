import Foundation

/// How an interaction ended, as far as the command surface is concerned.
enum CompletionOutcome: Equatable, Sendable {
    /// An action or task finished successfully (including a successful Undo).
    case completed
    /// The user stopped it, or it was cancelled before running.
    case cancelled
    case failed
    /// Approval, a choice, or typed input is needed.
    case awaitingUser
    /// An answer to read: conversation, search results, a document summary.
    case conversation
}

/// What the command surface does once an interaction has ended.
enum CompletionPresentation: Equatable, Sendable {
    case stayOpen
    /// Back to the capsule, keeping a concise "✓ Moved 3 files · Undo" state in it.
    case collapse
    /// Dismiss the panel; Hira stays resident in the menu bar.
    case hide
}

/// Settings → General → After Completing a Task. Only action/task completion is affected: answers
/// stay readable, failures stay visible, and nothing ever hides while the user's input is needed.
enum CompletionPolicy {
    /// Long enough to read the ✓ line, short enough to feel like the panel got out of the way.
    static let transitionDelay: Duration = .milliseconds(1_600)

    static func presentation(for outcome: CompletionOutcome, behaviour: CompletionBehaviour) -> CompletionPresentation {
        switch outcome {
        case .awaitingUser, .conversation, .failed:
            return .stayOpen
        case .cancelled:
            // The user just pressed Stop in the panel; stay out of the way but never vanish on them.
            return behaviour == .stayOpen ? .stayOpen : .collapse
        case .completed:
            switch behaviour {
            case .stayOpen: return .stayOpen
            case .collapse: return .collapse
            case .hide: return .hide
            }
        }
    }
}

/// The concise state kept in the capsule after Collapse.
struct CollapsedResult: Equatable {
    let text: String
    /// The change this result can undo, if any.
    let undoTransactionID: UUID?
}
