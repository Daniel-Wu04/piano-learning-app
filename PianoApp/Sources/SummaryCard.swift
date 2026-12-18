import SwiftUI
import PianoCore

/// The card shown over the falling notes when the song ends. What it says depends on how it was
/// played: wrong notes and notes played (Wait for me), the score with hit, missed and wrong counts
/// (Play in time), or just "Finished" (Listen).
struct SummaryCard: View {
    let title: String
    let mode: PlayMode
    let summary: Summary
    let playAgain: () -> Void
    let backToSongs: () -> Void

    var body: some View {
        let look = Theme.look
        VStack(spacing: 14) {
            GlitchText(text: title, font: look.display(20))

            switch mode {
            case .wait, .pace:
                Text(Self.count(summary.wrongCount, "wrong note", "wrong notes"))
                    .font(look.display(34))
                    .foregroundStyle(look.accent)
                    .accessibilityIdentifier("summary-wrong")
                Text(Self.count(summary.hitCount, "note played", "notes played"))
                    .font(look.body(17))
                    .foregroundStyle(look.mutedText)
            case .inTime:
                Text("Score \(Int(summary.scorePercent.rounded()))%")
                    .font(look.display(34))
                    .foregroundStyle(look.accent)
                    .accessibilityIdentifier("summary-score")
                Text("Hit \(summary.hitCount) · Missed \(summary.missCount) · Wrong \(summary.wrongCount)")
                    .font(look.body(17))
                    .foregroundStyle(look.mutedText)
                    .accessibilityIdentifier("summary-counts")
            case .listen:
                Text("Finished")
                    .font(look.display(34))
                    .foregroundStyle(look.accent)
            }

            HStack(spacing: 14) {
                Button("Play again", action: playAgain)
                    .buttonStyle(LookButtonStyle(kind: .primary))
                    .accessibilityIdentifier("summary-play-again")
                Button("Songs", action: backToSongs)
                    .buttonStyle(LookButtonStyle(kind: .secondary))
                    .accessibilityIdentifier("summary-songs")
            }
            .padding(.top, 4)
        }
        .padding(.horizontal, 36)
        .padding(.vertical, 26)
        .background(look.menuBackground.opacity(0.96), in: CutCornerShape())
        .overlay(CutCornerShape().strokeBorder(look.accent, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("summary-card")
    }

    /// "1 wrong note", "0 wrong notes".
    private static func count(_ number: Int, _ one: String, _ many: String) -> String {
        "\(number) \(number == 1 ? one : many)"
    }
}
