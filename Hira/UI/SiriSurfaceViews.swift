import SwiftUI

/// Siri "Search or Ask" visual language, tuned against the macOS 27 reference. Dark appearance is
/// near-black glass whose body is darkest at the top and lifts slightly toward the bottom; light
/// appearance uses the untinted native glass.
struct SiriSurfaceStyle {
    /// Dark capsule body, top to bottom. Explicit stops keep the ramp even in perceived brightness
    /// (measured against the reference: luminance ~1 at the top rising to ~32 at the bottom).
    static let capsuleGradientWhites: [Double] = [0.0, 0.027, 0.052, 0.076, 0.098]
    static let capsuleGradientOpacity = 0.95

    let colorScheme: ColorScheme
    var isDark: Bool { colorScheme == .dark }

    /// Native Liquid Glass with a minimal black tint, so dark mode reads black rather than grey.
    var capsuleGlass: Glass { Glass.regular.tint(isDark ? Color.black.opacity(0.6) : nil) }
    var resultGlass: Glass { Glass.regular.tint(isDark ? Color.black.opacity(0.3) : nil) }

    /// The Siri body gradient, drawn explicitly: near-black at the top lifting to dark grey at the
    /// bottom. It is not left to the glass, whose light response flattens to solid black in some
    /// window states and over dark backdrops; drawn here it is the default in every state, while
    /// the remaining translucency still lets the glass transmit a little of what is behind it.
    var capsuleDepth: LinearGradient {
        LinearGradient(colors: isDark ? Self.capsuleGradientWhites.map { Color(white: $0).opacity(Self.capsuleGradientOpacity) }
                                      : [.clear, .clear],
                       startPoint: .top, endPoint: .bottom)
    }

    /// The reference result panel is lighter than the capsule and lifts toward its bottom edge.
    /// The answer card: near-black at the top easing to dark grey, like the Siri card.
    var cardDepth: LinearGradient {
        LinearGradient(colors: isDark ? [Color(white: 0.02).opacity(0.94), Color(white: 0.16).opacity(0.92)]
                                      : [.clear, .clear],
                       startPoint: .top, endPoint: .bottom)
    }

    var resultDepth: LinearGradient {
        LinearGradient(colors: isDark ? [Color(white: 0.1).opacity(0.88), Color(white: 0.23).opacity(0.88)]
                                      : [.clear, .clear],
                       startPoint: .top, endPoint: .bottom)
    }

    /// Hairline rim: perceptible at the top and bottom curves, almost absent on the flanks.
    var rim: LinearGradient {
        let top = isDark ? 0.27 : 0.6, middle = isDark ? 0.05 : 0.15, bottom = isDark ? 0.32 : 0.4
        return LinearGradient(stops: [
            .init(color: .white.opacity(top), location: 0),
            .init(color: .white.opacity(middle), location: 0.35),
            .init(color: .white.opacity(middle), location: 0.65),
            .init(color: .white.opacity(bottom), location: 1)
        ], startPoint: .top, endPoint: .bottom)
    }

    var shadowColor: Color { .black.opacity(isDark ? 0.32 : 0.12) }
    var placeholderColor: Color { isDark ? .white.opacity(0.62) : .black.opacity(0.42) }
    var microphoneColor: Color { isDark ? .white.opacity(0.58) : .black.opacity(0.38) }
    var caretColor: Color { isDark ? .white : .accentColor }
}

/// The input capsule: text only. While typing, a faint "— Ask Hira" follows the text, as in Siri.
struct SiriCapsule<Accessory: View>: View {
    @Binding var text: String
    var focus: FocusState<Bool>.Binding
    var isDisabled = false
    /// The border beam rides around the capsule while the bar is active (focused).
    var beamActive = false
    var onSubmit: () -> Void = {}
    @ViewBuilder var accessory: () -> Accessory

    var body: some View {
        SiriSurface(text: $text, focus: focus, isCard: false, isDisabled: isDisabled, beamActive: beamActive,
                    onSubmit: onSubmit, header: { EmptyView() }, content: { EmptyView() }, accessory: accessory)
    }
}

