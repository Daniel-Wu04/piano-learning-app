import Foundation

/// When finger numbers are shown.
public enum FingerDisplay: String, Sendable, Equatable, CaseIterable {
    /// Never.
    case off
    /// Only where the hand has to move: see `HandShift`.
    case shifts
    /// On every note that has a finger.
    case always
}

/// Finds the notes where a hand takes a new position, so a finger number can be shown only there,
/// the way printed sheet music does it.
///
/// A hand's place is where its thumb would sit, counted in white keys: for the right hand the
/// note's white-key number minus (finger - 1), for the left hand plus (finger - 1). A black key
/// counts as the white key below it. A note starts a new position when that place is more than
/// `keysMoved` white keys from the place of the hand's last position, or when the hand comes back
/// after `restSeconds` or more of silence. The first fingered note of each hand always starts one.
public enum HandShift {
    /// The hand may drift this many white keys before it counts as a move.
    public static let keysMoved = 2
    /// A rest at least this long makes the next note a new position.
    public static let restSeconds = 1.5

    /// Indices into `notes` of the notes that start a new hand position. Notes without a finger
    /// are skipped: they never start one and do not count as the hand's last note.
    /// `notes` must be sorted by start time, as a `Song`'s notes are.
    public static func noteIndices(in notes: [Note]) -> Set<Int> {
        var result: Set<Int> = []
        for hand in [Hand.right, Hand.left] {
            var anchor: Int?
            var lastEnd = 0.0
            for (index, note) in notes.enumerated() where note.hand == hand {
                guard let finger = note.finger, (1...5).contains(finger) else { continue }
                let place = thumbPlace(midi: note.midi, finger: finger, hand: hand)
                let rested = note.start - lastEnd >= restSeconds
                if anchor == nil || rested || abs(place - (anchor ?? place)) > keysMoved {
                    result.insert(index)
                    anchor = place
                }
                lastEnd = max(lastEnd, note.end)
            }
        }
        return result
    }

    /// The white-key number of a MIDI note: 7 per octave, a black key counted as the white key below.
    public static func whiteKeyNumber(midi: Int) -> Int {
        let letter = [0, 0, 1, 1, 2, 3, 3, 4, 4, 5, 5, 6]
        let octave = Int((Double(midi) / 12).rounded(.down))
        let pitchClass = ((midi % 12) + 12) % 12
        return octave * 7 + letter[pitchClass]
    }

    static func thumbPlace(midi: Int, finger: Int, hand: Hand) -> Int {
        let key = whiteKeyNumber(midi: midi)
        return hand == .right ? key - (finger - 1) : key + (finger - 1)
    }
}
