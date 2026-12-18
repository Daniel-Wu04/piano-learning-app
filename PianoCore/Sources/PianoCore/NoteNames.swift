import Foundation

/// Names for MIDI note numbers (60 = middle C = "C4").
public enum NoteName: Sendable {
    private static let sharpNames = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]

    /// Pitch-class letter using sharps: "C", "C#", "D", ... "B".
    public static func letter(_ midi: Int) -> String {
        sharpNames[((midi % 12) + 12) % 12]
    }

    /// Letter plus octave, with MIDI 60 = "C4" and MIDI 21 = "A0".
    public static func full(_ midi: Int) -> String {
        let octave = Int((Double(midi) / 12).rounded(.down)) - 1
        return "\(letter(midi))\(octave)"
    }
}
