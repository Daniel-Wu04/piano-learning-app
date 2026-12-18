import SwiftUI
import UIKit
import PianoCore

/// The on-screen keyboard, from `KeyLayout.fitting(song)`. It draws the keys (lit when held or
/// when the app plays them, outlined when the song is waiting for them) and, on top, a transparent view that turns
/// touches into key presses for the model.
struct KeyboardView: View {
    let model: PracticeModel
    /// Reduce Motion: no shake.
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let clock = model.clock
        let wrongFlashEnds = model.wrongFlashEnds
        let drawing = KeyboardDrawing(
            layout: model.layout,
            clock: clock,
            presses: model.presses,
            wrongFlashEnds: wrongFlashEnds,
            offTimeFlashEnds: model.offTimeFlashEnds,
            autoLit: model.autoLit,
            pending: model.pendingKeys,
            shake: reduceMotion ? 0 : HitEffects.shakeOffset(wrongFlashEnds: wrongFlashEnds, clock: clock)
        )
        ZStack {
            Canvas { context, size in
                drawing.draw(in: context, size: size)
            }
            KeyTouchSurface(layout: model.layout, input: model.onScreenInput)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Keyboard")
        .accessibilityAddTraits(.allowsDirectInteraction)
        .accessibilityIdentifier("keyboard")
    }
}

// MARK: - Drawing

/// Draws one frame of the keyboard from plain values.
private struct KeyboardDrawing {
    let layout: KeyLayout
    let clock: Double
    let presses: [Int: PracticeModel.KeyPress]
    let wrongFlashEnds: [Int: Double]
    /// Right keys pressed at the wrong moment, with the time their amber flash ends.
    let offTimeFlashEnds: [Int: Double]
    /// Keys the app is sounding, with the hand of the note.
    let autoLit: [Int: Hand]
    let pending: [PracticeModel.PendingKey]
    /// Sideways shift of the whole drawing (the wrong-key shake). The touch surface does not move.
    let shake: Double

    /// Why a key is lit.
    private enum Light {
        /// A wrong key, flashing red.
        case wrong
        /// The right key at the wrong moment (early or late), flashing amber.
        case offTime
        /// A right key under a finger.
        case held(Hand)
        /// A key the app sounds.
        case auto(Hand)
    }

    // MARK: Sizes of the look (points)

    /// The bar on a held white key and the outline of a held black key. The look has no white.
    private static let white = Color(hex: 0xFFFFFF)
    /// The background reaches this far past each side, so the shake never shows an empty edge.
    private static let shakeBleed = 6.0
    private static let keyCornerRadius = 2.0
    private static let whiteGlowRadius = 15.0
    private static let blackGlowRadius = 12.0
    /// The white bar on a held white key: this tall, its top this far above the key's bottom.
    private static let heldBarHeight = 4.0
    private static let heldBarRise = 16.0
    private static let heldOutlineWidth = 2.0
    /// A waited-for key: outline width, and its fill's opacity at the top of the pulse.
    private static let pendingOutlineWidth = 3.0
    private static let pendingFillOpacity = 0.28
    /// The C names are centred this far above the bottom.
    private static let labelRise = 16.0
    private static let fingerOutlineWidth = 1.5

