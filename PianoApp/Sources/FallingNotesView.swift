import SwiftUI
import PianoCore

/// The falling notes: the song's notes drawn above a hit line at the bottom of this view.
/// A note's bottom edge reaches the line at its start time, and its height is its duration.
struct FallingNotesView: View {
    let model: PracticeModel
    /// Notes of these hands are drawn dim (the hand the player is not practising).
    var dimmedHands: Set<Hand> = []
    /// The song time at which the current drag began; nil while no finger is dragging.
    @State private var scrubStart: Double?
    /// True while a finger drags. SwiftUI sets it back when the gesture ends or the system cancels
    /// it, so the scrub always ends (`onEnded` alone is not called for a cancelled gesture).
    @GestureState private var isDragging = false
    /// The play or pause symbol shown for a moment after a tap on the notes; nil when none shows.
    @State private var tapFlash: TapFlash?
    /// Reduce Motion: no sparks and no shake.
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // Everything the drawing needs is read here, so the model's changes redraw this view
        // and the Canvas closure only works on plain values.
        let session = model.session
        let songTime = session.songTime
        let clock = model.clock
        let visible = model.song.notes(overlapping: songTime...(songTime + FallingGeometry.defaultSecondsVisible))
        let drawing = FallingNotesDrawing(
            songTime: songTime,
            layout: model.layout,
            bars: model.song.bars,
            notes: visible.map { entry in
                FallingNotesDrawing.Item(
                    index: entry.index,
                    note: entry.note,
                    status: session.status(ofNote: entry.index),
                    showsFinger: model.showsFinger(forNote: entry.index)
                )
            },
            dimmedHands: dimmedHands,
            showLetters: model.showNoteLetters,
            effects: HitEffects(
                layout: model.layout,
                clock: clock,
                marks: model.hitMarks,
                presses: model.presses,
                autoLit: model.autoLit,
                showsMotion: !reduceMotion,
                labels: Array(model.timingLabels.values)
            ),
            shake: reduceMotion ? 0 : HitEffects.shakeOffset(wrongFlashEnds: model.wrongFlashEnds, clock: clock)
        )
        GeometryReader { geometry in
            Canvas { context, size in
                drawing.draw(in: context, size: size)
            }
            // The whole area takes the tap and the drag, empty space included.
            .contentShape(Rectangle())
            // A tap pauses or resumes (or starts a song just opened); a finger that moves 10 pt or
            // more is a drag instead and never pauses. The two are one gesture, drag first: as two
            // separate gestures a short quick drag was taken as a tap and started the song.
            .gesture(
                scrubGesture(viewHeight: geometry.size.height)
                    .exclusively(before: TapGesture().onEnded { tapped() })
            )
        }
        .overlay {
            if let tapFlash {
                Image(systemName: tapFlash.playing ? "play.fill" : "pause.fill")
                    .font(.system(size: 64, weight: .bold))
                    .foregroundStyle(Theme.look.text)
                    .frame(width: 132, height: 132)
                    .background(CutCornerShape(cut: 18).fill(Theme.look.labelPlate))
                    .overlay(CutCornerShape(cut: 18).strokeBorder(Theme.look.accent, lineWidth: 1))
                    .transition(.opacity)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .onChange(of: isDragging) { wasDragging, dragging in
            // The drag is over, ended or cancelled: `endScrub()` runs once per drag.
            if wasDragging, !dragging {
                scrubStart = nil
                model.endScrub()
            }
        }
        .clipped()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Falling notes")
        .accessibilityIdentifier("falling-notes")
    }

    /// A tap on the notes: play or pause, with the symbol of the new state shown for half a second.
    /// Nothing happens once the song has finished (the summary card is showing).
    private func tapped() {
        guard !model.session.isFinished else { return }
        model.togglePlaying()
        let flash = TapFlash(id: (tapFlash?.id ?? 0) + 1, playing: model.isPlaying)
        tapFlash = flash
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(500))
            if tapFlash?.id == flash.id {
                withAnimation(.easeOut(duration: 0.2)) { tapFlash = nil }
            }
        }
    }

    /// Dragging the notes moves the song: the notes follow the finger, so a drag down brings later
    /// notes to the hit line (forward in time) and a drag up goes back. The song cannot advance while
    /// the finger is down (`isScrubbing`), so the time the drag started at stays the reference; when
    /// the finger lifts (or the system cancels the drag) the song lands on a bar or note start nearby
    /// and carries on if it was playing.
    private func scrubGesture(viewHeight: Double) -> some Gesture {
        DragGesture(minimumDistance: 10)
            .updating($isDragging) { _, dragging, _ in
                dragging = true
            }
            .onChanged { value in
                if scrubStart == nil {
                    scrubStart = model.session.songTime
                    model.beginScrub()
                }
                guard let start = scrubStart else { return }
                model.scrub(to: start + FallingGeometry.seconds(forDrag: value.translation.height, viewHeight: viewHeight))
            }
    }
}

