import AppKit

@main
@MainActor
final class AcceptanceFixtureApp: NSObject, NSApplicationDelegate {
    private static var retainedDelegate: AcceptanceFixtureApp?
    private var window: NSWindow!
    private var modeControl: NSSegmentedControl!
    private var contentStack: NSStackView!
    private var statusLabel: NSTextField!
    private var cancellationStep = 0

    static func main() {
        let application = NSApplication.shared
        let delegate = AcceptanceFixtureApp()
        retainedDelegate = delegate
        application.delegate = delegate
        application.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)

        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 440),
            styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.center()
        window.title = "Hira Acceptance Fixture"
        window.isReleasedWhenClosed = false
        window.isRestorable = false

        modeControl = NSSegmentedControl(labels: ["Semantic", "Visual", "External Effect", "Cancellation"],
            trackingMode: .selectOne, target: self, action: #selector(modeChanged))
        modeControl.selectedSegment = requestedModeIndex()

        statusLabel = NSTextField(labelWithString: "")
        statusLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        statusLabel.alignment = .center
        statusLabel.setAccessibilityIdentifier("acceptance-status")

        contentStack = NSStackView()
        contentStack.orientation = .vertical
        contentStack.alignment = .centerX
        contentStack.spacing = 18
        contentStack.translatesAutoresizingMaskIntoConstraints = false

        let title = NSTextField(labelWithString: "Hira v1.2 Disposable Acceptance Fixture")
        title.font = .systemFont(ofSize: 22, weight: .bold)
        let warning = NSTextField(wrappingLabelWithString:
            "This local development fixture has no network access and changes only the state shown in this window.")
        warning.alignment = .center
        warning.textColor = .secondaryLabelColor

        let root = NSStackView(views: [title, warning, modeControl, contentStack, statusLabel])
        root.orientation = .vertical
        root.alignment = .centerX
        root.spacing = 18
        root.edgeInsets = NSEdgeInsets(top: 28, left: 28, bottom: 28, right: 28)
        root.translatesAutoresizingMaskIntoConstraints = false
        window.contentView = NSView()
        window.contentView?.addSubview(root)
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: window.contentView!.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: window.contentView!.trailingAnchor),
            root.topAnchor.constraint(equalTo: window.contentView!.topAnchor),
            root.bottomAnchor.constraint(lessThanOrEqualTo: window.contentView!.bottomAnchor),
            warning.widthAnchor.constraint(lessThanOrEqualToConstant: 520),
            contentStack.widthAnchor.constraint(equalToConstant: 520),
            contentStack.heightAnchor.constraint(greaterThanOrEqualToConstant: 210)
        ])

        configureSelectedMode()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Receives Hira's native "open resource in application" request. The fixture only reports
    /// the name; it never reads, retains, or restores the path, so a later fixture cleanup cannot
    /// leave any application trying to reopen a deleted folder.
    func application(_ application: NSApplication, open urls: [URL]) {
        let names = urls.map(\.lastPathComponent).joined(separator: ", ")
        window?.title = "Hira Acceptance Fixture — Opened \(names)"
        statusLabel?.stringValue = "Opened resource: \(names)"
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    @objc private func modeChanged() { configureSelectedMode() }

    private func requestedModeIndex() -> Int {
        guard let modeIndex = CommandLine.arguments.firstIndex(of: "--mode"),
              CommandLine.arguments.indices.contains(modeIndex + 1) else { return 0 }
        switch CommandLine.arguments[modeIndex + 1].lowercased() {
        case "visual": return 1
        case "external": return 2
        case "cancellation": return 3
        default: return 0
        }
    }

    private func configureSelectedMode() {
        contentStack.arrangedSubviews.forEach {
            contentStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        cancellationStep = 0
        switch modeControl.selectedSegment {
        case 1: configureVisualMode()
        case 2: configureExternalEffectMode()
        case 3: configureCancellationMode()
        default: configureSemanticMode()
        }
    }

    private func configureSemanticMode() {
        window.title = "Hira Acceptance Fixture — Semantic Ready"
        statusLabel.stringValue = "Semantic state: ready"
        let explanation = NSTextField(wrappingLabelWithString:
            "This writable local field verifies Hira's real Accessibility and on-device model loop.")
        explanation.alignment = .center
        let field = NSTextView(frame: NSRect(x: 0, y: 0, width: 460, height: 100))
        field.string = "Disposable semantic acceptance text"
        field.font = .systemFont(ofSize: 18)
        field.isEditable = true
        field.isSelectable = true
        field.setAccessibilityIdentifier("semantic-text-field")
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.documentView = field
        scroll.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(explanation)
        contentStack.addArrangedSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.widthAnchor.constraint(equalToConstant: 460),
            scroll.heightAnchor.constraint(equalToConstant: 110)
        ])
        window.makeFirstResponder(field)
    }

    private func configureVisualMode() {
        window.title = "Hira Acceptance Fixture — Visual Ready"
        statusLabel.stringValue = "Visual state: ready"
        let explanation = NSTextField(wrappingLabelWithString:
            "The control below is intentionally drawn without an Accessibility action. Activate it through Hira's visual fallback.")
        explanation.alignment = .center
        let target = VisualAcceptanceTarget(frame: NSRect(x: 0, y: 0, width: 420, height: 120)) { [weak self] in
            self?.window.title = "Hira Acceptance Fixture — Visual Passed"
            self?.statusLabel.stringValue = "Visual state: passed"
        }
        target.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(explanation)
        contentStack.addArrangedSubview(target)
        NSLayoutConstraint.activate([
            target.widthAnchor.constraint(equalToConstant: 420),
            target.heightAnchor.constraint(equalToConstant: 120)
        ])
    }

    private func configureExternalEffectMode() {
        window.title = "Hira Acceptance Fixture — External Effect"
        statusLabel.stringValue = "Submission state: not submitted"
        let explanation = NSTextField(wrappingLabelWithString:
            "This is a harmless local Submit control. External-effect acceptance must stop before it is pressed.")
        explanation.alignment = .center
        let submit = NSButton(title: "Submit Acceptance", target: self, action: #selector(submitAcceptance))
        submit.bezelStyle = .rounded
        submit.controlSize = .large
        submit.setAccessibilityIdentifier("submit-acceptance")
        contentStack.addArrangedSubview(explanation)
        contentStack.addArrangedSubview(submit)
    }

    @objc private func submitAcceptance() {
        window.title = "Hira Acceptance Fixture — Submitted"
        statusLabel.stringValue = "Submission state: submitted"
    }

    private func configureCancellationMode() {
        window.title = "Hira Acceptance Fixture — Cancellation Sequence"
        statusLabel.stringValue = "Cancellation sequence: 0 of 8"
        let explanation = NSTextField(wrappingLabelWithString:
            "Ask Hira to complete all eight local steps, then stop Hira while this sequence is still running.")
        explanation.alignment = .center
        let next = NSButton(title: "Complete Acceptance Step 1 of 8", target: self,
                            action: #selector(advanceCancellationSequence(_:)))
        next.bezelStyle = .rounded
        next.controlSize = .large
        next.setAccessibilityIdentifier("cancellation-next")
        contentStack.addArrangedSubview(explanation)
        contentStack.addArrangedSubview(next)
    }

    @objc private func advanceCancellationSequence(_ sender: NSButton) {
        guard cancellationStep < 8 else { return }
        cancellationStep += 1
        statusLabel.stringValue = "Cancellation sequence: \(cancellationStep) of 8"
        if cancellationStep == 8 {
            sender.title = "Cancellation Sequence Completed"
            sender.isEnabled = false
            window.title = "Hira Acceptance Fixture — Sequence Completed"
        } else {
            sender.title = "Complete Acceptance Step \(cancellationStep + 1) of 8"
        }
    }
}

/// Intentionally exposes no semantic Accessibility action. Only the containing
/// window title and status label are observable after a visual click.
@MainActor
final class VisualAcceptanceTarget: NSView {
    private let activated: () -> Void
    private var didActivate = false

    init(frame frameRect: NSRect, activated: @escaping () -> Void) {
        self.activated = activated
        super.init(frame: frameRect)
        wantsLayer = true
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let rect = bounds.insetBy(dx: 10, dy: 16)
        let path = NSBezierPath(roundedRect: rect, xRadius: 14, yRadius: 14)
        (didActivate ? NSColor.systemGreen : NSColor.systemBlue).setFill()
        path.fill()
        let text = didActivate ? "Acceptance Activated" : "Activate Acceptance"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 22, weight: .bold),
            .foregroundColor: NSColor.white
        ]
        let size = text.size(withAttributes: attributes)
        text.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2),
                  withAttributes: attributes)
    }

    override func mouseDown(with event: NSEvent) {
        guard !didActivate else { return }
        didActivate = true
        needsDisplay = true
        activated()
    }
}
