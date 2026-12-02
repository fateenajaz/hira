import SwiftUI
import ThinkingOrbsKit
import VoiceGlowKit

struct SiriSurfaceStyle {
    let colorScheme: ColorScheme
    var isDark: Bool { colorScheme == .dark }

    var resultGlass: Glass { Glass.regular.tint(isDark ? Color.black.opacity(0.3) : nil) }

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

/// Compact command entry with a native empty-field prompt.
struct SiriCapsule<Accessory: View>: View {
    @Binding var text: String
    var focus: FocusState<Bool>.Binding
    var isDisabled = false
    var onSubmit: () -> Void = {}
    @ViewBuilder var accessory: () -> Accessory

    var body: some View {
        SiriSurface(text: $text, focus: focus, isCard: false, isDisabled: isDisabled,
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
    var voice: VoiceInput?
    var transparency = 0.45
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    var isDisabled = false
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
                .overlay {
                    if let voice, voice.phase == .listening {
                        VoiceGlow(type: .pill, levelProvider: { voice.level }, colorVariant: .mono,
                                  cornerRadius: isCard ? CommandSurfaceLayout.cardFieldHeight / 2 : cornerRadius) {
                            Color.clear
                        }.allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
        }
        .padding(isCard ? CommandSurfaceLayout.cardPadding : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            shape.fill((style.isDark ? Color.black : Color.white).opacity(reduceTransparency ? 1 : 1 - transparency))
                .glassEffect(.clear.interactive(CommandSurfaceLayout.glassIsInteractive), in: shape)
                .allowsHitTesting(false)
        }
        .clipShape(shape)
        .contentShape(shape)
        .shadow(color: style.shadowColor, radius: CommandSurfaceLayout.shadowRadius, y: CommandSurfaceLayout.shadowYOffset)
    }

    private func fieldRow(_ style: SiriSurfaceStyle) -> some View {
        let hint: String = switch voice?.phase {
        case .preparing: "Preparing microphone…"
        case .listening: "Listening…"
        case .finishing: "Finishing dictation…"
        default: isCard ? CommandSurfaceLayout.inlineHint : CommandSurfaceLayout.placeholder
        }
        return HStack(spacing: 16) {
            TextField(text: $text, prompt: Text(hint)
                        .foregroundStyle(style.placeholderColor)) {
                Text(CommandSurfaceLayout.accessibilityLabel)
            }
            .textFieldStyle(.plain)
            .font(.system(size: fontSize, weight: .regular))
            .foregroundStyle(style.isDark ? Color.white : Color.primary)
            .tint(style.caretColor)
            .focused(focus)
            .disabled(isDisabled || (voice != nil && voice?.phase != .idle))
            .onSubmit(onSubmit)
            .accessibilityLabel(CommandSurfaceLayout.accessibilityLabel)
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
            if isWorking { ThinkingOrb(state: .composing, size: .px20).accessibilityLabel("Composing") }
            if !query.isEmpty {
                Text(query)
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                    .lineLimit(expanded ? 2 : 1)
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
                ThinkingOrb(state: .working, size: .px20).accessibilityHidden(true)
                Text(text)
                    .font(.system(size: CommandSurfaceLayout.cardFontSize, weight: .medium))
                    .foregroundStyle(.secondary)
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
