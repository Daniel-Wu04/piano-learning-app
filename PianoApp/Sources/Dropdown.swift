import SwiftUI

/// The dropdowns of the practice screen's top bar. At most one is open at a time; which one is
/// `@State` of `PracticeView`, never of the model.
enum BarDropdown: String, CaseIterable, Sendable {
    /// The speed popover under the speed box.
    case speed
    /// The way to play.
    case mode
    /// Which hand plays.
    case hands
    /// The Practice panel: loop, rewind, note letters, finger numbers.
    case practice
}

/// Sizes and colours of the top bar and its dropdowns that the look does not have.
enum TopBarStyle {
    /// Height of the bar.
    static let height = 60.0
    /// Gap between the bar's controls.
    static let spacing = 10.0
    /// A dropdown's box starts this far below the top of its button (44 pt button, 10 pt gap).
    static let menuOffset = 54.0
    /// Height of an option in a dropdown.
    static let optionHeight = 44.0
    /// Height of a row of the Practice panel.
    static let rowHeight = 48.0
    /// A disabled control is drawn at this opacity.
    static let disabledOpacity = 0.35
    /// The dark shadow under an open dropdown (the mockup's `0 18px 44px rgba(0,0,0,.65)`).
    static let menuShadow = Color(hex: 0x000000).opacity(0.65)
    static let menuShadowRadius = 22.0
    static let menuShadowY = 18.0
    /// Size of a dropdown heading.
    static let headingSize = 12.0
    /// Text size on the way-to-play and hands buttons: the mockup's 14 pt (other buttons are 15 pt).
    /// At 15 pt, with the way-to-play button as wide as "PLAY IN TIME", the bar no longer fits 1180 pt.
    static let dropdownTextSize = 14.0
    /// `LookButtonStyle` pads a ghost button 6 pt and the others 14 pt; a ghost option adds the
    /// difference so its text lines up with a selected (primary) option's.
    static let ghostPaddingDifference = 8.0
}

/// The box of an open dropdown: `menuBackground` fill, a 1 pt `accent` border, cut corners and a
/// dark shadow, with the heading in `mutedText`, 12 pt, upper case. A tap anywhere on the box
/// stays in it: it never reaches the screen underneath.
struct DropdownBox<Content: View>: View {
    let heading: String
    /// Fixed width; nil sizes the box to its content.
    var width: CGFloat?
    var padding = EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8)
    @ViewBuilder let content: Content

    var body: some View {
        let look = Theme.look
        VStack(alignment: .leading, spacing: 2) {
            Text(look.label(heading))
                .font(look.body(TopBarStyle.headingSize))
                .tracking(look.labelTracking)
                .foregroundStyle(look.mutedText)
                .lineLimit(1)
                .padding(EdgeInsets(top: 4, leading: 12, bottom: 6, trailing: 12))
                .accessibilityLabel(heading)
                .accessibilityAddTraits(.isHeader)
            content
        }
        .padding(padding)
        .frame(width: width)
        .background {
            CutCornerShape()
                .fill(look.menuBackground)
                .shadow(color: TopBarStyle.menuShadow, radius: TopBarStyle.menuShadowRadius, y: TopBarStyle.menuShadowY)
                // Swallows taps between the options, so they do not close the dropdown.
                .onTapGesture {}
        }
        .overlay {
            CutCornerShape().strokeBorder(look.accent, lineWidth: 1)
        }
        .accessibilityElement(children: .contain)
    }
}

/// One option of a dropdown: 44 pt tall, the chosen one filled with `accent` and written in
/// `onAccent`, the others in `text`.
struct DropdownOption: View {
    let label: String
    let identifier: String
    let isChosen: Bool
    let action: () -> Void

    var body: some View {
        let look = Theme.look
        Button(action: action) {
            Text(label)
                .foregroundStyle(isChosen ? look.onAccent : look.text)
                .padding(.leading, isChosen ? 0 : TopBarStyle.ghostPaddingDifference)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(LookButtonStyle(kind: isChosen ? .primary : .ghost, height: TopBarStyle.optionHeight))
        .accessibilityLabel(label)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }
}

/// The label of a small dropdown button inside the Practice panel ("OFF ⌄"): a 36 pt tall
/// cut-corner box. Its button keeps the 44 pt touch target around it.
struct SmallDropdownLabel: View {
    let text: String
    let isOpen: Bool
    /// Height of the drawn box.
    static let boxHeight = 36.0

    var body: some View {
        let look = Theme.look
        HStack(spacing: 8) {
            Text(text)
            DropdownChevron(isOpen: isOpen)
        }
        .foregroundStyle(isOpen ? look.accent : look.text)
        .padding(.horizontal, 12)
        .frame(height: Self.boxHeight)
        .background { CutCornerShape().fill(look.panel) }
        .overlay { CutCornerShape().strokeBorder(isOpen ? look.accent : look.panelBorder, lineWidth: 1) }
    }
}

/// The down chevron of a dropdown button, turned up while its dropdown is open.
struct DropdownChevron: View {
    let isOpen: Bool
    static let size = 12.0

    var body: some View {
        DropdownChevronShape()
            .stroke(style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            .frame(width: Self.size, height: Self.size)
            .rotationEffect(.degrees(isOpen ? 180 : 0))
            .accessibilityHidden(true)
    }
}

/// A "⌄" in a 12 x 12 box (the mockup's `M2.5 4.5 6 8l3.5-3.5`).
struct DropdownChevronShape: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 12
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + 2.5 * s, y: rect.minY + 4.5 * s))
        path.addLine(to: CGPoint(x: rect.minX + 6 * s, y: rect.minY + 8 * s))
        path.addLine(to: CGPoint(x: rect.minX + 9.5 * s, y: rect.minY + 4.5 * s))
        return path
    }
}

/// Lays out its content at the content's own size, but never narrower than the width it is offered.
/// A dropdown menu sits in an overlay of its button, which offers the button's size: the menu is
/// then at least as wide as its button (the mockup's `min-width: 100%`).
struct AtLeastOfferedWidth: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let ideal = content.sizeThatFits(.unspecified)
        return CGSize(width: max(ideal.width, proposal.width ?? 0), height: ideal.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}
