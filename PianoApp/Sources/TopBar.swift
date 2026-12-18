import SwiftUI
import PianoCore

/// The practice screen's top bar: one row, 60 pt tall. From the left: back ("Songs"), the song
/// (title, then artist and status), restart, play/pause and the speed box, the Keys / Sheet
/// switch, the way to play, the hands, the Practice settings and the piano dot. The dropdowns
/// open under their buttons; which one is open belongs to `PracticeView` (`open`).
///
/// The bar's own body reads only choices, which change when the player changes something. What
/// changes on every frame while the song runs (the status text, and whether the song is finished,
/// which disables play/pause) is read by small leaf views (`StatusText`, `PlayPauseButton`), so the
/// controls are not built again while the song runs: a control built again every frame loses taps
/// (segmented pickers lost about 1 tap in 6).
struct TopBar: View {
    /// How many times a screen made this bar or ran its body, for the UI tests (`controlsBuilt` in
    /// the test state). It must not move while the song runs.
    private(set) static var builds = 0

    /// Width of the song block. Fixed, so nothing to its right moves when the status text changes;
    /// a longer title is cut with an ellipsis.
    static let songWidth = 250.0
    /// Height of the drawn part of a side of the Keys / Sheet switch (its button is 44 pt tall).
    private static let switchFillHeight = 36.0
    /// Cut of the filled side of the Keys / Sheet switch.
    private static let switchFillCut = 6.0
    /// How far the filled side reaches past its text's padding, towards the switch's edge.
    private static let switchFillOutset = 3.0
    /// Size of the icons in the icon buttons (with `LookButtonStyle`'s padding, a 44 pt button).
    static let iconSize = 16.0

    let model: PracticeModel
    let piano: PianoConnection
    @Binding var open: BarDropdown?
    @Environment(\.dismiss) private var dismiss

    init(model: PracticeModel, piano: PianoConnection, open: Binding<BarDropdown?>) {
        self.model = model
        self.piano = piano
        _open = open
        Self.builds += 1
    }

    var body: some View {
        Self.builds += 1
        return HStack(spacing: TopBarStyle.spacing) {
            backButton

            SongBlock(model: model)
                .frame(width: Self.songWidth, alignment: .leading)

            Spacer(minLength: 0)

            HStack(spacing: 8) {
                restartButton
                PlayPauseButton(model: model, closeDropdown: closeDropdown)
                SpeedBox(model: model, open: $open)
            }

            Spacer(minLength: 0)

            displaySwitch
            modeDropdown
            handsDropdown
            practiceButton

            PianoStatusPill(piano: piano, compact: true)
        }
        .padding(.horizontal, 16)
        .frame(height: TopBarStyle.height)
        .background {
            // A tap on the bar's empty space closes an open dropdown.
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(perform: closeDropdown)
        }
    }

    private func closeDropdown() {
        open = nil
    }

    /// Opens `dropdown`, closing any other; closes it when it is already open.
    private func toggle(_ dropdown: BarDropdown) {
        open = open == dropdown ? nil : dropdown
    }

    // MARK: Left