/// The symbol shown after a tap on the notes: the state the tap led to.
private struct TapFlash: Equatable {
    let id: Int
    let playing: Bool
}

/// Draws one frame of falling notes from plain values.
private struct FallingNotesDrawing {
    struct Item {
        let index: Int
        let note: Note
        let status: NoteStatus
        /// The note's finger number shows, under the finger setting.
        let showsFinger: Bool
    }

    let songTime: Double
    let layout: KeyLayout
    let bars: [Double]
    let notes: [Item]
    let dimmedHands: Set<Hand>
    let showLetters: Bool
    let effects: HitEffects
    /// Sideways shift of the whole drawing (the wrong-key shake).
    let shake: Double

    // MARK: Sizes of the look (points)

    /// A vertical line at every C. Fainter and bluer than the grid; the look has no such colour.
    private static let octaveLine = Color(hex: 0x96AAFF).opacity(0.09)
    /// The bar inside a note's bottom end. The look has no white.
    private static let white = Color(hex: 0xFFFFFF)
    /// Horizontal grid lines this many song seconds apart.
    private static let gridStep = 0.5
    /// The background reaches this far past each side, so the shake never shows an empty edge.
    private static let shakeBleed = 6.0
    private static let noteCut = 7.0
    /// A note on a white key is this much narrower than the key on each side.
    private static let whiteNoteInset = 4.0
    /// A note is drawn at least this tall (it grows upwards).
    private static let minimumNoteHeight = 16.0
    /// The top of a note's fill is its colour at this opacity; the bottom is the full colour.
    private static let fillTopOpacity = 0.46
    private static let outlineWidth = 1.5
    /// The glow: every note's outline once more, this wide and this opaque, blurred as one layer.
    private static let glowWidth = 6.0
    private static let glowOpacity = 0.35
    private static let glowBlur = 6.0
    /// A note shorter than this carries no label.
    private static let labelMinimumHeight = 22.0
    /// The finger number shows above the letter only on a note at least this tall.
    private static let fingerMinimumHeight = 52.0
    private static let fingerDiscRadius = 10.0
    private static let platePlainHeight = 24.0
    private static let plateFingerHeight = 46.0
    private static let plateWidth = 32.0
    private static let plateCut = 6.0
    private static let landingLineHeight = 3.0
    private static let landingLineGlow = 8.0

    /// A note's place and colours, worked out once and used by both the glow and the body.
    private struct NoteShape {
        let item: Item
        let rect: CGRect
        let path: Path
        let isBlack: Bool
        let colour: Color
        let opacity: Double
    }

    func draw(in context: GraphicsContext, size: CGSize) {
        var context = context
        context.translateBy(x: shake, y: 0)
        drawBackground(in: context, size: size)
        drawGrid(in: context, size: size)
        let shapes = notes.compactMap { shape(for: $0, size: size) }
        drawGlow(shapes, in: context)
        for shape in shapes {
            drawNote(shape, in: context)
        }
        effects.draw(in: context, size: size)
        drawLandingLine(in: context, size: size)
        // Over everything, so the early / late / missed labels read over the notes and the effects.
        effects.drawLabels(in: context, size: size)
    }

    // MARK: Background and grid

