import SwiftUI

/// The countdown after a rewind: the whole seconds left (4, 3, 2, 1), large and centred over the
/// notes area, and nothing while no countdown runs. It does not take touches, so the keys and the
/// drag through the notes stay usable underneath.
/// Its own view because it reads the model's real clock, which changes every frame: read in
/// `PracticeView.body` it would rebuild the whole screen every frame (see `TopBar`).
struct CountdownOverlay: View {
    let model: PracticeModel

    var body: some View {
        if let seconds = model.countdownSecondsLeft {
            let look = Theme.look
            VStack(spacing: 4) {
                number("\(seconds)", look: look)
                Text(look.label("Get ready"))
                    .font(look.body(18, bold: true))
                    .tracking(3)
                    .foregroundStyle(look.text)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(hex: 0x000000).opacity(0.45))
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(seconds)")
            .accessibilityIdentifier("countdown")
        }
    }

    /// The number in the accent colour with the look's offset edges in the two hand colours
    /// (`GlitchText` draws its main layer in the text colour, so the three layers are drawn here).
    private func number(_ text: String, look: Look) -> some View {
        let offset = 4.0
        return ZStack {
            if look.glitchTitle {
                Text(text).foregroundStyle(look.leftHand.opacity(0.9)).offset(x: offset)
                Text(text).foregroundStyle(look.rightHand.opacity(0.85)).offset(x: -offset)
            }
            Text(text).foregroundStyle(look.accent)
        }
        .font(look.display(160))
        .monospacedDigit()
        .lineLimit(1)
    }
}