    private var backButton: some View {
        Button {
            dismiss()
        } label: {
            HStack(spacing: 4) {
                BackChevronShape()
                    .stroke(style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                    .frame(width: 7, height: 11)
                Text("Songs")
            }
        }
        .buttonStyle(LookButtonStyle(kind: .ghost))
        .fixedSize()
        .accessibilityLabel("Songs")
        .accessibilityIdentifier("back")
    }

    // MARK: Transport

    private var restartButton: some View {
        Button {
            closeDropdown()
            model.restart()
        } label: {
            RestartIconShape()
                .stroke(style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                .frame(width: Self.iconSize, height: Self.iconSize)
        }
        .buttonStyle(LookButtonStyle(kind: .secondary))
        .accessibilityLabel("Restart")
        .accessibilityIdentifier("restart")
    }

    // MARK: Keys / Sheet

    /// Two buttons in one cut-corner box; the chosen side is filled with the accent colour.
    private var displaySwitch: some View {
        let look = Theme.look
        return HStack(spacing: 0) {
            ForEach(NotesDisplay.choices, id: \.name) { display in
                displaySide(display)
            }
        }
        .fixedSize()
        .background { CutCornerShape().fill(look.panel) }
        .overlay { CutCornerShape().strokeBorder(look.panelBorder, lineWidth: 1) }
        .disabled(!model.hasSheet)
        .opacity(model.hasSheet ? 1 : TopBarStyle.disabledOpacity)
    }

    private func displaySide(_ display: NotesDisplay) -> some View {
        let look = Theme.look
        let isChosen = model.display == display
        return Button {
            closeDropdown()
            model.setDisplay(display)
        } label: {
            Text(display.label)
                .foregroundStyle(isChosen ? look.onAccent : look.mutedText)
                // With the ghost style's 6 pt, the text sits 14 pt from the side's edge.
                .padding(.horizontal, TopBarStyle.ghostPaddingDifference)
                .frame(height: Self.switchFillHeight)
                .background {
                    if isChosen {
                        CutCornerShape(cut: Self.switchFillCut)
                            .fill(look.accent)
                            .padding(.horizontal, -Self.switchFillOutset)
                    }
                }
        }
        .buttonStyle(LookButtonStyle(kind: .ghost))
        .accessibilityLabel(display.label)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
        .accessibilityIdentifier("display-\(display.name)")
    }

    // MARK: Dropdowns

    private var modeDropdown: some View {
        dropdownButton(.mode, identifier: "mode-picker", current: model.mode.label, all: PlayMode.choices.map(\.label))
            .overlay(alignment: .topTrailing) {
                if open == .mode {
                    AtLeastOfferedWidth {
                        DropdownBox(heading: "Way to play") {
                            ForEach(PlayMode.choices, id: \.name) { mode in
                                DropdownOption(label: mode.label, identifier: "mode-\(mode.name)", isChosen: model.mode == mode) {
                                    model.setMode(mode)
                                    closeDropdown()
                                }
                            }
                        }
                    }
                    .offset(y: TopBarStyle.menuOffset)
                }
            }
    }

    private var handsDropdown: some View {
        dropdownButton(.hands, identifier: "hands-picker", current: model.hands.label, all: HandSelection.choices.map(\.label))
            .overlay(alignment: .topTrailing) {
                if open == .hands {
                    AtLeastOfferedWidth {
                        DropdownBox(heading: "Hands") {
                            ForEach(HandSelection.choices, id: \.name) { hands in
                                DropdownOption(label: hands.label, identifier: "hands-\(hands.name)", isChosen: model.hands == hands) {
                                    model.setHands(hands)
                                    closeDropdown()
                                }
                            }
                        }
                    }
                    .offset(y: TopBarStyle.menuOffset)
                }
            }
    }

    /// A dropdown button showing `current` and a chevron. Its width is that of the longest of
    /// `all`, whichever is shown, so the controls around it never move.
    private func dropdownButton(_ dropdown: BarDropdown, identifier: String, current: String, all: [String]) -> some View {
        let isOpen = open == dropdown
        return Button {
            toggle(dropdown)
        } label: {
            HStack(spacing: 8) {
                ZStack(alignment: .leading) {
                    ForEach(all, id: \.self) { label in
                        Text(label).hidden()
                    }
                    Text(current)
                }
                DropdownChevron(isOpen: isOpen)
            }
            .font(Theme.look.body(TopBarStyle.dropdownTextSize))
        }
        .buttonStyle(LookButtonStyle(isOpen: isOpen))
        .fixedSize()
        .accessibilityLabel(current)
        .accessibilityIdentifier(identifier)
    }

    private var practiceButton: some View {
        Button {
            toggle(.practice)
        } label: {
            SlidersIconShape()
                .stroke(style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                .frame(width: Self.iconSize, height: Self.iconSize)
        }
        .buttonStyle(LookButtonStyle(isOpen: open == .practice))
        .accessibilityLabel("Practice settings")
        .accessibilityIdentifier("practice-menu")
        .overlay(alignment: .topTrailing) {
            if open == .practice {
                PracticePanel(model: model)
                    .fixedSize()
                    .offset(y: TopBarStyle.menuOffset)
            }
        }
    }
}

// MARK: - Leaf views

/// The title, and under it the artist and the status text.
private struct SongBlock: View {
    let model: PracticeModel

    var body: some View {
        let look = Theme.look
        let artist = model.song.artist
        VStack(alignment: .leading, spacing: 1) {
            GlitchText(text: model.song.title, font: look.display(20))
                .accessibilityIdentifier("song-title")
            HStack(spacing: 0) {
                if !artist.isEmpty {
                    Text(look.label(artist) + " · ")
                        .accessibilityLabel(artist)
                }
                StatusText(model: model)
            }
            .font(look.body(13))
            .tracking(look.labelTracking)
            .foregroundStyle(look.mutedText)
            .lineLimit(1)
        }
    }
}

/// The status text ("Playing", "Waiting for you", ...). It changes every frame while the song
/// runs, so it is its own view: only this text is drawn again.
private struct StatusText: View {
    let model: PracticeModel

    var body: some View {
        let status = model.statusText
        Text(Theme.look.label(status))
            .accessibilityLabel(status)
            .accessibilityIdentifier("status")
    }
}

/// Play / pause. Its own view because it reads whether the song is finished (then it is disabled),
/// which comes from the session that changes every frame.
private struct PlayPauseButton: View {
    let model: PracticeModel
    let closeDropdown: () -> Void

    var body: some View {
        let isFinished = model.session.isFinished
        let isPlaying = model.isPlaying
        Button {
            closeDropdown()
            model.togglePlaying()
        } label: {
            PlayPauseIconShape(isPlaying: isPlaying)
                .fill()
                .frame(width: TopBar.iconSize, height: TopBar.iconSize)
        }
        .buttonStyle(LookButtonStyle(kind: .primary))
        .disabled(isFinished)
        .opacity(isFinished ? TopBarStyle.disabledOpacity : 1)
        .accessibilityLabel(isPlaying ? "Pause" : "Play")
        .accessibilityIdentifier("play-pause")
    }
}

// MARK: - Icons (drawn from the mockup's SVG paths, scaled to their frame)

/// "‹" in a 7 x 11 box.
private struct BackChevronShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        return path
    }
}

/// An open circle with an arrow head at its upper left (the mockup's 18 x 18
/// `M3.5 9a5.5 5.5 0 1 0 1.8-4.1M3 2.5v3h3`).
private struct RestartIconShape: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 18
        func point(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: rect.minX + x * s, y: rect.minY + y * s) }
        var path = Path()
        path.move(to: point(3.5, 9))
        // From the left, down and round to the upper left: the long way, angles decreasing.
        path.addArc(center: point(9, 9), radius: 5.5 * s, startAngle: .degrees(180), endAngle: .degrees(-132), clockwise: true)
        path.move(to: point(3, 2.5))
        path.addLine(to: point(3, 5.5))
        path.addLine(to: point(6, 5.5))
        return path
    }
}

