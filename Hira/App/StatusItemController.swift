import AppKit

/// Hira's home while it runs: a small round orb in the menu bar. Left click toggles Search or Ask;
/// right click (or Control-click) shows a deliberately tiny menu.
@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    static let imageName = "HiraMenuBar"
    static let attentionImageName = "HiraMenuBarAttention"
    /// Static states only; the icon never animates.
    enum State: Equatable { case idle, needsAttention }
    private(set) var state: State = .idle
    private(set) var statusItem: NSStatusItem?
    private let settings: HiraSettings
    private let onToggle: () -> Void
    private let onHistory: () -> Void
    private let onSettings: () -> Void
    private lazy var menu: NSMenu = makeMenu()
    private let approvalItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")

    init(settings: HiraSettings, onToggle: @escaping () -> Void, onHistory: @escaping () -> Void,
         onSettings: @escaping () -> Void) {
        self.settings = settings
        self.onToggle = onToggle
        self.onHistory = onHistory
        self.onSettings = onSettings
    }

    var isInstalled: Bool { statusItem != nil }

    func setVisible(_ visible: Bool) {
        if visible, statusItem == nil { install() }
        if !visible, let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    private func install() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = Self.image(for: state)
            button.imagePosition = .imageOnly
            button.setAccessibilityLabel("Hira")
            button.toolTip = "Hira — Search or Ask"
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        item.behavior = []
        statusItem = item
    }

    /// Native-scale template art (1x/2x/3x), so it follows light, dark, and tinted menu bars.
    static func image(for state: State) -> NSImage? {
        let image = NSImage(named: state == .idle ? imageName : attentionImageName)
        image?.isTemplate = true
        image?.size = NSSize(width: 18, height: 18)
        return image
    }

    /// Hira needs the user (an approval or a question) while its panel may be hidden: a small dot.
    func setState(_ newState: State) {
        guard newState != state else { return }
        state = newState
        statusItem?.button?.image = Self.image(for: newState)
        statusItem?.button?.toolTip = newState == .idle ? "Hira — Search or Ask" : "Hira needs your attention"
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            showMenu()
        } else {
            onToggle()
        }
    }

    func showMenu() {
        guard let item = statusItem else { return }
        approvalItem.title = "Approval Mode: \(settings.approvalMode.title)"
        item.menu = menu
        item.button?.performClick(nil)
        item.menu = nil   // keep left click as a direct toggle
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(withTitle: "Show Hira", action: #selector(showHira), keyEquivalent: "").target = self
        menu.addItem(withTitle: "History", action: #selector(showHistory), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",").target = self
        menu.addItem(.separator())
        approvalItem.isEnabled = false
        menu.addItem(approvalItem)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Hira", action: #selector(quit), keyEquivalent: "q").target = self
        return menu
    }

    /// Titles in order, for tests (no pixel inspection).
    var menuTitles: [String] {
        approvalItem.title = "Approval Mode: \(settings.approvalMode.title)"
        return menu.items.map { $0.isSeparatorItem ? "—" : $0.title }
    }

    @objc private func showHira() { onToggle() }
    @objc private func showHistory() { onHistory() }
    @objc private func showSettings() { onSettings() }
    @objc private func quit() { NSApp.terminate(nil) }
}
