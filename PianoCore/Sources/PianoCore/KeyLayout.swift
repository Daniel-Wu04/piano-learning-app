import Foundation

/// Where each piano key sits on a keyboard drawn from `lowMidi` to `highMidi`.
///
/// White keys are equal width and side by side, so each is `1 / whiteKeyCount` of the
/// total width. A black key is 0.6 of a white key wide and centred on the boundary
/// between its two neighbouring white keys. `x` and `width` are fractions of the total
/// width (0...1). Both ends of the range are always white keys.
public struct KeyLayout: Sendable, Equatable {
    /// A range is never narrower than this many keys (two octaves).
    public static let minimumKeyCount = 24
    /// Black key width as a fraction of a white key.
    public static let blackKeyWidthRatio = 0.6

    public let lowMidi: Int
    public let highMidi: Int
    public let whiteKeyCount: Int

    /// Position of `lowMidi` in the white-key count from C(-1); used to make x start at 0.
    private let firstWhiteIndex: Int

    /// A layout for exactly this range, moved outward to white keys at either end if needed.
    public init(lowMidi: Int, highMidi: Int) {
        var low = min(lowMidi, highMidi)
        var high = max(lowMidi, highMidi)
        while KeyLayout.isBlack(low) { low -= 1 }
        while KeyLayout.isBlack(high) { high += 1 }
        self.lowMidi = low
        self.highMidi = high
        self.firstWhiteIndex = KeyLayout.whiteIndex(low)
        self.whiteKeyCount = KeyLayout.whiteIndex(high) - KeyLayout.whiteIndex(low) + 1
    }

    /// The keyboard for a song: its pitch range widened by 2 semitones each side, moved
    /// outward to white keys, kept inside the 88 keys, and grown (alternately downward and
    /// upward, one white key at a time) until it has at least 24 keys.
    public static func fitting(_ song: Song) -> KeyLayout {
        let piano = Song.midiRange
        var low = max(piano.lowerBound, song.lowestMidi - 2)
        var high = min(piano.upperBound, song.highestMidi + 2)
        while isBlack(low) { low -= 1 }
        while isBlack(high) { high += 1 }

        var growLowNext = true
        while high - low + 1 < minimumKeyCount {
            let canGrowLow = low > piano.lowerBound
            let canGrowHigh = high < piano.upperBound
            if !canGrowLow && !canGrowHigh { break }
            if (growLowNext && canGrowLow) || !canGrowHigh {
                low -= 1
                while isBlack(low) { low -= 1 }
            } else {
                high += 1
                while isBlack(high) { high += 1 }
            }
            growLowNext.toggle()
        }
        return KeyLayout(lowMidi: low, highMidi: high)
    }

    public func contains(_ midi: Int) -> Bool {
        midi >= lowMidi && midi <= highMidi
    }

    public static func isBlack(_ midi: Int) -> Bool {
        switch ((midi % 12) + 12) % 12 {
        case 1, 3, 6, 8, 10: return true
        default: return false
        }
    }

    public func isBlack(_ midi: Int) -> Bool {
        KeyLayout.isBlack(midi)
    }

    /// Left edge of the key as a fraction of the total width. Defined for any midi;
    /// keys outside the range fall outside 0...1.
    public func x(_ midi: Int) -> Double {
        let whiteWidth = 1.0 / Double(whiteKeyCount)
        let index = KeyLayout.whiteIndex(midi) - firstWhiteIndex
        if KeyLayout.isBlack(midi) {
            // `whiteIndex` of a black key is the index of the white key just above it,
            // so that key's left edge is the boundary between the two neighbours.
            let boundary = Double(index) * whiteWidth
            return boundary - width(midi) / 2
        }
        return Double(index) * whiteWidth
    }

    /// Width of the key as a fraction of the total width.
    public func width(_ midi: Int) -> Double {
        let whiteWidth = 1.0 / Double(whiteKeyCount)
        return KeyLayout.isBlack(midi) ? whiteWidth * KeyLayout.blackKeyWidthRatio : whiteWidth
    }

    /// Number of white keys strictly below this note, counted from MIDI 0. For a white key
    /// this is its own index; for a black key it is the index of the white key above it.
    private static func whiteIndex(_ midi: Int) -> Int {
        let whitesBelowPitchClass = [0, 1, 1, 2, 2, 3, 4, 4, 5, 5, 6, 6]
        let octave = Int((Double(midi) / 12).rounded(.down))
        let pitchClass = ((midi % 12) + 12) % 12
        return octave * 7 + whitesBelowPitchClass[pitchClass]
    }
}