/// Two bars (pause) or a triangle (play) in a 16 x 16 box.
private struct PlayPauseIconShape: Shape {
    let isPlaying: Bool

    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 16
        func point(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: rect.minX + x * s, y: rect.minY + y * s) }
        var path = Path()
        if isPlaying {
            path.addRect(CGRect(origin: point(3, 2), size: CGSize(width: 4 * s, height: 12 * s)))
            path.addRect(CGRect(origin: point(9, 2), size: CGSize(width: 4 * s, height: 12 * s)))
        } else {
            path.move(to: point(4, 2))
            path.addLine(to: point(14, 8))
            path.addLine(to: point(4, 14))
            path.closeSubpath()
        }
        return path
    }
}

/// Two slider lines with knobs (the mockup's 20 x 20 Practice settings icon).
private struct SlidersIconShape: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 20
        func point(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: rect.minX + x * s, y: rect.minY + y * s) }
        var path = Path()
        for (from, to) in [((3.0, 6.0), (10.0, 6.0)), ((14.0, 6.0), (17.0, 6.0)), ((3.0, 14.0), (6.0, 14.0)), ((10.0, 14.0), (17.0, 14.0))] {
            path.move(to: point(from.0, from.1))
            path.addLine(to: point(to.0, to.1))
        }
        path.addEllipse(in: CGRect(origin: point(10, 4), size: CGSize(width: 4 * s, height: 4 * s)))
        path.addEllipse(in: CGRect(origin: point(6, 12), size: CGSize(width: 4 * s, height: 4 * s)))
        return path
    }
}
