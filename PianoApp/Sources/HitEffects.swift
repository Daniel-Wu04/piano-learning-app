import SwiftUI
import PianoCore

/// The hit effect of the Cyberpunk look, drawn over the falling notes at the landing line:
/// light rising from the keys that sound, and for every note that just sounded a burst of streaks
/// and three thin glitch bars.
///
/// Holds no state: every shape is a function of a hit mark and its age (`clock - mark.time`), so
/// the same frame always draws the same picture. A particle's random start comes from a number
/// made from the mark and the particle's index, not from a stored generator.
struct HitEffects {
    let layout: KeyLayout
    /// Real seconds, on the scale of `PracticeModel.HitMark.time`.
    let clock: Double
    let marks: [PracticeModel.HitMark]
    /// Keys under a finger; the ones with a hand were right and give off light.
    let presses: [Int: PracticeModel.KeyPress]
    /// Keys the app sounds, with the hand of the note; they give off light too.
    let autoLit: [Int: Hand]
    /// False under Reduce Motion: no streaks and no bars (the rising light stays).
    let showsMotion: Bool
    /// "late 0.18s", "early 0.18s" or "missed" over a key, drawn by `drawLabels`.
    var labels: [PracticeModel.TimingLabel] = []

    // MARK: Streaks

    private static let streakCount = 12
    private static let streakLife = 0.7
    /// Start velocity ranges, in points per second (negative y is up).
    private static let streakSpeedX = -75.0...75.0
    private static let streakSpeedY = -310.0 ... -90.0
    /// Pulls the streaks back down, in points per second squared.
    private static let gravity = 160.0
    /// A streak reaches this many seconds back along its velocity.
    private static let streakTail = 0.05
    private static let streakWidth = 2.0

    // MARK: Glitch bars and light

    private static let barLife = 0.5
    /// The rising light is this tall and ends at the landing line.
    private static let lightHeight = 200.0
    /// The light's colour at its bottom end (it fades to nothing at the top).
    private static let lightOpacity = 0.33
    /// The look has no white; the brightest bar is white.
    private static let white = Color(hex: 0xFFFFFF)
    /// Largest sideways shake, in points.
    private static let shakeAmplitude = 5.0
    /// The shake moves one way and back every `2π * 18` milliseconds.
    private static let shakePeriodMilliseconds = 18.0

    /// How far the drawing moves sideways while a wrong key flashes red: a fast shake that dies
    /// down as the flash runs out. 0 when no flash runs. The views pass 0 under Reduce Motion.
    /// Main actor: the flash length is the model's, and the views call this from `body`.
    @MainActor
    static func shakeOffset(wrongFlashEnds: [Int: Double], clock: Double) -> Double {
        let duration = PracticeModel.wrongFlashDuration
        guard let end = wrongFlashEnds.values.max(), end > clock else { return 0 }
        let left = min(end - clock, duration)
        return sin(clock * 1000 / shakePeriodMilliseconds) * shakeAmplitude * (left / duration)
    }

    /// Draws the effects into `context`, whose bottom edge (`size.height`) is the landing line.
    func draw(in context: GraphicsContext, size: CGSize) {
        let lineY = size.height
        drawRisingLight(lineY: lineY, size: size, in: context)
        guard showsMotion, !marks.isEmpty else { return }
        var bright = context
        bright.blendMode = .plusLighter
        for mark in marks {
            let age = clock - mark.time
            guard age >= 0, age < Self.barLife, layout.contains(mark.midi) else { continue }
            drawBars(mark, age: age, at: CGPoint(x: keyCentre(mark.midi, size: size), y: lineY), in: bright)
        }
        for mark in marks {
            let age = clock - mark.time
            guard age >= 0, age < Self.streakLife, layout.contains(mark.midi) else { continue }
            drawStreaks(mark, age: age, from: CGPoint(x: keyCentre(mark.midi, size: size), y: lineY), in: bright)
        }
    }

    // MARK: Timing labels

    /// The label's centre sits this far above the landing line.
    private static let labelLift = 36.0
    /// How far a label floats up over its life, in points (not at all under Reduce Motion).
    private static let labelRise = 16.0
    private static let labelFontSize = 15.0
    private static let labelPadding = CGSize(width: 7, height: 2)
    private static let labelCut = 5.0
    /// A label fades out over this last share of its life.
    private static let labelFadeShare = 0.3