/// One glass surface for the whole command UI. Idle, it is the Siri capsule. Once there is something
/// to show it grows into the answer card: header and content appear above, and the same text field
/// becomes the "Ask Hira" follow-up field at the bottom. The field is never recreated or moved in
/// the view tree, so focus and typing carry straight through the morph.
struct SiriSurface<Header: View, Content: View, Accessory: View>: View {
    @Binding var text: String
    var focus: FocusState<Bool>.Binding
    var isCard: Bool
    var isDisabled = false
    var beamActive = false
    var onSubmit: () -> Void = {}
    @ViewBuilder var header: () -> Header
    @ViewBuilder var content: () -> Content
    @ViewBuilder var accessory: () -> Accessory
    @Environment(\.colorScheme) private var colorScheme

    private var cornerRadius: CGFloat { isCard ? CommandSurfaceLayout.cardCornerRadius : CommandSurfaceLayout.capsuleHeight / 2 }
    private var fontSize: CGFloat { isCard ? CommandSurfaceLayout.cardFontSize : CommandSurfaceLayout.capsuleFontSize }

    var body: some View {
        let style = SiriSurfaceStyle(colorScheme: colorScheme)
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        VStack(alignment: .leading, spacing: isCard ? 14 : 0) {
            if isCard {
                header()
                VStack(alignment: .leading, spacing: 12) { content() }
                    .font(.system(size: CommandSurfaceLayout.cardFontSize))
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            fieldRow(style)
        }
        .padding(isCard ? CommandSurfaceLayout.cardPadding : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isCard ? style.cardDepth : style.capsuleDepth, in: shape)
        // Rim and depth are glass content (drawn on the glass); modifiers after glassEffect are
        // composited away inside a GlassEffectContainer.
        .overlay(shape.strokeBorder(style.rim, lineWidth: CommandSurfaceLayout.rimWidth).allowsHitTesting(false))
        .overlay {
            // Edge glow: while the bar is active, and around the card while Hira thinks or works.
            BorderBeam(colorVariant: .colorful, strength: CommandSurfaceLayout.beamStrength, active: beamActive,
                       dark: style.isDark, cornerRadius: cornerRadius)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .contentShape(shape)
        // Static glass: interactive glass kept animating while the pointer rested on it (measured
        // 0.5-14% CPU, mean 4.9%, over 30 s). The text field handles focus, caret, and selection.
        .glassEffect((isCard ? style.resultGlass : style.capsuleGlass).interactive(CommandSurfaceLayout.glassIsInteractive), in: shape)
        .shadow(color: style.shadowColor, radius: CommandSurfaceLayout.shadowRadius, y: CommandSurfaceLayout.shadowYOffset)
    }

    static func hint(after typed: String, color: Color) -> AttributedString {
        var prefix = AttributedString(typed)
        prefix.foregroundColor = .clear
        var hint = AttributedString(" — " + CommandSurfaceLayout.inlineHint)
        hint.foregroundColor = color
        return prefix + hint
    }

    private func fieldRow(_ style: SiriSurfaceStyle) -> some View {
        HStack(spacing: 16) {
            ZStack(alignment: .leading) {
                if !text.isEmpty && !isCard {
                    // One truncating line: the typed text drawn clear (the field draws it) followed by the
                    // hint, so "— Ask Hira" starts right after the text and never widens the window.
                    Text(Self.hint(after: text, color: style.placeholderColor))
                        .font(.system(size: fontSize, weight: .regular))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                TextField(text: $text, prompt: Text(isCard ? CommandSurfaceLayout.inlineHint : CommandSurfaceLayout.placeholder)
                            .foregroundStyle(style.placeholderColor)) {
                    Text(CommandSurfaceLayout.accessibilityLabel)
                }
                .textFieldStyle(.plain)
                .font(.system(size: fontSize, weight: .regular))
                .foregroundStyle(style.isDark ? Color.white : Color.primary)
                .tint(style.caretColor)
                .focused(focus)
                .disabled(isDisabled)
                .onSubmit(onSubmit)
                .accessibilityLabel(CommandSurfaceLayout.accessibilityLabel)
            }
            accessory()
        }
        .padding(.leading, isCard ? 20 : CommandSurfaceLayout.capsuleLeadingPadding)
        .padding(.trailing, isCard ? 20 : CommandSurfaceLayout.capsuleTrailingPadding)
        .frame(height: isCard ? CommandSurfaceLayout.cardFieldHeight : CommandSurfaceLayout.capsuleHeight)
        .frame(maxWidth: .infinity)
        .background(Color.white.opacity(isCard ? (style.isDark ? 0.07 : 0.4) : 0), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(isCard ? (style.isDark ? 0.08 : 0.3) : 0), lineWidth: 0.75)
                    .allowsHitTesting(false))
    }
}

/// The card's top bar: close on the left; the question as a faint bubble and expand on the right.
struct SiriCardHeader: View {
    let query: String
    var isWorking = false
    var expanded = false
    let onClose: () -> Void
    let onToggleExpand: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 10) {
            SiriCardButton(systemImage: "xmark", label: "Close", action: onClose)
            Spacer(minLength: 8)
            if isWorking { GlowSpinner(size: 14) }
            if !query.isEmpty {
                Text(query)
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 14).padding(.vertical, 7)
                    .background(Color.white.opacity(colorScheme == .dark ? 0.06 : 0.35), in: Capsule())
            }
            SiriCardButton(systemImage: expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                           label: expanded ? "Collapse" : "Expand", action: onToggleExpand)
        }
    }
}

