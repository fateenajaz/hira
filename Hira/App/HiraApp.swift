import AppKit
import os
import SwiftUI

private let acceptanceLog = Logger(subsystem: "com.fateen.Hira", category: "acceptance")

/// Process-wide graph shared by the AppKit menu-bar architecture and SwiftUI content, so there is
/// exactly one controller, one command window, one status item, and one of each Hira window.
@MainActor
final class HiraAppModel {
    static let shared = HiraAppModel()
    let settings: HiraSettings
    let controller: AgentController
    let presentation: ApplicationPresentationController
    private(set) lazy var commandWindow: CommandWindowController = CommandWindowController(controller: controller, settings: settings,
        statusButton: { [weak self] in self?.statusItem.statusItem?.button },
        visibilityChanged: { [weak self] in self?.presentation.commandPanelVisibilityChanged($0) })
    private(set) lazy var statusItem: StatusItemController = StatusItemController(settings: settings,
        onToggle: { [weak self] in self?.commandWindow.toggleVisibility() },
        onHistory: { [weak self] in self?.showHistory() },
        onSettings: { [weak self] in self?.showSettings() })
    private(set) lazy var historyWindow = AuxiliaryWindowController(title: "Hira History",
        size: NSSize(width: 720, height: 620), visibilityChanged: { [weak self] in
            self?.presentation.historyVisibilityChanged($0)
        }) { [unowned self] in
        AnyView(HistoryView(controller: controller).frame(minWidth: 620, minHeight: 520))
    }
    private(set) lazy var settingsWindow = AuxiliaryWindowController(title: "Hira Settings",
        size: NSSize(width: 760, height: 520), visibilityChanged: { [weak self] in
            self?.presentation.settingsVisibilityChanged($0)
        }) { [unowned self] in
        AnyView(HiraSettingsView(settings: settings, controller: controller))
    }

    static var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || ProcessInfo.processInfo.environment["XCTestBundlePath"] != nil
    }

    private init() {
        settings = HiraSettings.shared
        presentation = ApplicationPresentationController(showDockPreference: settings.showInDock)
        controller = AgentController(settings: settings)
        controller.onOpenSettings = { [weak self] in self?.showSettings() }
        controller.onOpenHistory = { [weak self] in self?.showHistory() }
        controller.onDismiss = { [weak self] in self?.commandWindow.hide() }
    }

    func summon() { commandWindow.show() }

    func showHistory() {
        commandWindow.hide()
        historyWindow.show()
    }

    func showSettings() {
        commandWindow.hide()
        settingsWindow.show()
    }

    /// Menu-bar first: accessory (no Dock icon, no menu bar takeover) unless the user opts into the Dock.
    var desiredActivationPolicy: NSApplication.ActivationPolicy { presentation.desiredPolicy }

    static func activationPolicy(for settings: HiraSettings) -> NSApplication.ActivationPolicy {
        settings.showInDock ? .regular : .accessory
    }

    func applyPresence() {
        presentation.updateDockPreference(settings.showInDock)
        statusItem.setVisible(settings.showInMenuBar)
        // Settings → Appearance applies to every Hira window, including Settings and History.
        NSApp.appearance = Self.appearance(for: settings.appearance)
        commandWindow.applyAppearance()
    }

    static func appearance(for choice: HiraAppearance) -> NSAppearance? {
        switch choice {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }

    /// Menu-bar state follows whether Hira is waiting on the user. Observation-driven (no polling):
    /// each change re-registers the observer once.
    func observeAttention() {
        withObservationTracking {
            statusItem.setState(Self.needsAttention(controller) ? .needsAttention : .idle)
        } onChange: {
            Task { @MainActor in HiraAppModel.shared.observeAttention() }
        }
    }

    static func needsAttention(_ controller: AgentController) -> Bool {
        controller.runtime.pendingAction != nil || controller.taskOrchestrator.pendingApproval != nil
            || controller.taskOrchestrator.pendingEffectApproval != nil
            || controller.taskOrchestrator.pendingClarification != nil || controller.clarification != nil
    }
}

@MainActor
final class HiraAppDelegate: NSObject, NSApplicationDelegate {
    private var observers: [NSObjectProtocol] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        let model = HiraAppModel.shared
        // Hosted tests must not claim the user's global shortcut or add a second menu-bar orb;
        // tests construct their own status item and command window instances.
        guard !HiraAppModel.isRunningTests else { return }
        model.applyPresence()
        model.observeAttention()
        GlobalShortcutManager.shared.register(model.settings.globalShortcut)
        observers.append(NotificationCenter.default.addObserver(forName: .hiraGlobalShortcut, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { HiraAppModel.shared.commandWindow.toggle() }
        })
        observers.append(NotificationCenter.default.addObserver(forName: .hiraPresenceChanged, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { HiraAppModel.shared.applyPresence() }
        })
        model.summon()
#if DEBUG
        acceptanceLog.info("Application launched pid=\(ProcessInfo.processInfo.processIdentifier, privacy: .public)")
#endif
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        HiraAppModel.shared.summon()
        return false
    }

    /// Hira lives in the menu bar: closing or dismissing any window never quits it.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

#if DEBUG
    func applicationDidBecomeActive(_ notification: Notification) { acceptanceLog.info("Application became active") }
    func applicationDidResignActive(_ notification: Notification) { acceptanceLog.info("Application became inactive") }
    func applicationWillTerminate(_ notification: Notification) { acceptanceLog.info("Application will terminate") }
#endif
}

@main
struct HiraApp: App {
    @NSApplicationDelegateAdaptor(HiraAppDelegate.self) private var appDelegate

    var body: some Scene {
        // Hira's surfaces are AppKit-managed (status item, command panel, History and Settings
        // windows). SwiftUI requires one scene; its Settings command is redirected to Hira's window.
        Settings { EmptyView() }
            .commands { HiraCommands() }
    }
}

private struct HiraCommands: Commands {
    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { HiraAppModel.shared.showSettings() }
                .keyboardShortcut(",", modifiers: .command)
        }
        CommandGroup(after: .appInfo) {
            Button("Show Hira") { HiraAppModel.shared.summon() }
            Button("History") { HiraAppModel.shared.showHistory() }
                .keyboardShortcut("h", modifiers: [.command, .shift])
        }
    }
}
