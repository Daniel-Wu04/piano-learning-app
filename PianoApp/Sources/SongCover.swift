import SwiftUI
import PianoCore

/// The picture on a song card, drawn from the song's own notes: the song cut into three rows of
/// equal time, one small glowing bar per note (right hand blue, left hand purple), higher notes
/// higher in their row.
struct SongCover: View {
    let song: Song

    /// The cover's own dark fill: darker than the card's panel.
    private static let fill = Color(hex: 0x0A0716)
    private static let rows = 3
    private static let barHeight = 2.5

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Self.fill))
            let bars = Self.bars(of: song, in: size)
            guard !bars.isEmpty else { return }

            // The glow: every bar 2 pt larger on each side, in one layer so the blur is applied
            // once to the whole group, then the layer is composited at 35 %.
            var glow = context
            glow.opacity = 0.35
            glow.drawLayer { layer in
                layer.addFilter(.blur(radius: 3))
                for bar in bars {
                    layer.fill(
                        Path(roundedRect: bar.rect.insetBy(dx: -2, dy: -2), cornerRadius: Self.barHeight / 2 + 2),
                        with: .color(bar.color)
                    )
                }
            }
            for bar in bars {
                context.fill(Path(roundedRect: bar.rect, cornerRadius: Self.barHeight / 2), with: .color(bar.color))
            }
        }
    }

    private struct Bar {
        let rect: CGRect
        let color: Color
    }

    /// One bar per note. A song with no notes (or no length) has none.
    private static func bars(of song: Song, in size: CGSize) -> [Bar] {
        guard let lowest = song.notes.map(\.midi).min(),
              let highest = song.notes.map(\.midi).max(),
              song.endTime > 0 else { return [] }
        let look = Theme.look
        let per = song.endTime / Double(rows)
        let band = size.height / Double(rows)
        return song.notes.map { note in
            let row = min(max(Int((note.start / per).rounded(.down)), 0), rows - 1)
            let x = (note.start - Double(row) * per) / per * size.width
            let width = max(note.dur / per * size.width, 3)
            let p = highest == lowest ? 0.5 : Double(note.midi - lowest) / Double(highest - lowest)
            let y = Double(row) * band + band * 0.9 - p * band * 0.8
            return Bar(rect: CGRect(x: x, y: y, width: width, height: barHeight), color: look.hand(note.hand))
        }
    }
}
