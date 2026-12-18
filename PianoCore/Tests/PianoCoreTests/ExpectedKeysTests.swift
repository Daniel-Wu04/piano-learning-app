import Testing
import PianoCore

@Suite("The keys the player has to press next")
struct ExpectedKeysTests {
    /// Right hand: 60 at 1, the chord 64 + 67 at 2, 65 at 3, 72 at 4.
    private func fourSteps() throws -> Song {
        try makeSong([note(60, 1), note(64, 2), note(67, 2), note(65, 3), note(72, 4)])
    }

    @Test func theCountInReturnsTheFirstTwoSteps() throws {
        let session = PracticeSession(song: try fourSteps(), settings: settings(.wait, leadIn: 2))
        #expect(session.songTime == -2)
        #expect(session.expectedKeys(steps: 2) == [60, 64, 67])
        #expect(session.expectedKeys(steps: 1) == [60])
        #expect(session.expectedKeys(steps: 10) == [60, 64, 65, 67, 72])
    }

    @Test func afterAHitTheWindowMovesOn() throws {
        for mode in [PlayMode.wait, .pace] {
            var session = PracticeSession(song: try fourSteps(), settings: settings(mode))
            _ = session.advance(by: 5)
            #expect(session.pendingKeys == [60], "\(mode)")
            _ = session.keyDown(60)
            #expect(session.expectedKeys(steps: 2) == [64, 67, 65], "\(mode)")
            _ = session.advance(by: 5)
            _ = session.keyDown(64)
            _ = session.keyDown(67)
            #expect(session.expectedKeys(steps: 2) == [65, 72], "\(mode)")
        }
    }

    @Test func aChordHalfPressedReturnsTheMissingKeyPlusTheNextStep() throws {
        var session = PracticeSession(song: try fourSteps(), settings: settings(.wait))
        _ = session.advance(by: 5)
        _ = session.keyDown(60)
        _ = session.advance(by: 5)
        #expect(session.pendingKeys == [64, 67])
        _ = session.keyDown(67)
        #expect(session.pendingKeys == [64])
        #expect(session.expectedKeys(steps: 2) == [64, 65])
    }

    @Test func oneHandReturnsOnlyThatHandsKeys() throws {
        let song = try makeSong([
            note(48, 1, hand: .left), note(60, 1),
            note(52, 2, hand: .left),
            note(64, 3),
        ])
        let right = PracticeSession(song: song, settings: settings(.wait, hands: .right))
        #expect(right.expectedKeys(steps: 2) == [60, 64])
        let left = PracticeSession(song: song, settings: settings(.wait, hands: .left))
        #expect(left.expectedKeys(steps: 2) == [48, 52])
        let both = PracticeSession(song: song, settings: settings(.wait))
        #expect(both.expectedKeys(steps: 2) == [48, 60, 52])
    }

    @Test func inTimeFollowsTheTimeIncludingANoteJustMissed() throws {
        let song = try makeSong([note(60, 1, 0.25), note(62, 2, 0.25), note(64, 3, 0.25), note(65, 4, 0.25)])
        var session = PracticeSession(song: song, settings: settings(.inTime))
        #expect(session.expectedKeys(steps: 2) == [60, 62])

        // 0.125 s after the first note's start: inside its hit window, still expected.
        _ = session.advance(by: 1.125)
        #expect(session.status(ofNote: 0) == .upcoming)
        #expect(session.expectedKeys(steps: 2) == [60, 62])

        // 0.25 s after: missed, so it drops out and the steps move on with the time alone.
        _ = session.advance(by: 0.125)
        #expect(session.status(ofNote: 0) == .missed)
        #expect(session.expectedKeys(steps: 2) == [62, 64])

        // The next note hit early (at 1.875) drops out too.
        _ = session.advance(by: 0.625)
        let press = session.keyDown(62)
        #expect(press == [.hit(noteIndex: 1)])
        #expect(session.expectedKeys(steps: 2) == [64, 65])
    }

    @Test func listenFinishedAndCountZeroAreEmpty() throws {
        let song = try fourSteps()
        let listen = PracticeSession(song: song, settings: settings(.listen))
        #expect(listen.expectedKeys(steps: 2).isEmpty)

        let waiting = PracticeSession(song: song, settings: settings(.wait))
        #expect(waiting.expectedKeys(steps: 0).isEmpty)
        #expect(waiting.expectedKeys(steps: -1).isEmpty)

        var finished = PracticeSession(song: song, settings: settings(.inTime))
        _ = finished.advance(by: 10)
        #expect(finished.isFinished)
        #expect(finished.expectedKeys(steps: 2).isEmpty)
    }

    @Test func theLoopFillsInFromItsStart() throws {
        // 60 at 1, 62 at 2 and 64 at 3 are inside the loop 1.0...3.5; 65 at 5 is after its end.
        let song = try makeSong([note(60, 1), note(62, 2), note(64, 3), note(65, 5)])
        var session = PracticeSession(song: song, settings: settings(.wait, loop: 1.0...3.5))
        for key in [60, 62] {
            _ = session.advance(by: 100)
            _ = session.keyDown(key)
        }
        _ = session.advance(by: 100)
        #expect(session.pendingKeys == [64])

        // The step after the loop's end never counts; the loop's first steps follow, though hit.
        #expect(session.status(ofNote: 0) == .hit)
        #expect(session.expectedKeys(steps: 2) == [64, 60])
        #expect(session.expectedKeys(steps: 3) == [64, 60, 62])
        // No step counts twice.
        #expect(session.expectedKeys(steps: 10) == [64, 60, 62])

        // The loop's last step played: the cursor is on the step after the loop's end, which never
        // counts, so all the steps come from the loop's start.
        _ = session.keyDown(64)
        #expect(session.expectedKeys(steps: 2) == [60, 62])
    }

    @Test func aCallChangesNothing() throws {
        for mode in [PlayMode.wait, .inTime] {
            var session = PracticeSession(song: try fourSteps(), settings: settings(mode, loop: 0.5...3.5))
            _ = session.advance(by: 1)
            _ = session.keyDown(60)
            _ = session.keyDown(61)
            var untouched = session

            let songTime = session.songTime
            let counters = [session.hitCount, session.missCount, session.wrongCount, session.loopsCompleted]
            let pending = session.pendingKeys
            let statuses = (0..<5).map { session.status(ofNote: $0) }
            _ = session.expectedKeys(steps: 2)
            _ = session.expectedKeys(steps: 100)

            #expect(session.songTime == songTime, "\(mode)")
            #expect([session.hitCount, session.missCount, session.wrongCount, session.loopsCompleted] == counters, "\(mode)")
            #expect(session.pendingKeys == pending, "\(mode)")
            #expect((0..<5).map { session.status(ofNote: $0) } == statuses, "\(mode)")
            // And the session goes on exactly as one that was never asked.
            let asked = session.advance(by: 2.5)
            let notAsked = untouched.advance(by: 2.5)
            #expect(asked == notAsked, "\(mode)")
            #expect(session.songTime == untouched.songTime, "\(mode)")
        }
    }
}