    /// Each timing label over its key just above the landing line, on the look's dark plate: early and
    /// late in the off-time colour, missed in the wrong-key colour. It rises a little and fades out at
    /// the end of its life; under Reduce Motion it stays where it is. Kept inside the view's width.
    func drawLabels(in context: GraphicsContext, size: CGSize) {
        let look = Theme.look
        let lifetime = PracticeModel.timingLabelLifetime
        for label in labels.sorted(by: { $0.time < $1.time }) where layout.contains(label.midi) {
            let age = clock - label.time
            guard age >= 0, age <= lifetime else { continue }
            let colour = label.kind == .missed ? look.wrongKey : look.offTime
            let text = context.resolve(
                Text(label.text).font(look.body(Self.labelFontSize, bold: true)).foregroundStyle(colour)
            )
            let measured = text.measure(in: CGSize(width: size.width, height: 100))
            let half = measured.width / 2 + Self.labelPadding.width
            let centreX = min(max(keyCentre(label.midi, size: size), half), max(size.width - half, half))
            let rise = showsMotion ? Self.labelRise * age / lifetime : 0
            let centre = CGPoint(x: centreX, y: size.height - Self.labelLift - rise)
            let plate = CGRect(
                x: centre.x - half,
                y: centre.y - measured.height / 2 - Self.labelPadding.height,
                width: 2 * half,
                height: measured.height + 2 * Self.labelPadding.height
            )
            var layer = context
            layer.opacity = min(1, (lifetime - age) / (lifetime * Self.labelFadeShare))
            let platePath = Path.cutCorner(in: plate, cut: Self.labelCut)
            layer.fill(platePath, with: .color(look.labelPlate))
            layer.stroke(platePath, with: .color(colour.opacity(0.7)), lineWidth: 1)
            layer.draw(text, at: centre, anchor: .center)
        }
    }

    // MARK: Pieces

    private func keyCentre(_ midi: Int, size: CGSize) -> Double {
        (layout.x(midi) + layout.width(midi) / 2) * size.width
    }

    /// A column of the hand's colour over each sounding key, fading out upwards.
    private func drawRisingLight(lineY: Double, size: CGSize, in context: GraphicsContext) {
        var sounding = autoLit
        for (midi, press) in presses {
            if let hand = press.hand { sounding[midi] = hand }
        }
        for (midi, hand) in sounding where layout.contains(midi) {
            let colour = Theme.look.hand(hand)
            let rect = CGRect(
                x: layout.x(midi) * size.width,
                y: lineY - Self.lightHeight,
                width: layout.width(midi) * size.width,
                height: Self.lightHeight
            )
            let gradient = Gradient(colors: [colour.opacity(0), colour.opacity(Self.lightOpacity)])
            context.fill(
                Path(rect),
                with: .linearGradient(
                    gradient,
                    startPoint: CGPoint(x: rect.midX, y: rect.minY),
                    endPoint: CGPoint(x: rect.midX, y: rect.maxY)
                )
            )
        }
    }

    /// Three thin bars that open out from the key and fade within `barLife`.
    private func drawBars(_ mark: PracticeModel.HitMark, age: Double, at point: CGPoint, in context: GraphicsContext) {
        let a = 1 - age / Self.barLife
        let grow = 1 - a
        let x = point.x
        let y = point.y
        let look = Theme.look
        context.fill(
            Path(CGRect(x: x - 30 - 40 * grow, y: y - 10, width: 60 + 80 * grow, height: 2)),
            with: .color(look.hand(mark.hand).opacity(a))
        )
        context.fill(
            Path(CGRect(x: x - 18 + 30 * grow, y: y - 22, width: 36, height: 2)),
            with: .color(look.accent.opacity(a))
        )
        context.fill(
            Path(CGRect(x: x - 44 * a, y: y - 4, width: 88 * a, height: 3)),
            with: .color(Self.white.opacity(a))
        )
    }

    /// Short lines thrown up from the key, falling back under gravity and fading within `streakLife`.
    private func drawStreaks(_ mark: PracticeModel.HitMark, age: Double, from start: CGPoint, in context: GraphicsContext) {
        var path = Path()
        for index in 0..<Self.streakCount {
            let vx = Self.value(in: Self.streakSpeedX, Self.random(mark, 2 * index))
            let vy0 = Self.value(in: Self.streakSpeedY, Self.random(mark, 2 * index + 1))
            let x = start.x + vx * age
            let y = start.y + vy0 * age + 0.5 * Self.gravity * age * age
            let vy = vy0 + Self.gravity * age
            path.move(to: CGPoint(x: x, y: y))
            path.addLine(to: CGPoint(x: x - vx * Self.streakTail, y: y - vy * Self.streakTail))
        }
        let opacity = 1 - age / Self.streakLife
        context.stroke(path, with: .color(Theme.look.hand(mark.hand).opacity(opacity)), lineWidth: Self.streakWidth)
    }

    // MARK: Seeded numbers

    private static func value(in range: ClosedRange<Double>, _ unit: Double) -> Double {
        range.lowerBound + (range.upperBound - range.lowerBound) * unit
    }

    /// A number in 0..<1 that depends only on the mark (`midi`, `time`) and `index`: the same
    /// particle gets the same number on every frame.
    private static func random(_ mark: PracticeModel.HitMark, _ index: Int) -> Double {
        let golden: UInt64 = 0x9E37_79B9_7F4A_7C15
        let seed = mix(mark.time.bitPattern &+ UInt64(truncatingIfNeeded: mark.midi) &* golden)
        let bits = mix(seed &+ UInt64(truncatingIfNeeded: index + 1) &* golden)
        return Double(bits >> 11) / Double(UInt64(1) << 53)
    }

    /// The SplitMix64 finaliser: every input bit changes about half of the output bits.
    private static func mix(_ value: UInt64) -> UInt64 {
        var z = value
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