/// Round glass-grey icon button used in the card's corners.
struct SiriCardButton: View {
    let systemImage: String
    let label: String
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .semibold))
                .frame(width: CommandSurfaceLayout.cardButtonSize, height: CommandSurfaceLayout.cardButtonSize)
                .background(Color.white.opacity(colorScheme == .dark ? 0.1 : 0.4), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// The separate rounded glass surface beneath the capsule, same width and visual family.
struct SiriResultSurface<Content: View>: View {
    @ViewBuilder var content: () -> Content
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let style = SiriSurfaceStyle(colorScheme: colorScheme)
        let shape = RoundedRectangle(cornerRadius: CommandSurfaceLayout.resultCornerRadius, style: .continuous)
        VStack(alignment: .leading, spacing: 12) { content() }
            .font(.system(size: 16))
            .padding(.horizontal, CommandSurfaceLayout.resultHorizontalPadding)
            .padding(.vertical, CommandSurfaceLayout.resultVerticalPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(style.resultDepth, in: shape)
            .overlay(shape.strokeBorder(style.rim, lineWidth: CommandSurfaceLayout.rimWidth).allowsHitTesting(false))
            .glassEffect(style.resultGlass, in: shape)
            .shadow(color: style.shadowColor, radius: CommandSurfaceLayout.shadowRadius, y: CommandSurfaceLayout.shadowYOffset)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Hira task")
    }
}

/// One sparse progress line: "✓ Found Report_Final.pdf", "● Opening in Preview".
struct SiriStepRow: View {
    enum Mark { case done, active, pending }
    let mark: Mark
    let text: String
    var lineLimit = 1

    var body: some View {
        HStack(alignment: mark == .active ? .center : .firstTextBaseline, spacing: 10) {
            if mark == .active {
                // Siri-style thinking: glowing dot ring and a gradient sweeping through the text.
                GlowSpinner(size: 18)
                ShimmerText(text: text, font: .system(size: CommandSurfaceLayout.cardFontSize, weight: .medium))
                    .lineLimit(lineLimit)
            } else {
                Text(mark == .done ? "✓" : "○")
                    .foregroundStyle(mark == .pending ? .tertiary : .secondary)
                    .frame(width: 18)
                    .accessibilityHidden(true)
                Text(text)
                    .foregroundStyle(mark == .pending ? .secondary : .primary)
                    .lineLimit(lineLimit)
            }
        }
        // The active row keeps its progress indicator and status text as separate elements, so
        // assistive technologies still announce work in progress.
        .accessibilityElement(children: mark == .active ? .contain : .combine)
        .accessibilityValue(mark == .done ? "Done" : mark == .active ? "In progress" : "Pending")
    }
}

/// A finished result or routine error, shown inline with a single Dismiss action.
struct SiriStatusRow: View {
    let message: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(message).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 12)
            Button("Dismiss", action: onDismiss)
        }
    }
}
