import AppKit
import Observation
import SwiftUI

/// Borderless, fully transparent panel. Only the SwiftUI capsule and result surface draw anything;
/// there is no titlebar, window background, window shadow, or material plate behind them.
final class CommandPanel: NSPanel {
    var onCancel: (() -> Void)?
    /// Cmd+Z when the field has no text edit to undo: Undo Last Hira Action.
    var onUndoHiraAction: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onOpenHistory: (() -> Void)?

    init() {
        // Non-activating: typing here never makes Hira the active app, so the user's app keeps its
        // menu bar and frontmost status (which "write this into TextEdit" style requests rely on).
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                   backing: .buffered, defer: true)
        becomesKeyOnlyIfNeeded = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isFloatingPanel = true
        level = .floating
        // Join the active Space and full-screen apps without being pinned above system security UI.
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient, .ignoresCycle]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovableByWindowBackground = false
        isRestorable = false
        animationBehavior = .utilityWindow
        setAccessibilityLabel("Hira")
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onCancel?() }

    /// Hira has no menu bar of its own while it is an accessory, so the panel owns its shortcuts.
    /// Text editing keeps priority: Cmd+Z undoes typing whenever the field has something to undo.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        let key = event.charactersIgnoringModifiers?.lowercased()
        switch (modifiers, key) {
        case ([.command], "z"):
            if let undoManager, undoManager.canUndo { undoManager.undo(); return true }
            if let onUndoHiraAction { onUndoHiraAction(); return true }
        case ([.command, .shift], "z"):
            if let undoManager, undoManager.canRedo { undoManager.redo(); return true }
        case ([.command], ","):
            if let onOpenSettings { onOpenSettings(); return true }
        case ([.command, .shift], "h"):
            if let onOpenHistory { onOpenHistory(); return true }
        case ([.command], "w"):
            onCancel?(); return true
        default: break
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// Focus requests from the window controller to the SwiftUI text field.
@MainActor @Observable
final class CommandSurfaceFocus {
    private(set) var token = 0
    func request() { token &+= 1 }
    /// The field editor's insertion point in the surface's coordinates (top-left origin), for the
    /// caret glow. Nil when no field in the panel is being edited.
    var caretRect: CGRect?
    var expanded = false
    var visibleSize = CGSize(width: 1440, height: 900)
    /// Called after a submission so Cmd+Z targets Hira's last action, not the cleared text.
    var clearTextUndo: () -> Void = {}
}

/// Owns the single primary command window. Re-invoking never creates another one.
@MainActor
final class CommandWindowController {
    let panel: CommandPanel
    let focus = CommandSurfaceFocus()
    private let controller: AgentController
    private let settings: HiraSettings
    private var hostingView: NSHostingView<AnyView>!
    private var caretObservers: [NSObjectProtocol] = []
    private var caretSettle: Task<Void, Never>?
    private var lastScreenFrame: CGRect?
    private var contentSize = CGSize(width: CommandSurfaceLayout.windowWidth(forVisibleWidth: 1440),
                                     height: CommandSurfaceLayout.idleWindowHeight)
    var resetDelay: Duration = .seconds(5)
    private var resetDeadline: ContinuousClock.Instant?
    private var resetTimer: Task<Void, Never>?
    private var clickMonitors: [Any] = []
    private let statusButton: () -> NSStatusBarButton?
    private let visibilityChanged: (Bool) -> Void

    init(controller: AgentController, settings: HiraSettings, statusButton: @escaping () -> NSStatusBarButton? = { nil },
         visibilityChanged: @escaping (Bool) -> Void = { _ in }) {
        self.controller = controller
        self.settings = settings
        self.statusButton = statusButton
        self.visibilityChanged = visibilityChanged
        panel = CommandPanel()
        let root = CommandSurfaceView(controller: controller, settings: settings, focus: focus,
            onContentSize: { [weak self] size in self?.contentSizeDidChange(size) },
            onDismiss: { [weak self] in self?.hide() })
        hostingView = NSHostingView(rootView: AnyView(root))
        // The window follows measured content; the hosting view must not impose its own window sizing.
        hostingView.sizingOptions = []
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = .clear
        panel.contentView = hostingView
        panel.onCancel = { [weak self] in self?.hide() }
        panel.onUndoHiraAction = { [weak controller] in controller?.undoLastAction() }
        panel.onOpenSettings = { [weak controller] in controller?.onOpenSettings() }
        panel.onOpenHistory = { [weak controller] in controller?.onOpenHistory() }
        focus.clearTextUndo = { [weak panel] in panel?.undoManager?.removeAllActions() }
        // Event-driven caret tracking (selection, editing, key changes): no polling.
        let names: [Notification.Name] = [NSTextView.didChangeSelectionNotification, NSText.didBeginEditingNotification,
                                          NSText.didEndEditingNotification, NSText.didChangeNotification,
                                          NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification]
        for name in names {
            caretObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateCaret() }
            })
        }
        panel.setFrame(CGRect(origin: .zero, size: contentSize), display: false)
        applyAppearance()
    }

    var isVisible: Bool { panel.isVisible }

    /// Global shortcut behaviour: summon and focus; if already visible and focused, hide (Spotlight-style).
    /// A visible but unfocused panel is brought back into focus rather than hidden.
    func toggle() {
        if panel.isVisible, panel.isKeyWindow { hide() } else { show() }
    }

    /// Menu-bar orb click: a plain show/hide, whatever currently has keyboard focus.
    func toggleVisibility() {
        if panel.isVisible { hide() } else { show() }
    }

    func show() {
        resetTimer?.cancel()
        if let resetDeadline, ContinuousClock.now >= resetDeadline { expireChat() }
        resetDeadline = nil
        let screen = targetScreen()
        let visible = screen?.visibleFrame ?? panel.screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        lastScreenFrame = screen?.frame
        focus.visibleSize = visible.size
        contentSize.width = CommandSurfaceLayout.windowWidth(forVisibleWidth: visible.width, expanded: focus.expanded)
        panel.setFrame(CommandSurfaceLayout.frame(for: contentSize, in: visible), display: false)
        applyAppearance()
        controller.prepareForInput()
        // Overlay, not app switch: the non-activating panel takes keyboard focus without activating
        // Hira, so the user's app keeps its menu bar and frontmost status. (makeKeyAndOrderFront does
        // not grant window-server key focus to an inactive app's panel; orderFrontRegardless does.)
        panel.orderFrontRegardless()
        monitorOutsideClicks()
        visibilityChanged(true)
        panel.makeKey()
        focus.request()
    }

    private func expireChat() {
        resetDeadline = nil
        focus.expanded = false
        focus.clearTextUndo()
        controller.expireChat()
    }

    func hide() {
        controller.voice.cancel()
        guard panel.isVisible else { return }
        let deadline = ContinuousClock.now + resetDelay
        resetDeadline = deadline
        resetTimer = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            guard let self, !panel.isVisible, resetDeadline == deadline else { return }
            expireChat()
        }
        clickMonitors.forEach(NSEvent.removeMonitor)
        clickMonitors.removeAll()
        panel.orderOut(nil)
        visibilityChanged(false)
    }

    private func monitorOutsideClicks() {
        guard clickMonitors.isEmpty else { return }
        let buttons: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: buttons, handler: { [weak self] event in
            guard let self, self.panel.isVisible else { return event }
            let point = event.window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
            self.dismissForClick(in: event.window, at: point)
            return event
        }) { clickMonitors.append(monitor) }
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: buttons, handler: { [weak self] _ in
            self?.dismissForClick(in: nil, at: NSEvent.mouseLocation)
        }) { clickMonitors.append(monitor) }
    }

    func dismissForClick(in window: NSWindow?, at screenPoint: CGPoint) {
        guard panel.isVisible else { return }
        if let button = statusButton(), let buttonWindow = button.window,
           buttonWindow.convertToScreen(button.convert(button.bounds, to: nil)).contains(screenPoint) { return }
        if window === panel {
            let margin = CommandSurfaceLayout.shadowMargin
            let bounds = panel.frame.insetBy(dx: margin, dy: margin)
            let radius = bounds.height <= CommandSurfaceLayout.capsuleHeight ? bounds.height / 2 : CommandSurfaceLayout.cardCornerRadius
            if NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).contains(screenPoint) { return }
        }
        hide()
    }

    isolated deinit {
        resetTimer?.cancel()
        clickMonitors.forEach(NSEvent.removeMonitor)
        caretObservers.forEach(NotificationCenter.default.removeObserver)
    }

    func applyAppearance() {
        panel.appearance = HiraAppModel.appearance(for: settings.appearance)
    }

    /// Places the caret glow on the field editor's real insertion point.
    func updateCaret() {
        guard panel.isVisible, panel.isKeyWindow, let editor = panel.firstResponder as? NSTextView,
              editor.window === panel, editor.isFieldEditor else {
            if focus.caretRect != nil { focus.caretRect = nil }
            return
        }
        let location = editor.selectedRange().location
        var screenRect = editor.firstRect(forCharacterRange: NSRange(location: location, length: 0), actualRange: nil)
        if screenRect == .zero || screenRect.height < 1 {
            // Empty field: the start of the line, one line tall.
            let lineHeight = editor.layoutManager?.defaultLineHeight(for: editor.font ?? .systemFont(ofSize: 17)) ?? 20
            let origin = editor.convert(NSPoint(x: editor.textContainerInset.width, y: 0), to: nil)
            screenRect = panel.convertToScreen(NSRect(x: origin.x, y: origin.y - lineHeight, width: 0, height: lineHeight))
        }
        let inHost = hostingView.convert(panel.convertFromScreen(screenRect), from: nil)
        let rect = CGRect(x: inHost.minX, y: inHost.minY, width: 2, height: inHost.height)
        if focus.caretRect != rect { focus.caretRect = rect }
    }

    /// After a layout change (capsule ↔ card morph), hide the glow while the field moves, then
    /// re-place it once the field has settled.
    private func settleCaret() {
        focus.caretRect = nil
        caretSettle?.cancel()
        caretSettle = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(340))
            guard !Task.isCancelled else { return }
            self?.updateCaret()
        }
    }

    private func contentSizeDidChange(_ size: CGSize) {
        let measured = CGSize(width: size.width.rounded(.up), height: size.height.rounded(.up))
        guard measured != panel.frame.size else { return }
        contentSize = measured
        panel.setFrame(CommandSurfaceLayout.topAnchoredFrame(from: panel.frame, to: measured),
                       display: panel.isVisible)
        settleCaret()
    }

    private func targetScreen() -> NSScreen? {
        let screens = NSScreen.screens
        let index = CommandSurfaceLayout.targetScreenIndex(pointer: NSEvent.mouseLocation,
            screenFrames: screens.map(\.frame), lastUsed: lastScreenFrame)
        return index.map { screens[$0] }
    }
}
