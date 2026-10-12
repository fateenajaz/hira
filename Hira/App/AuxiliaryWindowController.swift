import AppKit
import SwiftUI

/// Conventional Hira windows (History, Settings) for a menu-bar app. They activate Hira while open,
/// then Hira returns to being an accessory with no Dock icon or menu bar of its own.
@MainActor
final class AuxiliaryWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let title: String
    private let size: NSSize
    private let content: () -> AnyView
    private let visibilityChanged: (Bool) -> Void

    init(title: String, size: NSSize, visibilityChanged: @escaping (Bool) -> Void = { _ in },
         content: @escaping () -> AnyView) {
        self.title = title
        self.size = size
        self.content = content
        self.visibilityChanged = visibilityChanged
    }

    var isVisible: Bool { window?.isVisible == true }
    var nsWindow: NSWindow? { window }

    func show() {
        if window == nil {
            let hosting = NSHostingController(rootView: content())
            let window = NSWindow(contentViewController: hosting)
            window.title = title
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.setContentSize(size)
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            self.window = window
        }
        visibilityChanged(true)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        visibilityChanged(false)
        // Give focus back to whatever the user was doing; Hira stays resident in the menu bar.
        if NSApp.activationPolicy() == .accessory { NSApp.hide(nil) }
    }
}
