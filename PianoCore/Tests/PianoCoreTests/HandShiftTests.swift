import Testing
import PianoCore

@Suite("HandShift")
struct HandShiftTests {
    private func note(_ midi: Int, _ hand: Hand, _ start: Double, finger: Int?, dur: Double = 0.4) -> Note {
        Note(midi: midi, hand: hand, start: start, dur: dur, finger: finger)
    }

    @Test func whiteKeyNumbersCountSevenPerOctave() {
        #expect(HandShift.whiteKeyNumber(midi: 60) == 35)          // C4
        #expect(HandShift.whiteKeyNumber(midi: 62) == 36)          // D4
        #expect(HandShift.whiteKeyNumber(midi: 61) == 35)          // C sharp counts as C
        #expect(HandShift.whiteKeyNumber(midi: 71) == 41)          // B4
        #expect(HandShift.whiteKeyNumber(midi: 72) == 42)          // C5
    }

    @Test func theFirstNoteOfEachHandStartsAPosition() {
        let notes = [note(48, .left, 0, finger: 5), note(60, .right, 0, finger: 1)]
        #expect(HandShift.noteIndices(in: notes) == [0, 1])
    }

    @Test func aFiveFingerRunStaysInOnePosition() {
        // C D E F G with fingers 1...5: the thumb never leaves C.
        let notes = [60, 62, 64, 65, 67].enumerated().map { note($1, .right, Double($0) * 0.5, finger: $0 + 1) }
        #expect(HandShift.noteIndices(in: notes) == [0])
    }

    @Test func aSmallStretchIsNotAMove() {
        // Thumb on C, then finger 5 on A: the thumb place moves by 1 white key only.
        let notes = [note(60, .right, 0, finger: 1), note(69, .right, 0.5, finger: 5)]
        #expect(HandShift.noteIndices(in: notes) == [0])
    }

    @Test func exactlyTwoKeysIsNotAMoveThreeIs() {
        // Thumb on C, then thumb on E (2 keys): same position. Thumb on F (3 keys): a move.
        #expect(HandShift.noteIndices(in: [note(60, .right, 0, finger: 1), note(64, .right, 0.5, finger: 1)]) == [0])
        #expect(HandShift.noteIndices(in: [note(60, .right, 0, finger: 1), note(65, .right, 0.5, finger: 1)]) == [0, 1])
    }

    @Test func theAnchorIsThePositionNotThePreviousNote() {
        // Thumb drifts C, D, E, F one key at a time. Measured from the position's start (C), F is
        // 3 keys away, so F starts a new position even though each step was only 1.
        let notes = [60, 62, 64, 65].enumerated().map { note($1, .right, Double($0) * 0.5, finger: 1) }
        #expect(HandShift.noteIndices(in: notes) == [0, 3])
    }

    @Test func theLeftHandCountsItsThumbUpward() {
        // Left hand C3 with finger 5: the thumb sits on G3. Then G3 with finger 1: same place.
        let same = [note(48, .left, 0, finger: 5), note(55, .left, 0.5, finger: 1)]
        #expect(HandShift.noteIndices(in: same) == [0])
        // Then C4 with finger 1: the thumb moved 3 white keys.
        let moved = same + [note(60, .left, 1.0, finger: 1)]
        #expect(HandShift.noteIndices(in: moved) == [0, 2])
    }

    @Test func aLongRestStartsAPositionAgain() {
        // Same key, same finger, but 1.5 s of silence between the end of one and the start of the next.
        let rested = [note(60, .right, 0, finger: 1, dur: 0.5), note(60, .right, 2.0, finger: 1)]
        #expect(HandShift.noteIndices(in: rested) == [0, 1])
        let notRested = [note(60, .right, 0, finger: 1, dur: 0.5), note(60, .right, 1.9, finger: 1)]
        #expect(HandShift.noteIndices(in: notRested) == [0])
    }

    @Test func handsAreJudgedSeparately() {
        // The right hand jumps; the left hand in between does not make it a move or hide it.
        let notes = [
            note(60, .right, 0, finger: 1),
            note(48, .left, 0.25, finger: 5),
            note(72, .right, 0.5, finger: 1),
            note(50, .left, 0.75, finger: 4),
        ]
        #expect(HandShift.noteIndices(in: notes) == [0, 1, 2])
    }

    @Test func notesWithoutAFingerAreSkipped() {
        let notes = [note(60, .right, 0, finger: nil), note(62, .right, 0.5, finger: 2), note(64, .right, 1.0, finger: nil)]
        #expect(HandShift.noteIndices(in: notes) == [1])
    }

    @Test func anEmptySongHasNoPositions() {
        #expect(HandShift.noteIndices(in: []).isEmpty)
    }

    @Test func fingerDisplayHasItsThreeValues() {
        #expect(FingerDisplay.allCases == [.off, .shifts, .always])
        #expect(FingerDisplay(rawValue: "shifts") == .shifts)
    }
}
