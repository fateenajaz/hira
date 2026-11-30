import AppKit
import QuartzCore
import SwiftUI

/// Siri-style "thinking" indicator: a ring of glowing dots of graded size, circling like a comet.
/// Rotation is a Core Animation (render-server) animation, so it costs Hira no per-frame work, and
/// it only exists while Hira is working. Assistive technologies see a standard progress indicator.
struct GlowSpinner: View {
    var size: CGFloat = 22

    var body: some View {
        GlowSpinnerLayerView(size: size)
            .frame(width: size, height: size)
            .accessibilityRepresentation { ProgressView().accessibilityLabel("Hira is working") }
    }
}

private struct GlowSpinnerLayerView: NSViewRepresentable {
    let size: CGFloat
    func makeNSView(context: Context) -> GlowSpinnerNSView { GlowSpinnerNSView(size: size) }
    func updateNSView(_ view: GlowSpinnerNSView, context: Context) {}
}

final class GlowSpinnerNSView: NSView {
    static let dotCount = 8
    static let turnDuration = 1.1
    private let ring = CALayer()

    init(size: CGFloat) {
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        wantsLayer = true
        layer?.masksToBounds = false
        ring.frame = bounds
        ring.shadowColor = NSColor.white.cgColor
        ring.shadowOpacity = 0.15
        ring.shadowRadius = 1
        ring.shadowOffset = .zero
        let radius = size * 0.34
        for index in 0..<Self.dotCount {
            // Head large and bright, tail small and faint.
            let t = CGFloat(index) / CGFloat(Self.dotCount - 1)
            let diameter = size * (0.25 - 0.16 * t)
            let angle = CGFloat.pi / 2 + CGFloat(index) * 2 * .pi / CGFloat(Self.dotCount)
            let dot = CALayer()
            dot.bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
            dot.position = CGPoint(x: size / 2 + radius * cos(angle), y: size / 2 + radius * sin(angle))
            dot.cornerRadius = diameter / 2
            dot.backgroundColor = NSColor(white: 1, alpha: 1 - 0.6 * t).cgColor
            ring.addSublayer(dot)
        }
        layer?.addSublayer(ring)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, ring.animation(forKey: "spin") == nil else { return }
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = 0
        spin.toValue = 2 * Double.pi     // the head leads, counter-clockwise in layer space = clockwise on screen
        spin.duration = Self.turnDuration
        spin.repeatCount = .infinity
        ring.add(spin, forKey: "spin")
    }
}

/// Subtle neutral highlight behind the field editor's insertion point.
struct CaretGlow: View {
    let height: CGFloat

    var body: some View {
        Capsule()
            .fill(.primary.opacity(0.15))
            .frame(width: 2, height: height)
            .blur(radius: 1)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
