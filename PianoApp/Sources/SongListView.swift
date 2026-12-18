import SwiftUI
import PianoCore

/// Every song found in the bundle, as a grid of cards. A file that failed to load is listed greyed
/// out with the error text and cannot be opened.
struct SongListView: View {
    let entries: [LibraryEntry]
    let options: LaunchOptions
    @State private var path: [String]
    @Environment(PianoConnection.self) private var piano
    /// The app's microphone; nil when this launch has none.
    @Environment(MicInput.self) private var microphone: MicInput?

    private static let columns = Array(repeating: GridItem(.flexible(), spacing: 24), count: 3)

    init(entries: [LibraryEntry], options: LaunchOptions) {
        self.entries = entries
        self.options = options
        // `-song <id>` opens that song straight away.
        let opened = options.song.flatMap { id in entries.first { $0.id == id && $0.isPlayable }?.id }
        _path = State(initialValue: opened.map { [$0] } ?? [])
    }

    var body: some View {
        let look = Theme.look
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    header(look)
                    LazyVGrid(columns: Self.columns, spacing: 24) {
                        ForEach(entries) { entry in
                            SongCard(entry: entry) { path.append(entry.id) }
                        }
                    }
                }
                .padding(.horizontal, 40)
                .padding(.vertical, 34)
            }
            .background(look.background.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: String.self) { id in
                if let song = entries.first(where: { $0.id == id })?.song {
                    PracticeView(song: song, songID: id, options: options, piano: piano, microphone: microphone)
                }
            }
        }
    }

    private func header(_ look: Look) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                GlitchText(text: "Your songs", font: look.display(44), offset: 3)
                Text("Each cover is drawn from the song's own notes.")
                    .font(look.body(16))
                    .foregroundStyle(look.mutedText)
            }
            Spacer(minLength: 16)
            PianoStatusPill(piano: piano)
        }
    }
}

/// One song: its cover drawn from its notes, then title, artist, length and a "Play" tag. A song
/// that loaded is one button; one that failed is the same card dimmed, with the error, and cannot
/// be opened.
private struct SongCard: View {
    let entry: LibraryEntry
    let open: () -> Void

    /// Short enough that two rows of cards fit under the header on a 1180 x 820 screen, with the
    /// status bar's inset on top (measured: 170 pt left the second row cut off at the bottom).
    private static let coverHeight = 130.0

    var body: some View {
        if let song = entry.song {
            Button(action: open) {
                card(cover: SongCover(song: song), song: song)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(entry.artist.isEmpty ? entry.title : "\(entry.title), \(entry.artist)")
            .accessibilityIdentifier("song-\(entry.id)")
        } else {
            card(cover: Color.clear, song: nil)
                .opacity(0.5)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("song-\(entry.id)")
        }
    }

    private func card(cover: some View, song: Song?) -> some View {
        let look = Theme.look
        return VStack(alignment: .leading, spacing: 0) {
            cover
                .frame(height: Self.coverHeight)
                .frame(maxWidth: .infinity)
            VStack(alignment: .leading, spacing: 6) {
                Text(entry.title)
                    .font(look.display(20))
                    .foregroundStyle(look.text)
                    .lineLimit(2)
                if !entry.artist.isEmpty {
                    Text(look.label(entry.artist))
                        .font(look.body(15))
                        .tracking(look.uppercaseLabels ? look.labelTracking : 0)
                        .foregroundStyle(look.mutedText)
                        .lineLimit(1)
                }
                if let song {
                    Text("\(song.notes.count) notes · \(Self.duration(song.endTime))")
                        .font(look.body(13))
                        .monospacedDigit()
                        .foregroundStyle(look.mutedText)
                        .padding(.top, 4)
                    playTag(look)
                        .padding(.top, 10)
                } else if let errorText = entry.errorText {
                    Text("Could not load: \(errorText)")
                        .font(look.body(13))
                        .foregroundStyle(look.mutedText)
                        .lineLimit(3)
                        .padding(.top, 4)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(look.panel, in: CutCornerShape())
        .overlay(CutCornerShape().strokeBorder(look.panelBorder, lineWidth: 1))
        .clipShape(CutCornerShape())
        .contentShape(CutCornerShape())
    }

    /// The "Play" tag: drawn like a primary button, but only decoration (the whole card is the button).
    private func playTag(_ look: Look) -> some View {
        Text(look.label("Play"))
            .font(look.body(15, bold: true))
            .tracking(look.uppercaseLabels ? look.labelTracking : 0)
            .foregroundStyle(look.onAccent)
            .padding(.vertical, 9)
            .padding(.horizontal, 20)
            .background(look.accent, in: CutCornerShape())
    }

    /// "2:57": the song's length as minutes and seconds.
    private static func duration(_ seconds: Double) -> String {
        let total = Int(max(seconds, 0).rounded())
        return "\(total / 60):" + String(format: "%02d", total % 60)
    }
}

/// Whether the piano is connected: a glowing dot and the piano's name, or a muted dot and "No
/// piano" or "MIDI unavailable". Shown on the song list and, as the dot alone, in the practice top bar.
/// While the microphone listens (and no piano is connected) a microphone takes the dot's place.
struct PianoStatusPill: View {
    let piano: PianoConnection
    /// Only the dot (the practice top bar): the text is still read out by VoiceOver.
    var compact = false
    /// The app's microphone; nil when this launch has none.
    @Environment(MicInput.self) private var microphone: MicInput?

    /// Height of the microphone symbol in the compact pill: it stays inside the 28 x 44 pt frame.
    private static let compactMicSize = 16.0

    var body: some View {
        let look = Theme.look
        let micListening = microphone?.state == .listening && !piano.isConnected
        Group {
            if compact {
                // 28 pt wide: the practice top bar is laid out to the point for a dot this wide, and
                // a wider one pushes the whole screen past the iPad's 1180 pt.
                indicator(look, size: 12, micSize: Self.compactMicSize, micListening: micListening)
                    .frame(width: 28, height: 44)
            } else {
                HStack(spacing: 8) {
                    indicator(look, size: 10, micSize: 10, micListening: micListening)
                    Text(look.label(piano.statusText))
                        .font(look.body(13))
                        .foregroundStyle(look.mutedText)
                        .lineLimit(1)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(look.panel, in: CutCornerShape(cut: 6))
                .overlay(CutCornerShape(cut: 6).strokeBorder(look.panelBorder, lineWidth: 1))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(micListening ? "Microphone listening" : piano.statusText)
        .accessibilityIdentifier("piano-status")
    }

    /// The dot, or the microphone symbol in a fixed `micSize` frame (never larger than the frame
    /// around it), so the pill keeps its size.
    @ViewBuilder
    private func indicator(_ look: Look, size: Double, micSize: Double, micListening: Bool) -> some View {
        if micListening {
            Image(systemName: "mic.fill")
                .resizable()
                .scaledToFit()
                .foregroundStyle(look.connected)
                .frame(width: micSize, height: micSize)
                .shadow(color: look.connected, radius: 5)
        } else {
            dot(look, size: size)
        }
    }

    private func dot(_ look: Look, size: Double) -> some View {
        Circle()
            .fill(piano.isConnected ? look.connected : look.mutedText)
            .frame(width: size, height: size)
            .shadow(color: look.connected.opacity(piano.isConnected ? 1 : 0), radius: 5)
    }
}
