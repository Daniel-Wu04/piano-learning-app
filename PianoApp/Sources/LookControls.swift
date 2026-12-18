import SwiftUI

/// A button drawn in the look: the look's cut-corner shape, body face, and (for Cyberpunk) upper
/// case with letter spacing. Every button of the app uses it, so a new look changes them all.
struct LookButtonStyle: ButtonStyle {
    enum Kind {
        /// Filled with the accent colour: the main action.
        case primary
        /// The panel fill with a border: every other control.
        case secondary
        /// Text only, muted (the "Songs" back button).
        case ghost
    }

    var kind: Kind = .secondary
    /// Minimum height and width. The default is the iPad's minimum finger target.
    var height: Double = Theme.minimumTouchTarget
    /// Highlights a control whose dropdown is open: accent text and border.
    var isOpen = false

    func makeBody(configuration: Configuration) -> some View {
        let look = Theme.look
        configuration.label
            .font(look.body(15))
            .tracking(look.uppercaseLabels ? look.labelTracking : 0)
            .textCase(look.uppercaseLabels ? .uppercase : nil)
            .lineLimit(1)
            .padding(.horizontal, kind == .ghost ? 6 : 14)
            .frame(minWidth: height, minHeight: height)
            .foregroundStyle(foreground(look))
            .background {
                if kind != .ghost {
                    CutCornerShape().fill(kind == .primary ? look.accent : look.panel)
                }
            }
            .overlay {
                if kind == .secondary {
                    CutCornerShape().strokeBorder(isOpen ? look.accent : look.panelBorder, lineWidth: 1)
                }
            }
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(Rectangle())
    }

    private func foreground(_ look: Look) -> Color {
        switch kind {
        case .primary: return look.onAccent
        case .secondary: return isOpen ? look.accent : look.text
        case .ghost: return look.mutedText
        }
    }
}

/// Text with the look's offset edge in the two hand colours (the "glitch" title). With a look that
/// has no glitch title it is the plain text.
/// VoiceOver and the UI tests read `text` as written, whatever case it is drawn in.
struct GlitchText: View {
    let text: String
    let font: Font
    /// How far the coloured edges sit left and right of the text, in points.
    var offset: Double = 2

    var body: some View {
        let look = Theme.look
        let shown = look.uppercaseLabels ? text.uppercased() : text
        ZStack {
            if look.glitchTitle {
                Text(shown).foregroundStyle(look.leftHand.opacity(0.9)).offset(x: offset)
                Text(shown).foregroundStyle(look.rightHand.opacity(0.85)).offset(x: -offset)
            }
            Text(shown).foregroundStyle(look.text)
        }
        .font(font)
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
        .accessibilityAddTraits(.isStaticText)
    }
}
