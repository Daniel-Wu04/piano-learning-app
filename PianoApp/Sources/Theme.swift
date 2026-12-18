import SwiftUI
import PianoCore

/// What a right key landing looks like.
enum HitEffectStyle: Sendable {
    /// Electric streaks and thin glitch bars (Cyberpunk).
    case sparks
}

/// One look of the app: every colour, font and shape the views draw with.
/// Views read `Theme.look`. Adding a look later means adding one more `Look` value and a way to
/// choose it; the views do not change.
struct Look: Sendable {
    let name: String

    // MARK: Surfaces and text
    /// Behind everything.
    let background: Color
    /// The notes area is a vertical gradient through these three (top, 65 % down, bottom).
    let stageTop: Color
    let stageMid: Color
    let stageBottom: Color
    /// Fill and border of buttons, dropdown buttons and switches.
    let panel: Color
    let panelBorder: Color
    /// Fill of an opened dropdown or panel.
    let menuBackground: Color
    let text: Color
    let mutedText: Color
    /// The selected state, the landing line, highlights.
    let accent: Color
    /// Text and icons on top of `accent`.
    let onAccent: Color
    let accent2: Color
    /// "Piano connected" dot.
    let connected: Color

    // MARK: Hands
    let rightHand: Color
    /// The shade for a note on a black key.
    let rightHandDark: Color
    /// Outline of a note, text on dark plates.
    let rightHandLight: Color
    let leftHand: Color
    let leftHandDark: Color
    let leftHandLight: Color
    /// Text drawn directly on a note.
    let noteInk: Color
    /// The dark plate behind a black-key note's label and behind a finger number.
    let labelPlate: Color

    // MARK: Notes area
    let gridLine: Color
    let barLine: Color
    let barNumber: Color
    let hitLine: Color
    let wrongKey: Color
    /// The right key at the wrong moment (early or late): the key's flash, its label, the strip's ticks.
    let offTime: Color
    let missedNote: Color

    // MARK: Keyboard
    let whiteKeyTop: Color
    let whiteKeyBottom: Color
    let blackKeyTop: Color
    let blackKeyBottom: Color
    let keyGap: Color
    let keyLabel: Color

    // MARK: Progress strip
    let progressTrack: Color
    let progressFillStart: Color
    let progressFillEnd: Color
    let progressTick: Color
    let loopTint: Color

    // MARK: Shape and type
    /// Size of the cut corner on buttons, panels, cards and notes. 0 means plain rectangles.
    let cornerCut: Double
    /// Corner radius where a shape is not cut.
    let cornerRadius: Double
    /// Labels on controls are upper case, with this letter spacing in points.
    let uppercaseLabels: Bool
    let labelTracking: Double
    /// PostScript names of the bundled fonts.
    let displayFontName: String
    let bodyFontName: String
    let bodyBoldFontName: String
    /// The song title is drawn with an offset edge in the two hand colours.
    let glitchTitle: Bool
    /// Faint horizontal scanlines over the whole screen.
    let scanlines: Bool
    let hitEffect: HitEffectStyle

    /// The display face (titles, big numbers).
    func display(_ size: Double) -> Font { .custom(displayFontName, size: size) }
    /// The body face (controls, labels, text on notes).
    func body(_ size: Double, bold: Bool = false) -> Font { .custom(bold ? bodyBoldFontName : bodyFontName, size: size) }
    /// A control label as this look writes it.
    func label(_ text: String) -> String { uppercaseLabels ? text.uppercased() : text }

    func hand(_ hand: Hand) -> Color { hand == .right ? rightHand : leftHand }
    func handDark(_ hand: Hand) -> Color { hand == .right ? rightHandDark : leftHandDark }
    func handLight(_ hand: Hand) -> Color { hand == .right ? rightHandLight : leftHandLight }
}

