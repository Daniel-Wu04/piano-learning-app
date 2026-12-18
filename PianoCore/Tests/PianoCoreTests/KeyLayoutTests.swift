import Testing
import PianoCore

@Suite("Note names")
struct NoteNameTests {
    @Test func lettersUseSharps() {
        let expected = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
        #expect((60...71).map(NoteName.letter) == expected)
        #expect(NoteName.letter(72) == "C")
        #expect(NoteName.letter(21) == "A")
    }

    @Test func fullNamesPutMiddleCAtC4() {
        #expect(NoteName.full(60) == "C4")
        #expect(NoteName.full(61) == "C#4")
        #expect(NoteName.full(59) == "B3")
        #expect(NoteName.full(72) == "C5")
        #expect(NoteName.full(21) == "A0")
        #expect(NoteName.full(108) == "C8")
        #expect(NoteName.full(40) == "E2")
        #expect(NoteName.full(89) == "F6")
    }
}

@Suite("KeyLayout")
struct KeyLayoutTests {
    private func song(lowest: Int, highest: Int) throws -> Song {
        try Song(notes: [note(lowest, 0), note(highest, 1)], lowestMidi: lowest, highestMidi: highest)
    }

    @Test func fittingASongSpanning42To88WidensBy2ThenToWhiteKeys() throws {
        // 42 - 2 = 40 (E2, white). 88 + 2 = 90 (F#6, black) -> next white key up is 91 (G6).
        let layout = KeyLayout.fitting(try song(lowest: 42, highest: 88))
        #expect(layout.lowMidi == 40)
        #expect(layout.highMidi == 91)
        #expect(NoteName.full(layout.lowMidi) == "E2")
        #expect(NoteName.full(layout.highMidi) == "G6")
        #expect(layout.whiteKeyCount == 31)
    }

    @Test func fittingWhenBothWidenedEndsAreAlreadyWhiteKeys() throws {
        // 42...87: 40 (E2) and 89 (F6) are already white, so they stay.
        let layout = KeyLayout.fitting(try song(lowest: 42, highest: 87))
        #expect(layout.lowMidi == 40)
        #expect(layout.highMidi == 89)
        #expect(NoteName.full(layout.highMidi) == "F6")
        #expect(layout.whiteKeyCount == 30)
    }

    @Test func fittingMovesABlackLowEndDownToAWhiteKey() throws {
        // 63 - 2 = 61 (C#4, black) -> the white key below is 60 (C4).
        let layout = KeyLayout.fitting(try song(lowest: 63, highest: 84))
        #expect(layout.lowMidi == 60)
        #expect(!layout.isBlack(layout.lowMidi))
        #expect(!layout.isBlack(layout.highMidi))
    }

    @Test func aShortSongIsGrownToAtLeast24Keys() throws {
        let layout = KeyLayout.fitting(try song(lowest: 60, highest: 64))
        #expect(layout.highMidi - layout.lowMidi + 1 >= 24)
        #expect(layout.contains(60) && layout.contains(64))
        #expect(!layout.isBlack(layout.lowMidi))
        #expect(!layout.isBlack(layout.highMidi))
        // Grown alternately downward and upward, one white key at a time: 57...67 -> 50...74.
        #expect(layout.lowMidi == 50)
        #expect(layout.highMidi == 74)
    }

    @Test func fittingStaysInsideThe88Keys() throws {
        let low = KeyLayout.fitting(try song(lowest: 21, highest: 30))
        #expect(low.lowMidi == 21)
        #expect(low.highMidi - low.lowMidi + 1 >= 24)
        let high = KeyLayout.fitting(try song(lowest: 100, highest: 108))
        #expect(high.highMidi == 108)
        #expect(high.highMidi - high.lowMidi + 1 >= 24)
    }

    @Test func whiteKeysAreEqualWidthSideBySide() {
        let layout = KeyLayout(lowMidi: 60, highMidi: 72) // C4...C5, 8 white keys
        #expect(layout.whiteKeyCount == 8)
        let whites = (60...72).filter { !layout.isBlack($0) }
        #expect(whites.count == 8)
        for (position, midi) in whites.enumerated() {
            #expect(near(layout.x(midi), Double(position) / 8))
            #expect(near(layout.width(midi), 1.0 / 8))
        }
        #expect(near(layout.x(72) + layout.width(72), 1.0))
    }

    @Test func blackKeysAre60PercentWideCentredOnTheBoundary() {
        let layout = KeyLayout(lowMidi: 60, highMidi: 72)
        let blacks = (60...72).filter { layout.isBlack($0) }
        #expect(blacks == [61, 63, 66, 68, 70])
        // Boundary between neighbouring white keys, in white-key units from the left.
        let boundaries: [Int: Double] = [61: 1, 63: 2, 66: 4, 68: 5, 70: 6]
        for midi in blacks {
            let boundary = boundaries[midi]! / 8
            #expect(near(layout.width(midi), 0.6 / 8))
            #expect(near(layout.x(midi) + layout.width(midi) / 2, boundary))
        }
    }

    @Test func theInitMovesBlackEndsOutwardToWhiteKeys() {
        let layout = KeyLayout(lowMidi: 61, highMidi: 70)
        #expect(layout.lowMidi == 60)
        #expect(layout.highMidi == 71)
        #expect(layout.whiteKeyCount == 7)
    }

    @Test func geometryOfTheFullPiano() {
        let layout = KeyLayout(lowMidi: 21, highMidi: 108)
        #expect(layout.whiteKeyCount == 52)
        #expect(near(layout.x(21), 0))
        #expect(near(layout.x(108) + layout.width(108), 1.0))
    }
}
