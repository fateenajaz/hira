import AppKit
import Foundation
import Observation
import ServiceManagement

enum FilesystemAccessMode: String, Codable, CaseIterable, Sendable {
    case universal
    case restricted
}

/// What the command surface does after an action or task completes (answers are never hidden).
enum CompletionBehaviour: String, Codable, CaseIterable, Sendable {
    case stayOpen
    case collapse
    case hide

    var title: String {
        switch self { case .stayOpen: "Stay Open"; case .collapse: "Collapse"; case .hide: "Hide" }
    }

    var summary: String {
        switch self {
        case .stayOpen: "The result stays until you dismiss it, press Escape, or ask something else."
        case .collapse: "After a moment, Hira shrinks back to the search bar with a short ✓ summary and Undo."
        case .hide: "After a moment, the panel hides. Hira stays in the menu bar. Answers and questions never hide."
        }
    }
}

/// How much confirmation Hira asks for before acting.
enum ApprovalMode: String, Codable, CaseIterable, Sendable {
    /// Review every task plan; confirm high-risk steps.
    case ask
    /// Run safe and reversible actions immediately; confirm destructive and external effects.
    case smart
    /// Run ordinary tasks without Hira confirmations; external effects follow the separate setting.
    case auto

    var title: String {
        switch self { case .ask: "Ask"; case .smart: "Smart"; case .auto: "Auto" }
    }

    var summary: String {
        switch self {
        case .ask: "Review each task before it runs. High-risk steps always ask."
        case .smart: "Safe and reversible actions run right away. Deleting, sending, submitting, buying, or installing asks first."
        case .auto: "Tasks run without Hira confirmations. macOS security prompts, passwords, and credentials are never automated."
        }
    }
}

/// What to do when a move, copy, or rename destination already exists.
enum CollisionPolicy: String, Codable, CaseIterable, Sendable {
    case keepBoth, replace, skip, ask

    var title: String {
        switch self { case .keepBoth: "Keep both"; case .replace: "Replace"; case .skip: "Skip"; case .ask: "Ask" }
    }
}

enum UndoRecoveryRetention: Int, Codable, CaseIterable, Sendable {
    case sevenDays = 7
    case thirtyDays = 30
    case ninetyDays = 90

    var title: String { "\(rawValue) days" }
}

enum HiraAppearance: String, Codable, CaseIterable, Sendable {
    case system
    case light
    case dark
}

struct GlobalShortcut: Codable, Equatable, Sendable {
    enum Modifier: String, Codable, CaseIterable, Sendable {
        case option, control, commandShift

        var displayName: String {
            switch self {
            case .option: "Option + Space"
            case .control: "Control + Space"
            case .commandShift: "Command + Shift + Space"
            }
        }
    }

    var modifier: Modifier
    static let defaultValue = GlobalShortcut(modifier: .option)
}

/// The only owner of persisted preference keys. Views and runtimes consume typed properties.
@MainActor @Observable
final class HiraSettings {
    static let shared = HiraSettings()

    private enum Key {
        static let filesystemAccessMode = "settings.filesystemAccessMode"
        static let globalShortcut = "settings.globalShortcut"
        static let launchAtLogin = "settings.launchAtLogin"
        static let showInDock = "settings.showInDock"
        static let showInMenuBar = "settings.showInMenuBar"
        static let completionBehaviour = "settings.completionBehaviour"
        static let historyEnabled = "settings.historyEnabled"
        static let actionSummariesEnabled = "settings.actionSummariesEnabled"
        static let semanticControlEnabled = "settings.semanticControlEnabled"
        static let visualFallbackEnabled = "settings.visualFallbackEnabled"
        static let panelTransparency = "settings.panelTransparency"
        static let appearance = "settings.appearance"
        static let detailedProgress = "settings.detailedProgress"
        static let maximumTaskSteps = "settings.maximumTaskSteps"
        static let approvalMode = "settings.approvalMode"
        static let autoIrreversibleActions = "settings.autoIrreversibleActions"
        static let collisionPolicy = "settings.collisionPolicy"
        static let storeConversationHistory = "settings.storeConversationHistory"
        static let conversationContextEnabled = "settings.conversationContextEnabled"
        static let undoRecoveryRetention = "settings.undoRecoveryRetention"
    }

