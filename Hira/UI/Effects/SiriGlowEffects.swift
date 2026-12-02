import SwiftUI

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