    private func drawBackground(in context: GraphicsContext, size: CGSize) {
        let look = Theme.look
        let gradient = Gradient(stops: [
            .init(color: look.stageTop, location: 0),
            .init(color: look.stageMid, location: 0.65),
            .init(color: look.stageBottom, location: 1),
        ])
        let rect = CGRect(x: -Self.shakeBleed, y: 0, width: size.width + 2 * Self.shakeBleed, height: size.height)
        context.fill(
            Path(rect),
            with: .linearGradient(gradient, startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height))
        )
    }

    /// Lines at every white key's left edge and every half second, brighter lines at every C, and
    /// the bar lines with their numbers at the left.
    private func drawGrid(in context: GraphicsContext, size: CGSize) {
        let look = Theme.look
        var grid = Path()
        var octaves = Path()
        for midi in layout.lowMidi...layout.highMidi where !layout.isBlack(midi) {
            let line = CGRect(x: layout.x(midi) * size.width - 0.5, y: 0, width: 1, height: size.height)
            grid.addRect(line)
            if midi % 12 == 0 { octaves.addRect(line) }
        }
        let secondsVisible = FallingGeometry.defaultSecondsVisible
        var step = Int((songTime / Self.gridStep).rounded(.up))
        while Double(step) * Self.gridStep < songTime + secondsVisible {
            let y = FallingGeometry.y(atTime: Double(step) * Self.gridStep, songTime: songTime, viewHeight: size.height)
            grid.addRect(CGRect(x: 0, y: y - 0.5, width: size.width, height: 1))
            step += 1
        }
        context.fill(grid, with: .color(look.gridLine))
        context.fill(octaves, with: .color(Self.octaveLine))

        var barLines = Path()
        for (index, time) in bars.enumerated() {
            let y = FallingGeometry.y(atTime: time, songTime: songTime, viewHeight: size.height)
            guard y >= 0, y <= size.height else { continue }
            barLines.addRect(CGRect(x: 0, y: y - 0.5, width: size.width, height: 1))
            let label = context.resolve(Text("\(index + 1)").font(look.body(12)).foregroundStyle(look.barNumber))
            let measured = label.measure(in: CGSize(width: 200, height: 100))
            let baseline = label.firstBaseline(in: measured)
            context.draw(label, in: CGRect(x: 8, y: y - 6 - baseline, width: measured.width, height: measured.height))
        }
        context.fill(barLines, with: .color(look.barLine))
    }

    // MARK: Notes

    private func shape(for item: Item, size: CGSize) -> NoteShape? {
        let note = item.note
        guard layout.contains(note.midi) else { return nil }
        let vertical = FallingGeometry.vertical(
            songTime: songTime,
            viewHeight: size.height,
            start: note.start,
            duration: note.dur
        )
        let height = max(vertical.bottom - vertical.top, Self.minimumNoteHeight)
        let top = vertical.bottom - height
        guard vertical.bottom > 0, top < size.height else { return nil }
        let key = FallingGeometry.horizontal(layout: layout, viewWidth: size.width, midi: note.midi, widthRatio: 1)
        let isBlack = layout.isBlack(note.midi)
        let inset = isBlack ? 0 : Self.whiteNoteInset
        let rect = CGRect(x: key.x + inset, y: top, width: key.width - 2 * inset, height: height)

        var opacity = 1.0
        if item.status == .hit { opacity = Theme.hitNoteOpacity }
        if item.status == .missed { opacity = Theme.missedNoteOpacity }
        if dimmedHands.contains(note.hand) { opacity = min(opacity, Theme.dimmedNoteOpacity) }

        return NoteShape(
            item: item,
            rect: rect,
            path: Path.cutCorner(in: rect, cut: Self.noteCut),
            isBlack: isBlack,
            colour: item.status == .missed ? Theme.missedNote : Theme.color(for: note.hand, onBlackKey: isBlack),
            opacity: opacity
        )
    }

    /// Every note's outline, wide and faint, in one layer blurred once: a glow that costs one blur
    /// for the whole screen instead of one per note.
    private func drawGlow(_ shapes: [NoteShape], in context: GraphicsContext) {
        guard !shapes.isEmpty else { return }
        var glow = context
        glow.addFilter(.blur(radius: Self.glowBlur))
        glow.drawLayer { layer in
            for shape in shapes {
                layer.stroke(
                    shape.path,
                    with: .color(shape.colour.opacity(Self.glowOpacity * shape.opacity)),
                    lineWidth: Self.glowWidth
                )
            }
        }
    }

    private func drawNote(_ shape: NoteShape, in context: GraphicsContext) {
        guard shape.opacity < 1 else {
            drawNoteBody(shape, in: context)
            return
        }
        // A see-through note is drawn whole into a layer, so its parts do not show through each other.
        var layer = context
        layer.opacity = shape.opacity
        layer.drawLayer { inner in
            drawNoteBody(shape, in: inner)
        }
    }

    private func drawNoteBody(_ shape: NoteShape, in context: GraphicsContext) {
        let rect = shape.rect
        let gradient = Gradient(colors: [shape.colour.opacity(Self.fillTopOpacity), shape.colour])
        context.fill(
            shape.path,
            with: .linearGradient(
                gradient,
                startPoint: CGPoint(x: rect.midX, y: rect.minY),
                endPoint: CGPoint(x: rect.midX, y: rect.maxY)
            )
        )
        context.stroke(shape.path, with: .color(Theme.look.handLight(shape.item.note.hand)), lineWidth: Self.outlineWidth)
        context.fill(
            Path(CGRect(x: rect.minX + 2, y: rect.maxY - 5, width: rect.width - 10, height: 3)),
            with: .color(Self.white)
        )
        drawLabel(shape, in: context)
    }

    // MARK: Labels

    /// The letter has priority; the finger number is extra, on tall notes. With letters off the
    /// finger number takes the letter's place.
    private func drawLabel(_ shape: NoteShape, in context: GraphicsContext) {
        let rect = shape.rect
        guard rect.height >= Self.labelMinimumHeight else { return }
        let note = shape.item.note
        let finger = shape.item.showsFinger ? note.finger : nil
        let isTall = rect.height >= Self.fingerMinimumHeight
        let look = Theme.look
        let centreX = rect.midX
        let bottom = rect.maxY

        if shape.isBlack {
            if showLetters {
                let fingerShown = isTall ? finger : nil
                let plate = plateRect(
                    centreX: centreX,
                    noteBottom: bottom,
                    height: fingerShown == nil ? Self.platePlainHeight : Self.plateFingerHeight
                )
                drawPlate(plate, hand: note.hand, in: context)
                let light = look.handLight(note.hand)
                let letter = String(NoteName.letter(note.midi).prefix(1))
                drawText(Text(letter).font(look.body(16, bold: true)), colour: light, at: CGPoint(x: centreX - 4, y: plate.maxY - 11), in: context)
                // Rajdhani has no sharp sign: the system face draws this one character.
                drawText(Text("♯").font(.system(size: 12, weight: .bold)), colour: light, at: CGPoint(x: centreX + 7, y: plate.maxY - 15), in: context)
                if let fingerShown {
                    context.fill(
                        Path(CGRect(x: plate.minX + 6, y: plate.minY + 22, width: plate.width - 12, height: 1)),
                        with: .color(light)
                    )
                    drawText(Text("\(fingerShown)").font(look.body(14, bold: true)), colour: light, at: CGPoint(x: centreX, y: plate.minY + 12), in: context)
                }
            } else if let finger {
                let plate = plateRect(centreX: centreX, noteBottom: bottom, height: Self.platePlainHeight)
                drawPlate(plate, hand: note.hand, in: context)
                drawText(
                    Text("\(finger)").font(look.body(14, bold: true)),
                    colour: look.handLight(note.hand),
                    at: CGPoint(x: plate.midX, y: plate.midY),
                    in: context
                )
            }
        } else {
            if showLetters {
                drawText(
                    Text(NoteName.letter(note.midi)).font(look.body(18, bold: true)),
                    colour: look.noteInk,
                    at: CGPoint(x: centreX, y: bottom - 15),
                    in: context
                )
                if isTall, let finger {
                    drawFingerDisc(finger, hand: note.hand, centre: CGPoint(x: centreX, y: bottom - 42), in: context)
                }
            } else if let finger {
                drawFingerDisc(finger, hand: note.hand, centre: CGPoint(x: centreX, y: bottom - 15), in: context)
            }
        }
    }

    /// The dark plate behind a black-key note's label, centred on the note, its bottom 5 pt above
    /// the note's bottom.
    private func plateRect(centreX: Double, noteBottom: Double, height: Double) -> CGRect {
        CGRect(x: centreX - Self.plateWidth / 2, y: noteBottom - 5 - height, width: Self.plateWidth, height: height)
    }

    private func drawPlate(_ rect: CGRect, hand: Hand, in context: GraphicsContext) {
        let plate = Path.cutCorner(in: rect, cut: Self.plateCut)
        context.fill(plate, with: .color(Theme.look.labelPlate))
        context.stroke(plate, with: .color(Theme.look.hand(hand)), lineWidth: Self.outlineWidth)
    }

    private func drawFingerDisc(_ finger: Int, hand: Hand, centre: CGPoint, in context: GraphicsContext) {
        let radius = Self.fingerDiscRadius
        let disc = Path(ellipseIn: CGRect(x: centre.x - radius, y: centre.y - radius, width: 2 * radius, height: 2 * radius))
        context.fill(disc, with: .color(Theme.look.labelPlate))
        drawText(Text("\(finger)").font(Theme.look.body(13, bold: true)), colour: Theme.look.handLight(hand), at: centre, in: context)
    }

    private func drawText(_ text: Text, colour: Color, at centre: CGPoint, in context: GraphicsContext) {
        context.draw(context.resolve(text.foregroundStyle(colour)), at: centre, anchor: .center)
    }

    // MARK: Landing line

    private func drawLandingLine(in context: GraphicsContext, size: CGSize) {
        let colour = Theme.look.hitLine
        var line = context
        line.addFilter(.shadow(color: colour, radius: Self.landingLineGlow))
        line.fill(
            Path(CGRect(
                x: -Self.shakeBleed,
                y: size.height - Self.landingLineHeight,
                width: size.width + 2 * Self.shakeBleed,
                height: Self.landingLineHeight
            )),
            with: .color(colour)
        )
    }
}