    func draw(in context: GraphicsContext, size: CGSize) {
        var context = context
        context.translateBy(x: shake, y: 0)
        let look = Theme.look
        context.fill(
            Path(CGRect(x: -Self.shakeBleed, y: 0, width: size.width + 2 * Self.shakeBleed, height: size.height)),
            with: .color(look.keyGap)
        )
        let blackHeight = size.height * Theme.blackKeyHeightRatio
        let pendingByKey = Dictionary(pending.map { ($0.midi, $0) }, uniquingKeysWith: { first, _ in first })
        // Slow pulse between 55 and 100 percent.
        let pulse = 0.775 + 0.225 * sin(clock * 2 * .pi * 1.6)
        let keys = Array(layout.lowMidi...layout.highMidi)
        let whites = keys.filter { !layout.isBlack($0) }
        let blacks = keys.filter { layout.isBlack($0) }

        // White keys first, so black keys sit on top of them. Lit keys are drawn after all the
        // plain ones, so their glow spreads over both neighbours.
        for (isBlack, midis) in [(false, whites), (true, blacks)] {
            let height = isBlack ? blackHeight : size.height
            let top = isBlack ? look.blackKeyTop : look.whiteKeyTop
            let bottom = isBlack ? look.blackKeyBottom : look.whiteKeyBottom
            for midi in midis {
                let rect = keyRect(midi, height: height, size: size)
                context.fill(
                    keyPath(rect),
                    with: .linearGradient(
                        Gradient(colors: [top, bottom]),
                        startPoint: CGPoint(x: rect.midX, y: rect.minY),
                        endPoint: CGPoint(x: rect.midX, y: rect.maxY)
                    )
                )
            }
            for midi in midis {
                guard let light = light(for: midi) else { continue }
                drawLight(light, rect: keyRect(midi, height: height, size: size), isBlack: isBlack, size: size, in: context)
            }
            for midi in midis {
                guard let key = pendingByKey[midi] else { continue }
                drawPending(key, rect: keyRect(midi, height: height, size: size), pulse: pulse, in: context)
            }
            if !isBlack {
                // Every C carries its name, small, near the bottom.
                for midi in whites where midi % 12 == 0 {
                    let rect = keyRect(midi, height: size.height, size: size)
                    let label = context.resolve(
                        Text(NoteName.full(midi)).font(look.body(12)).foregroundStyle(look.keyLabel)
                    )
                    context.draw(label, at: CGPoint(x: rect.midX, y: size.height - Self.labelRise), anchor: .center)
                }
            }
        }

        // Finger numbers for the keys to press, where the finger setting shows them.
        for key in pending where key.showsFinger {
            guard let finger = key.finger, layout.contains(key.midi) else { continue }
            let isBlack = layout.isBlack(key.midi)
            let rect = keyRect(key.midi, height: isBlack ? blackHeight : size.height, size: size)
            let diameter = min(max(rect.width * 0.6, 14), 26)
            let centreY = isBlack ? rect.maxY - diameter / 2 - 8 : size.height * 0.78
            drawFingerCircle(finger, hand: key.hand, diameter: diameter, centre: CGPoint(x: rect.midX, y: centreY), in: context)
        }
    }

    /// The key's rectangle in the view, `height` tall, with a hairline gap to its neighbours.
    private func keyRect(_ midi: Int, height: Double, size: CGSize) -> CGRect {
        let x = layout.x(midi) * size.width
        let width = layout.width(midi) * size.width
        return CGRect(x: x + 0.5, y: 0, width: width - 1, height: height)
    }

    private func keyPath(_ rect: CGRect, radius: Double = KeyboardDrawing.keyCornerRadius) -> Path {
        UnevenRoundedRectangle(bottomLeadingRadius: radius, bottomTrailingRadius: radius).path(in: rect)
    }

    /// Red for 0.3 s after a wrong press, the hand's colour while a correct press is held, the
    /// hand's colour see-through while the app sounds the key.
    private func light(for midi: Int) -> Light? {
        if let end = wrongFlashEnds[midi], end > clock { return .wrong }
        if let end = offTimeFlashEnds[midi], end > clock { return .offTime }
        if let hand = presses[midi]?.hand { return .held(hand) }
        if let hand = autoLit[midi] { return .auto(hand) }
        return nil
    }

