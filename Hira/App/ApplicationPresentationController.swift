import AppKit
import Observation

/// The only owner of NSApplication activation policy. Auxiliary windows temporarily use normal app
/// presentation for keyboard/menu behavior; the command panel remains a non-activating accessory.
@MainActor @Observable
final class ApplicationPresentationController {
    private(set) var showDockPreference: Bool
    private(set) var commandPanelVisible = false
    private(set) var settingsWindowVisible = false
    private(set) var historyWindowVisible = false

    init(showDockPreference: Bool) { self.showDockPreference = showDockPreference }

    static func policy(showDockPreference: Bool, commandPanelVisible: Bool,
                       settingsWindowVisible: Bool, historyWindowVisible: Bool) -> NSApplication.ActivationPolicy {
        showDockPreference || settingsWindowVisible || historyWindowVisible ? .regular : .accessory
    }

    var desiredPolicy: NSApplication.ActivationPolicy {
        Self.policy(showDockPreference: showDockPreference, commandPanelVisible: commandPanelVisible,
                    settingsWindowVisible: settingsWindowVisible, historyWindowVisible: historyWindowVisible)
    }

    func updateDockPreference(_ value: Bool) { showDockPreference = value; apply() }
    func commandPanelVisibilityChanged(_ visible: Bool) { commandPanelVisible = visible; apply() }
    func settingsVisibilityChanged(_ visible: Bool) { settingsWindowVisible = visible; apply() }
    func historyVisibilityChanged(_ visible: Bool) { historyWindowVisible = visible; apply() }

    func apply() {
        guard NSApp.activationPolicy() != desiredPolicy else { return }
        NSApp.setActivationPolicy(desiredPolicy)
    }
}