extension Look {
    /// Electric blue right hand, vivid purple left hand, yellow highlights, cut corners. Red is kept
    /// for wrong keys only.
    /// The values are those of the approved mockup.
    static let cyberpunk = Look(
        name: "Cyberpunk",
        background: Color(hex: 0x07060F),
        stageTop: Color(hex: 0x07060F),
        stageMid: Color(hex: 0x0D0820),
        stageBottom: Color(hex: 0x2B0A30),
        panel: Color(hex: 0x00B7FF).opacity(0.07),
        panelBorder: Color(hex: 0x00B7FF).opacity(0.4),
        menuBackground: Color(hex: 0x0B0A1A),
        text: Color(hex: 0xE6F7FF),
        mutedText: Color(hex: 0x8EA3C7),
        accent: Color(hex: 0xFCEE0A),
        onAccent: Color(hex: 0x0A0A0A),
        accent2: Color(hex: 0xA03CFF),
        connected: Color(hex: 0x3DFF8B),
        rightHand: Color(hex: 0x00B7FF),
        rightHandDark: Color(hex: 0x0A84FF),
        rightHandLight: Color(hex: 0xC4ECFF),
        leftHand: Color(hex: 0xA03CFF),
        leftHandDark: Color(hex: 0x7A22D6),
        leftHandLight: Color(hex: 0xE6CCFF),
        noteInk: Color(hex: 0x05060D),
        labelPlate: Color(hex: 0x05060D).opacity(0.95),
        gridLine: Color(hex: 0x00B7FF).opacity(0.08),
        barLine: Color(hex: 0xFCEE0A).opacity(0.3),
        barNumber: Color.white.opacity(0.5),
        hitLine: Color(hex: 0xFCEE0A),
        // Red means only "wrong": neither hand uses it.
        wrongKey: Color(hex: 0xFF2A3D),
        // Amber, clear of the yellow accent and of the red: reads on the pale white keys, the dark
        // black keys and the strip.
        offTime: Color(hex: 0xFF9A1F),
        missedNote: Color(hex: 0x6B5A7A),
        whiteKeyTop: Color(hex: 0xAAB2CC),
        whiteKeyBottom: Color(hex: 0xE9EDF7),
        blackKeyTop: Color(hex: 0x1B1830),
        blackKeyBottom: Color(hex: 0x05040B),
        keyGap: Color(hex: 0x07060F),
        keyLabel: Color(hex: 0x7C86B8),
        progressTrack: Color(hex: 0x00B7FF).opacity(0.12),
        progressFillStart: Color(hex: 0xA03CFF),
        progressFillEnd: Color(hex: 0xFCEE0A),
        progressTick: Color.white.opacity(0.35),
        loopTint: Color(hex: 0xFCEE0A),
        cornerCut: 9,
        cornerRadius: 0,
        uppercaseLabels: true,
        labelTracking: 1.2,
        displayFontName: "Orbitron-ExtraBold",
        bodyFontName: "Rajdhani-SemiBold",
        bodyBoldFontName: "Rajdhani-Bold",
        glitchTitle: true,
        scanlines: true,
        hitEffect: .sparks
    )
}

/// The look in use, plus the proportions that do not depend on it.
enum Theme {
    /// The look every view draws with. One exists today; a theme picker would choose among several.
    static let look = Look.cyberpunk

    /// Share of the screen below the top bar that the falling notes get; the keyboard gets the rest.
    static let fallingShare = 0.7
    /// A black key is this fraction of the keyboard height.
    static let blackKeyHeightRatio = 0.62
    /// Every control is at least this tall and wide: the iPad's minimum finger target.
    static let minimumTouchTarget = 44.0

    /// A note already hit is drawn at this opacity.
    static let hitNoteOpacity = 0.35
    /// A note of the hand the player is not practising (the app plays it) is drawn at this opacity.
    static let dimmedNoteOpacity = 0.4
    static let missedNoteOpacity = 0.6
    /// A key sounding because the app plays it is filled with its hand's colour at this opacity.
    static let autoLitOpacity = 0.55

    // The names the views used before looks existed. They read the current look, so a view that
    // has not moved to `Theme.look` yet still follows it.
    static var background: Color { look.background }
    static var wrongKey: Color { look.wrongKey }
    static var hitLine: Color { look.hitLine }
    static var guideLine: Color { look.gridLine }
    static var smallGreyText: Color { look.mutedText }
    static var whiteKey: Color { look.whiteKeyBottom }
    static var blackKey: Color { look.blackKeyBottom }
    static var keyGap: Color { look.keyGap }
    static var missedNote: Color { look.missedNote }
    static var progressTrack: Color { look.progressTrack }
    static var progressFill: Color { look.progressFillEnd }
    static var progressTick: Color { look.progressTick }
    static var loopTint: Color { look.loopTint }

    /// Colour of a note or a lit key: the hand's colour, in the darker shade on a black key.
    static func color(for hand: Hand, onBlackKey: Bool) -> Color {
        onBlackKey ? look.handDark(hand) : look.hand(hand)
    }
}

/// A rectangle with its top-left and bottom-right corners cut off: the look's signature shape.
/// With a cut of 0 it is a plain rectangle.
struct CutCornerShape: InsettableShape {
    var cut: Double = Theme.look.cornerCut
    var insetAmount: Double = 0

    func path(in rect: CGRect) -> Path {
        Path.cutCorner(in: rect.insetBy(dx: insetAmount, dy: insetAmount), cut: cut)
    }

    func inset(by amount: CGFloat) -> CutCornerShape {
        var shape = self
        shape.insetAmount += amount
        return shape
    }
}

extension Path {
    /// The cut-corner outline, for Canvas drawing. The cut never exceeds half of either side.
    static func cutCorner(in rect: CGRect, cut: Double) -> Path {
        let c = max(0, min(cut, rect.width / 2, rect.height / 2))
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + c, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - c))
        path.addLine(to: CGPoint(x: rect.maxX - c, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + c))
        path.closeSubpath()
        return path
    }
}

extension Color {
    /// A colour from 0...255 components.
    init(r: Double, g: Double, b: Double) {
        self.init(red: r / 255, green: g / 255, blue: b / 255)
    }

    /// A colour from a 24-bit number such as 0xFCEE0A.
    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}
