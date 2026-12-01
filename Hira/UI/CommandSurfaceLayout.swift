import CoreGraphics

/// Pure geometry and presentation rules for the Siri-style command surface. Kept free of AppKit
/// state so window sizing, placement, and idle chrome are deterministic and unit-testable.
enum CommandSurfaceLayout {
    static let placeholder = "Ask Hira"
    static let accessibilityLabel = placeholder

    // Proportions measured from the macOS 27 Siri "Search or Ask" reference (2x capture):
    // 86 pt capsule, ~22 pt regular placeholder with optically centred cap height, 37-39 pt
    // leading inset, 14x22 pt outline microphone 39 pt from the trailing edge, 11 pt gap,
    // a ~37 pt result-panel corner radius, and a 520 pt width (the reference's ~6:1 ratio).
    static let capsuleHeight: CGFloat = 86
    static let capsuleFontSize: CGFloat = 22
    static let capsuleLeadingPadding: CGFloat = 40
    static let capsuleTrailingPadding: CGFloat = 36
    static let microphoneSize: CGFloat = 21
    /// Decorative Siri-style trailing glyph. Hira has no voice input, so it is never interactive.
    static let showsTrailingMicrophone = false
    static let microphoneIsInteractive = false
    /// Static native glass. Interactive glass animated continuously while the pointer rested on it.
    static let glassIsInteractive = false
    /// Monochrome border glow intensity while the bar is active.
    static let beamStrength = 0.24
    static let rimWidth: CGFloat = 0.75
    static let resultCornerRadius: CGFloat = 37
    static let resultGap: CGFloat = 11
    static let resultHorizontalPadding: CGFloat = 30
    static let resultVerticalPadding: CGFloat = 20
    /// Answers scroll inside the result surface beyond this; Hira never becomes a transcript window.
    static let maximumReplyHeight: CGFloat = 320
    /// The card's expand button raises the answer area to this height.
    static let expandedReplyHeight: CGFloat = 600
    /// Placeholder for the empty follow-up field.
    static let inlineHint = placeholder
    static let cardCornerRadius: CGFloat = 38
    static let cardPadding: CGFloat = 16
    static let cardButtonSize: CGFloat = 34
    static let cardFieldHeight: CGFloat = 46
    static let cardFontSize: CGFloat = 17
    static let shadowRadius: CGFloat = 10
    static let shadowYOffset: CGFloat = 4
    /// Transparent breathing room so the capsule's own shadow is not clipped. Nothing is drawn here.
    static let shadowMargin: CGFloat = 16

    static let preferredWidth: CGFloat = 520
    static let minimumWidth: CGFloat = 460
    static let maximumWidth: CGFloat = 600
    /// Never closer than this to the screen's visible edges; below that, shrink rather than overflow.
    static let horizontalScreenInset: CGFloat = 24

    /// The capsule's top edge sits at this fraction below the top of the visible frame,
    /// close to where system search surfaces appear rather than at the extreme top.
    static let verticalPositionFraction: CGFloat = 0.22

    static var idleWindowHeight: CGFloat { capsuleHeight + shadowMargin * 2 }

    /// The result surface exists only when there is something to show under the capsule.
    static func showsResultSurface(state: CommandWindowState, hasInlineRequest: Bool) -> Bool {
        state != .idle || hasInlineRequest
    }

    /// Siri-proportioned capsule: 520 pt normally, 460 pt floor, never wider than the visible frame
    /// allows, so unusually small screens shrink safely instead of overflowing.
    static func capsuleWidth(forVisibleWidth visibleWidth: CGFloat) -> CGFloat {
        let available = visibleWidth - horizontalScreenInset * 2
        return min(available, min(maximumWidth, max(minimumWidth, preferredWidth)))
    }

    static func windowWidth(forVisibleWidth visibleWidth: CGFloat, expanded: Bool = false) -> CGFloat {
        let width = expanded ? min(820, visibleWidth - horizontalScreenInset * 2) : capsuleWidth(forVisibleWidth: visibleWidth)
        return width + shadowMargin * 2
    }

    /// Frame for a window of `size`, horizontally centred, with the capsule at the system-search position.
    static func frame(for size: CGSize, in visibleFrame: CGRect) -> CGRect {
        let capsuleTop = visibleFrame.maxY - (visibleFrame.height * verticalPositionFraction).rounded()
        let top = min(visibleFrame.maxY, capsuleTop + shadowMargin)
        return CGRect(x: (visibleFrame.midX - size.width / 2).rounded(), y: top - size.height,
                      width: size.width, height: size.height)
    }

    /// Resizes while keeping the top edge fixed, so extra content expands downward under the capsule.
    static func topAnchoredFrame(from current: CGRect, to size: CGSize) -> CGRect {
        CGRect(x: current.midX - size.width / 2, y: current.maxY - size.height,
               width: size.width, height: size.height)
    }

    /// Deterministic display choice: the screen under the pointer, then the last-used screen,
    /// then the first screen (the menu-bar screen).
    static func targetScreenIndex(pointer: CGPoint, screenFrames: [CGRect], lastUsed: CGRect?) -> Int? {
        if let index = screenFrames.firstIndex(where: { $0.contains(pointer) }) { return index }
        if let lastUsed, let index = screenFrames.firstIndex(of: lastUsed) { return index }
        return screenFrames.isEmpty ? nil : 0
    }
}