    var chatProvider: ChatProvider { didSet { save(chatProvider.rawValue, "settings.chatProvider") } }
    var localModel: LocalChatModel { didSet { save(localModel.rawValue, "settings.localModel") } }
    private let defaults: UserDefaults

    var filesystemAccessMode: FilesystemAccessMode { didSet { save(filesystemAccessMode.rawValue, Key.filesystemAccessMode) } }
    var globalShortcut: GlobalShortcut { didSet {
        save(globalShortcut.modifier.rawValue, Key.globalShortcut)
        GlobalShortcutManager.shared.register(globalShortcut)
    } }
    var launchAtLogin: Bool { didSet {
        save(launchAtLogin, Key.launchAtLogin)
        updateLaunchAtLogin()
    } }
    var showInDock: Bool { didSet {
        save(showInDock, Key.showInDock)
        NotificationCenter.default.post(name: .hiraPresenceChanged, object: nil)
    } }
    var showInMenuBar: Bool { didSet {
        save(showInMenuBar, Key.showInMenuBar)
        NotificationCenter.default.post(name: .hiraPresenceChanged, object: nil)
    } }
    var approvalMode: ApprovalMode { didSet { save(approvalMode.rawValue, Key.approvalMode) } }
    /// Only meaningful in Auto: perform policy-permitted irreversible/external effects without pausing.
    var autoIrreversibleActions: Bool { didSet { save(autoIrreversibleActions, Key.autoIrreversibleActions) } }
    var collisionPolicy: CollisionPolicy { didSet { save(collisionPolicy.rawValue, Key.collisionPolicy) } }
    var storeConversationHistory: Bool { didSet { save(storeConversationHistory, Key.storeConversationHistory) } }
    /// Remember recent turns and referenced files so follow-ups like "open it" work.
    var conversationContextEnabled: Bool { didSet { save(conversationContextEnabled, Key.conversationContextEnabled) } }
    var undoRecoveryRetention: UndoRecoveryRetention { didSet { save(undoRecoveryRetention.rawValue, Key.undoRecoveryRetention) } }
    var completionBehaviour: CompletionBehaviour { didSet { save(completionBehaviour.rawValue, Key.completionBehaviour) } }
    var historyEnabled: Bool { didSet { save(historyEnabled, Key.historyEnabled) } }
    var actionSummariesEnabled: Bool { didSet { save(actionSummariesEnabled, Key.actionSummariesEnabled) } }
    var semanticControlEnabled: Bool { didSet { save(semanticControlEnabled, Key.semanticControlEnabled) } }
    var visualFallbackEnabled: Bool { didSet { save(visualFallbackEnabled, Key.visualFallbackEnabled) } }
    var panelTransparency: Double { didSet { save(panelTransparency, Key.panelTransparency) } }
    var appearance: HiraAppearance { didSet {
        save(appearance.rawValue, Key.appearance)
        NotificationCenter.default.post(name: .hiraPresenceChanged, object: nil)
    } }
    var detailedProgress: Bool { didSet { save(detailedProgress, Key.detailedProgress) } }
    var maximumTaskSteps: Int { didSet {
        // Re-assign only when out of range: an unconditional self-assignment in didSet recurses
        // forever under @Observable (it crashed Hira whenever the Settings stepper changed).
        let clamped = min(max(maximumTaskSteps, 1), 25)
        guard clamped == maximumTaskSteps else { maximumTaskSteps = clamped; return }
        save(maximumTaskSteps, Key.maximumTaskSteps)
    } }