    private func drawLight(_ light: Light, rect: CGRect, isBlack: Bool, size: CGSize, in context: GraphicsContext) {
        let look = Theme.look
        let colour: Color
        var opacity = 1.0
        switch light {
        case .wrong:
            colour = look.wrongKey
        case .offTime:
            colour = look.offTime
        case let .held(hand):
            colour = look.hand(hand)
        case let .auto(hand):
            colour = look.hand(hand)
            opacity = Theme.autoLitOpacity
        }
        let path = keyPath(rect)
        var glow = context
        glow.addFilter(.shadow(color: colour, radius: isBlack ? Self.blackGlowRadius : Self.whiteGlowRadius))
        glow.fill(path, with: .color(colour.opacity(opacity)))
        guard case .held = light else { return }
        if isBlack {
            context.stroke(path, with: .color(Self.white), lineWidth: Self.heldOutlineWidth)
        } else {
            let bar = CGRect(x: rect.minX, y: size.height - Self.heldBarRise, width: rect.width, height: Self.heldBarHeight)
            context.fill(Path(bar), with: .color(Self.white))
        }
    }

    /// A key the song waits for: a pulsing outline in the hand's colour, filled faintly inside.
    private func drawPending(_ key: PracticeModel.PendingKey, rect: CGRect, pulse: Double, in context: GraphicsContext) {
        let path = keyPath(rect.insetBy(dx: 1.5, dy: 1.5))
        let colour = Theme.look.hand(key.hand)
        context.fill(path, with: .color(colour.opacity(Self.pendingFillOpacity * pulse)))
        context.stroke(path, with: .color(colour.opacity(pulse)), lineWidth: Self.pendingOutlineWidth)
    }

    private func drawFingerCircle(_ finger: Int, hand: Hand, diameter: Double, centre: CGPoint, in context: GraphicsContext) {
        let look = Theme.look
        let circle = Path(ellipseIn: CGRect(
            x: centre.x - diameter / 2,
            y: centre.y - diameter / 2,
            width: diameter,
            height: diameter
        ))
        context.fill(circle, with: .color(look.labelPlate))
        context.stroke(circle, with: .color(look.hand(hand)), lineWidth: Self.fingerOutlineWidth)
        let numeral = context.resolve(
            Text("\(finger)")
                .font(look.body(diameter * 0.64, bold: true))
                .foregroundStyle(look.handLight(hand))
        )
        context.draw(numeral, at: centre, anchor: .center)
    }
}

// MARK: - Touch

/// A transparent view over the keyboard that turns touches into key presses.
/// Several fingers work at once. A key is decided when the finger lands and released when it
/// lifts, so sliding across other keys neither presses them nor releases the first one.
private struct KeyTouchSurface: UIViewRepresentable {
    let layout: KeyLayout
    let input: OnScreenKeyInput

    func makeUIView(context: Context) -> KeyTouchUIView {
        let view = KeyTouchUIView()
        view.layout = layout
        view.onDown = { [input] midi in input.press(midi) }
        view.onUp = { [input] midi in input.release(midi) }
        return view
    }

    func updateUIView(_ view: KeyTouchUIView, context: Context) {
        view.layout = layout
    }
}

private final class KeyTouchUIView: UIView {
    var layout = KeyLayout(lowMidi: 60, highMidi: 83)
    var onDown: (@MainActor (Int) -> Void)?
    var onUp: (@MainActor (Int) -> Void)?
    /// The key each finger landed on.
    private var fingers: [ObjectIdentifier: Int] = [:]

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let point = touch.location(in: self)
            guard let midi = KeyHitTest.key(
                atX: point.x,
                y: point.y,
                width: bounds.width,
                height: bounds.height,
                layout: layout,
                blackKeyHeightRatio: Theme.blackKeyHeightRatio
            ) else { continue }
            fingers[ObjectIdentifier(touch)] = midi
            onDown?(midi)
        }
    }

    // A moving finger keeps the key it landed on: nothing to do.
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {}

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        release(touches)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        release(touches)
    }

    private func release(_ touches: Set<UITouch>) {
        for touch in touches {
            if let midi = fingers.removeValue(forKey: ObjectIdentifier(touch)) {
                onUp?(midi)
            }
        }
    }
}
