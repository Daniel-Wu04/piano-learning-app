import SwiftUI
import PianoCore

/// A thin strip over the whole song, from 0 to `song.endTime`: the part played so far, a tick at
/// every 4th bar line (bars 1, 5, 9 ...), and the loop as a tinted band. Tapping or dragging on it
/// jumps to that place in the song.
struct ProgressStrip: View {
    /// The strip's height.
    static let height = 14.0

    let model: PracticeModel

    var body: some View {
        let song = model.song
        let end = max(song.endTime, 0.001)
        let loop = model.session.settings.loop
        let slips = model.slips
        let drawing = ProgressDrawing(
            played: min(max(model.session.songTime / end, 0), 1),
            ticks: song.bars.enumerated().compactMap { index, time in
                index % 4 == 0 ? min(max(time / end, 0), 1) : nil
            },
            loop: loop.map { min(max($0.lowerBound / end, 0), 1)...min(max($0.upperBound / end, 0), 1) },
            offTimeMarks: slips.filter { $0.kind == .early || $0.kind == .late }.map { min(max($0.songTime / end, 0), 1) },
            mistakeMarks: slips.filter { $0.kind == .wrong || $0.kind == .missed }.map { min(max($0.songTime / end, 0), 1) }
        )
        GeometryReader { geometry in
            Canvas { context, size in
                drawing.draw(in: context, size: size)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard geometry.size.width > 0 else { return }
                        model.seek(toFraction: value.location.x / geometry.size.width)
                    }
            )
        }
        .frame(height: Self.height)
        .accessibilityElement()
        .accessibilityLabel("Song position")
        .accessibilityIdentifier("progress-strip")
    }
}

/// Draws one frame of the strip from plain values (all positions are fractions 0...1 of the width).
private struct ProgressDrawing {
    let played: Double
    let ticks: [Double]
    let loop: ClosedRange<Double>?
    /// Where the player was early or late (amber), and where a key was wrong or a note missed (red).
    var offTimeMarks: [Double] = []
    var mistakeMarks: [Double] = []

    /// A slip's mark: this wide, from this far inside the strip's top to as far inside its bottom.
    private static let markWidth = 2.0
    private static let markInset = 1.0

    func draw(in context: GraphicsContext, size: CGSize) {
        let look = Theme.look
        let trackHeight = 6.0
        let trackCorner = 3.0
        let track = CGRect(x: 0, y: (size.height - trackHeight) / 2, width: size.width, height: trackHeight)
        let trackPath = Path(roundedRect: track, cornerRadius: trackCorner)
        context.fill(trackPath, with: .color(look.progressTrack))

        if let loop {
            let band = CGRect(
                x: loop.lowerBound * size.width,
                y: 0,
                width: max((loop.upperBound - loop.lowerBound) * size.width, 2),
                height: size.height
            )
            context.fill(Path(band), with: .color(look.loopTint.opacity(0.35)))
        }

        // The played part: a gradient across its own width, clipped to the track's rounded ends.
        let playedWidth = played * size.width
        if playedWidth > 0 {
            var fill = context
            fill.clip(to: trackPath)
            fill.fill(
                Path(CGRect(x: 0, y: track.minY, width: playedWidth, height: trackHeight)),
                with: .linearGradient(
                    Gradient(colors: [look.progressFillStart, look.progressFillEnd]),
                    startPoint: CGPoint(x: 0, y: 0),
                    endPoint: CGPoint(x: playedWidth, y: 0)
                )
            )
        }

        for tick in ticks {
            let x = (tick * size.width).rounded()
            let mark = CGRect(x: x - 0.5, y: size.height / 2 - 4, width: 1, height: 8)
            context.fill(Path(mark), with: .color(look.progressTick))
        }

        // One mark per slip, over everything else: amber first, red last, so red wins where they meet.
        let half = Self.markWidth / 2
        for (marks, colour) in [(offTimeMarks, look.offTime), (mistakeMarks, look.wrongKey)] where !marks.isEmpty {
            var path = Path()
            for mark in marks {
                let x = min(max((mark * size.width).rounded(), half), max(size.width - half, half))
                path.addRect(CGRect(x: x - half, y: Self.markInset, width: Self.markWidth, height: size.height - 2 * Self.markInset))
            }
            context.fill(path, with: .color(colour))
        }
    }
}
