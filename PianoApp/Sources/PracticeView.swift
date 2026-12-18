import SwiftUI
import PianoCore

/// The practice screen. From the top: the top bar (back, the song, transport, Keys / Sheet, the way
/// to play, the hands, the Practice settings, the piano dot); the progress strip; then falling notes
/// or sheet music (70 percent of what is left) and the keyboard (30 percent). The summary card sits
/// over the top area. An open dropdown of the bar hangs over everything below the bar.
struct PracticeView: View {
    @State private var model: PracticeModel
    /// The open dropdown of the top bar, if any (`-open` sets it at launch).
    @State private var openDropdown: BarDropdown?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    private let piano: PianoConnection
    /// `-uitest`: show the `test-state` element.
    private let showsTestState: Bool
    /// Space below the keyboard, in place of the window's bottom safe-area inset.
    private static let bottomMargin = 20.0
    /// Space left and right of the progress strip.
    private static let stripMargin = 18.0

    /// The piano is both where the app's notes go and a second source of key presses; the
    /// microphone (nil when this launch has none) is a third, while no piano is connected.
    /// `songID` is the song's file name without `.json`; the choices are remembered under it.
    init(song: Song, songID: String, options: LaunchOptions, piano: PianoConnection, microphone: MicInput?) {
        self.piano = piano
        self.showsTestState = options.uitest
        _model = State(initialValue: PracticeModel(
            song: song,
            songID: songID,
            sheet: SongLibrary.sheetFiles(forSongID: songID),
            options: options,
            output: piano,
            pianoInput: piano,
            microphone: microphone,
            pianoIsConnected: { piano.isConnected }
        ))
        _openDropdown = State(initialValue: options.open.flatMap { BarDropdown(rawValue: $0) })
    }

    var body: some View {
        VStack(spacing: 0) {
            TopBar(model: model, piano: piano, open: $openDropdown)
                // Drawn above what follows, so an open dropdown lies over the strip, the notes
                // and the keyboard, and takes the touches inside it.
                .zIndex(1)
            VStack(spacing: 0) {
                ProgressStrip(model: model)
                    .padding(.horizontal, Self.stripMargin)
                GeometryReader { geometry in
                    VStack(spacing: 0) {
                        notesArea
                            .frame(height: geometry.size.height * Theme.fallingShare)
                            .overlay { summaryCard }
                            .overlay { CountdownOverlay(model: model) }
                            .overlay { StartOverlay(model: model) }
                        KeyboardView(model: model)
                            .frame(height: geometry.size.height * (1 - Theme.fallingShare))
                    }
                }
            }
            .overlay {
                if openDropdown != nil {
                    // Down to the screen's bottom edge, the margin below the keyboard included.
                    DropdownDismissLayer { openDropdown = nil }
                        .padding(.bottom, -Self.bottomMargin)
                }
            }
        }
        // iPadOS changes this window's top and bottom safe-area insets with how the device was held
        // when it turned this landscape-only app (measured: top 0 or 10 pt, bottom 20 or 10 pt), which
        // moved the whole screen between launches. So the screen ignores them and keeps the margins the
        // device gives when held in landscape: none at the top (the status bar is hidden here) and
        // 20 pt at the bottom, clear of the home indicator.
        .padding(.bottom, Self.bottomMargin)
        .ignoresSafeArea(.container, edges: [.top, .bottom])
        .overlay(alignment: .topLeading) {
            if showsTestState {
                TestStateElement(model: model)
            }
        }
        .overlay {
            if Theme.look.scanlines {
                Scanlines()
            }
        }
        .background(Theme.look.background.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .statusBarHidden(true)
        .onAppear { model.start() }
        .onDisappear { model.stop() }
        // Leaving the app pauses the song and stops the microphone; coming back lets it listen again.
        // Not `.inactive`: Control Centre and system alerts make the scene inactive for a moment, and
        // that must change nothing.
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                model.pauseForBackground()
                model.setInForeground(false)
            case .active:
                model.setInForeground(true)
            default:
                break
            }
        }
    }

    /// The falling notes or the sheet music. The sheet view is made the first time it is chosen
    /// and stays (hidden) while the keys are shown; the falling notes are drawn only when shown.
    private var notesArea: some View {
        ZStack {
            if model.display == .keys {
                FallingNotesView(model: model, dimmedHands: model.dimmedHands)
            }
            if model.sheetRequested, let files = model.sheetFiles {
                SheetView(model: model, files: files)
            }
        }
    }

    @ViewBuilder
    private var summaryCard: some View {
        if let summary = model.finishedSummary {
            SummaryCard(
                title: model.song.title,
                mode: model.finishedMode ?? model.mode,
                summary: summary,
                playAgain: { model.restart() },
                backToSongs: { dismiss() },
                worstBars: model.worstBars,
                loopBar: { model.loopWorstBar($0) }
            )
        }
    }
}

/// While a dropdown is open: an invisible layer over the strip, the notes and the keyboard. A tap
/// on it closes the dropdown and does nothing else (no drag of the notes, no key press, no jump of
/// the progress strip).
private struct DropdownDismissLayer: View {
    let close: () -> Void

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .onTapGesture(perform: close)
            .accessibilityHidden(true)
    }
}

/// Faint horizontal scanlines over the whole screen (`Theme.look.scanlines`): a 1 pt line of white
/// at 3 % every 3 pt. It reads nothing that changes and never animates, so it is drawn once.
private struct Scanlines: View {
    private static let color = Color(hex: 0xFFFFFF).opacity(0.03)
    private static let period = 3.0
    private static let lineHeight = 1.0

    var body: some View {
        Canvas { context, size in
            var lines = Path()
            var y = 0.0
            while y < size.height {
                lines.addRect(CGRect(x: 0, y: y, width: size.width, height: Self.lineHeight))
                y += Self.period
            }
            context.fill(lines, with: .color(Self.color))
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// `-uitest` only: an element nobody sees, whose accessibility value is `PracticeModel.testStateLine`
/// plus `controlsBuilt` (`TopBar.builds`). The UI tests read it to check what the screen's
/// controls did.
private struct TestStateElement: View {
    let model: PracticeModel

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .allowsHitTesting(false)
            .accessibilityElement()
            .accessibilityLabel("Test state")
            .accessibilityValue(model.testStateLine + " controlsBuilt=\(TopBar.builds)")
            .accessibilityIdentifier("test-state")
    }
}
