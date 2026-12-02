import SwiftUI

extension Color {
    static var hiraAccent: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(srgbRed: 0.91, green: 0.65, blue: 0.70, alpha: 1)
                : NSColor(srgbRed: 0.47, green: 0.16, blue: 0.23, alpha: 1)
        })
    }
}

/// Two blurred discs merge under an alpha threshold as the thumb travels.
/// The label stays in the normal text layer and retains native toggle semantics.
struct GooeySwitchStyle: ToggleStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 12) {
                configuration.label
                Spacer(minLength: 8)
                ZStack {
                    Capsule().fill(configuration.isOn ? Color.hiraAccent : Color.secondary.opacity(0.55))
                    LiquidThumb(progress: configuration.isOn ? 1 : 0)
                }
                .frame(width: 34, height: 20)
                .animation(reduceMotion ? nil : .spring(duration: 0.32, bounce: 0.14), value: configuration.isOn)
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
        }
    }
}

private struct LiquidThumb: View, Animatable {
    var progress: Double
    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        Canvas { context, size in
            context.addFilter(.alphaThreshold(min: 0.48, color: .white))
            context.addFilter(.blur(radius: 1.4))
            context.drawLayer { layer in
                let travel = size.width - size.height
                let p = min(1, max(0, progress))
                for center in [p, p * p * (3 - 2 * p) - 0.27 * sin(.pi * p)] {
                    let x = size.height / 2 + travel * center
                    layer.fill(Path(ellipseIn: CGRect(x: x - 7.5, y: 2.5, width: 15, height: 15)), with: .color(.white))
                }
            }
        }.accessibilityHidden(true)
    }
}