    private var isLoading = true

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let provider = defaults.string(forKey: "settings.chatProvider")
        chatProvider = provider == "Local model (Ollama)" ? .local : provider.flatMap(ChatProvider.init(rawValue:)) ?? .apple
        localModel = defaults.string(forKey: "settings.localModel").flatMap(LocalChatModel.init(rawValue:))
            .flatMap { LocalChatModel.choices().contains($0) ? $0 : nil } ?? .recommended
        filesystemAccessMode = defaults.string(forKey: Key.filesystemAccessMode).flatMap(FilesystemAccessMode.init) ?? .universal
        let shortcutModifier = defaults.string(forKey: Key.globalShortcut).flatMap(GlobalShortcut.Modifier.init) ?? .option
        globalShortcut = GlobalShortcut(modifier: shortcutModifier)
        launchAtLogin = defaults.object(forKey: Key.launchAtLogin) as? Bool ?? false
        // v1.3 is menu-bar first: no Dock icon and a status item unless the user already chose otherwise.
        showInDock = defaults.object(forKey: Key.showInDock) as? Bool ?? false
        showInMenuBar = defaults.object(forKey: Key.showInMenuBar) as? Bool ?? true
        approvalMode = defaults.string(forKey: Key.approvalMode).flatMap(ApprovalMode.init) ?? .smart
        autoIrreversibleActions = defaults.object(forKey: Key.autoIrreversibleActions) as? Bool ?? false
        collisionPolicy = defaults.string(forKey: Key.collisionPolicy).flatMap(CollisionPolicy.init) ?? .keepBoth
        storeConversationHistory = defaults.object(forKey: Key.storeConversationHistory) as? Bool ?? false
        conversationContextEnabled = defaults.object(forKey: Key.conversationContextEnabled) as? Bool ?? true
        undoRecoveryRetention = (defaults.object(forKey: Key.undoRecoveryRetention) as? Int)
            .flatMap(UndoRecoveryRetention.init(rawValue:)) ?? .thirtyDays
        // v1.3.1: Collapse is the recommended default (the setting had no effect before, so no stored
        // choice can have been relied on; an explicit stored value is still respected).
        completionBehaviour = defaults.string(forKey: Key.completionBehaviour).flatMap(CompletionBehaviour.init) ?? .collapse
        historyEnabled = defaults.object(forKey: Key.historyEnabled) as? Bool ?? true
        actionSummariesEnabled = defaults.object(forKey: Key.actionSummariesEnabled) as? Bool ?? true
        semanticControlEnabled = defaults.object(forKey: Key.semanticControlEnabled) as? Bool ?? true
        visualFallbackEnabled = defaults.object(forKey: Key.visualFallbackEnabled) as? Bool ?? true
        panelTransparency = min(0.85, max(0, defaults.object(forKey: Key.panelTransparency) as? Double ?? 0.45))
        appearance = defaults.string(forKey: Key.appearance).flatMap(HiraAppearance.init) ?? .system
        detailedProgress = defaults.object(forKey: Key.detailedProgress) as? Bool ?? false
        maximumTaskSteps = defaults.object(forKey: Key.maximumTaskSteps) as? Int ?? 12
        isLoading = false
    }

    var launchAtLoginStatus: String {
        switch SMAppService.mainApp.status {
        case .enabled: "Ready"
        case .requiresApproval: "Requires approval in Login Items"
        case .notFound: "Unavailable for this build"
        case .notRegistered: "Off"
        @unknown default: "Unknown"
        }
    }

    private func save(_ value: Any, _ key: String) {
        guard !isLoading else { return }
        defaults.set(value, forKey: key)
    }

    private func updateLaunchAtLogin() {
        guard !isLoading else { return }
        do {
            if launchAtLogin { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } catch {
            // The status is surfaced in Settings; never repeatedly prompt or silently escalate.
        }
    }
}
