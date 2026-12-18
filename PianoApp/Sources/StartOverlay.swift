import SwiftUI

/// The large Start button over the notes when a song has just been opened: the song stands still
/// at its beginning until the player taps it (or the play button in the top bar).
/// Only the button takes touches, so the notes can still be dragged to another place first.
struct StartOverlay: View {
    let model: PracticeModel

    var body: some View {
        if model.awaitingStart {
            let look = Theme.look
            ZStack {
                Color.black.opacity(0.35)
                    .allowsHitTesting(false)
                Button {
                    model.beginSong()
                } label: {
                    HStack(spacing: 18) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 40, weight: .bold))
                        Text(look.label("Start"))
                            .font(look.display(44))
                            .tracking(look.uppercaseLabels ? 3 : 0)
                    }
                    .foregroundStyle(look.onAccent)
                    .padding(.horizontal, 56)
                    .frame(minWidth: 340, minHeight: 124)
                    .background(CutCornerShape(cut: 18).fill(look.accent))
                    .shadow(color: look.accent.opacity(0.55), radius: 26)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Start")
                .accessibilityIdentifier("start-button")
            }
        }
    }
}
