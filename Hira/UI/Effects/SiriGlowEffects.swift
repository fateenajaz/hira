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
        // A soft white bloom around every dot: the glow in the reference.
        ring.shadowColor = NSColor.white.cgColor
        ring.shadowOpacity = 0.95
        ring.shadowRadius = max(2, size * 0.12)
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

/// Status text ("Thinking…", "Working") with a glowing gradient that sweeps across the letters.
/// It is only on screen while Hira works; TimelineView pauses whenever it is not visible.
struct ShimmerText: View {
    let text: String
    var font: Font = .system(size: 17, weight: .medium)
    /// Seconds for one sweep.
    var period: Double = 1.9

    static let base = Color(white: 0.62)
    static let sweep: [Color] = [Color(red: 1.0, green: 0.55, blue: 0.75), Color(red: 0.72, green: 0.55, blue: 1.0),
                                 Color(red: 0.5, green: 0.8, blue: 1.0), .white]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            // Phase runs from off the leading edge to off the trailing edge.
            let phase = (t / period).truncatingRemainder(dividingBy: 1) * 2.2 - 0.6
            Text(text)
                .font(font)
                .foregroundStyle(LinearGradient(stops: Self.stops(phase: phase), startPoint: .leading, endPoint: .trailing))
                .shadow(color: .white.opacity(0.28), radius: 5)
        }
        .accessibilityRepresentation { Text(text) }
    }

    /// A bright multicolour band centred on `phase` over a quiet grey base.
    static func stops(phase: Double) -> [Gradient.Stop] {
        let width = 0.34
        var stops: [Gradient.Stop] = [.init(color: base, location: 0)]
        let start = phase - width / 2
        for (index, color) in sweep.enumerated() {
            let location = start + width * Double(index) / Double(sweep.count - 1)
            stops.append(.init(color: color, location: min(1, max(0, location))))
        }
        stops.append(.init(color: base, location: min(1, max(0, phase + width / 2 + 0.08))))
        stops.append(.init(color: base, location: 1))
        return stops.sorted { $0.location < $1.location }
    }
}

/// The glow behind the text caret: a white core with a cool-to-warm halo, as in Siri's field.
/// Static (no animation), positioned at the field editor's real insertion point.
struct CaretGlow: View {
    let height: CGFloat

    var body: some View {
        ZStack {
            Capsule()
                .fill(LinearGradient(colors: [Color(red: 0.45, green: 0.72, blue: 1), .white,
                                              Color(red: 1, green: 0.62, blue: 0.32)],
                                     startPoint: .top, endPoint: .bottom))
                .frame(width: 10, height: height + 10)
                .blur(radius: 7)
                .opacity(0.9)
            Capsule()
                .fill(.white)
                .frame(width: 3.5, height: height + 1)
                .blur(radius: 1.8)
                .opacity(0.85)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
