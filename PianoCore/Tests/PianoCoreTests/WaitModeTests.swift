import Testing
import PianoCore

@Suite("Wait mode")
struct WaitModeTests {
    @Test func theSongStartsAtMinusLeadInAndStopsAtTheFirstStep() throws {
        let song = try makeSong([note(60, 1)])
        var session = PracticeSession(song: song, settings: Settings(mode: .wait))
        #expect(session.songTime == -2.0) // default lead-in
        #expect(!session.isWaiting)
        #expect(session.advance(by: 2.5).isEmpty)
        #expect(near(session.songTime, 0.5))
        #expect(!session.isWaiting)
        #expect(session.advance(by: 100).isEmpty)
        #expect(near(session.songTime, 1.0))
        #expect(session.isWaiting)
        #expect(session.pendingKeys == [60])
    }

    @Test func aChordStepNeedsAllItsKeys() throws {
        let song = try makeSong([note(60, 1), note(64, 1), note(67, 1)])
        var session = PracticeSession(song: song, settings: settings(.wait))
        #expect(session.advance(by: 5).isEmpty)
        #expect(near(session.songTime, 1.0))
        #expect(session.isWaiting)
        #expect(session.pendingKeys == [60, 64, 67])
        #expect(session.playerNoteCount == 3)

        #expect(session.keyDown(60) == [.hit(noteIndex: 0)])
        #expect(session.pendingKeys == [64, 67])
        #expect(session.isWaiting)
        // Time stays frozen while keys are missing.
        #expect(session.advance(by: 5).isEmpty)
        #expect(near(session.songTime, 1.0))

        #expect(session.keyDown(67) == [.hit(noteIndex: 2)])
        #expect(session.pendingKeys == [64])
        #expect(session.isWaiting)

        #expect(session.keyDown(64) == [.hit(noteIndex: 1)])
        #expect(session.pendingKeys.isEmpty)
        #expect(!session.isWaiting)
        #expect(session.hitCount == 3)
        #expect(session.wrongCount == 0)

        // Time may advance again; the song ends when the last note ends (1.5).
        let events = session.advance(by: 5)
        #expect(events.count == 1)
        #expect(session.isFinished)
        let summary = events.finishedSummaries.first
        #expect(summary == Summary(wrongCount: 0, hitCount: 3, missCount: 0, playerNoteCount: 3, scorePercent: 100))
    }

    @Test func notesStartingWithin30MillisecondsFormOneStepButNotMoreThan30() throws {
        let together = try makeSong([note(60, 1), note(64, 1.03)])
        var one = PracticeSession(song: together, settings: settings(.wait))
        _ = one.advance(by: 5)
        #expect(one.pendingKeys == [60, 64])

        let apart = try makeSong([note(60, 1), note(64, 1.05)])
        var two = PracticeSession(song: apart, settings: settings(.wait))
        _ = two.advance(by: 5)
        #expect(two.pendingKeys == [60])
        #expect(two.keyDown(60) == [.hit(noteIndex: 0)])
        _ = two.advance(by: 5)
        #expect(near(two.songTime, 1.05))
        #expect(two.pendingKeys == [64])
    }

    @Test func aPressAheadOfTheNextStepWithin300MillisecondsCountsAndTheSongDoesNotStop() throws {
        let song = try makeSong([note(60, 1, 0.25), note(62, 2, 0.25)])
        var session = PracticeSession(song: song, settings: settings(.wait))
        _ = session.advance(by: 0.75) // 0.25 s before the first step
        #expect(!session.isWaiting)
        #expect(session.keyDown(60) == [.hit(noteIndex: 0)])
        #expect(session.wrongCount == 0)
        // The song runs through the first step without stopping.
        #expect(session.advance(by: 0.75).isEmpty)
        #expect(near(session.songTime, 1.5))
        #expect(!session.isWaiting)
        #expect(session.pendingKeys.isEmpty)
        // 0.5 s before the next step is too early.
        #expect(session.keyDown(62) == [.offTime(noteIndex: 1, offset: -0.5)])
        #expect(session.wrongCount == 0)
        _ = session.advance(by: 5)
        #expect(near(session.songTime, 2.0))
        #expect(session.pendingKeys == [62])
    }

    @Test func aPressMoreThan300MillisecondsAheadIsWrong() throws {
        let song = try makeSong([note(60, 1)])
        var session = PracticeSession(song: song, settings: settings(.wait))
        _ = session.advance(by: 0.5) // 0.5 s ahead
        #expect(session.keyDown(60) == [.offTime(noteIndex: 0, offset: -0.5)])
        _ = session.advance(by: 0.25) // 0.25 s ahead
        #expect(session.keyDown(60) == [.hit(noteIndex: 0)])
    }

    @Test func anEarlyPressOfOneChordKeyLeavesTheRestToWaitFor() throws {
        let song = try makeSong([note(60, 1), note(64, 1)])
        var session = PracticeSession(song: song, settings: settings(.wait))
        _ = session.advance(by: 0.875)
        #expect(session.keyDown(64) == [.hit(noteIndex: 1)])
        #expect(!session.isWaiting)
        // Pressing the same key again before the step is reached changes nothing.
        #expect(session.keyDown(64).isEmpty)
        _ = session.advance(by: 5)
        #expect(near(session.songTime, 1.0))
        #expect(session.isWaiting)
        #expect(session.pendingKeys == [60])
    }

    @Test func aWrongKeyFlashesAndCountsButTheSongKeepsWaiting() throws {
        let song = try makeSong([note(60, 1)])
        var session = PracticeSession(song: song, settings: settings(.wait))
        _ = session.advance(by: 5)
        #expect(session.keyDown(61) == [.wrong(midi: 61)])
        #expect(session.keyDown(61) == [.wrong(midi: 61)])
        #expect(session.wrongCount == 2)
        #expect(session.isWaiting)
        #expect(session.pendingKeys == [60])
        #expect(session.advance(by: 5).isEmpty)
        #expect(near(session.songTime, 1.0))
    }

    @Test func pressingAnAlreadyHitKeyOfTheCurrentStepIsIgnored() throws {
        let song = try makeSong([note(60, 1), note(64, 1)])
        var session = PracticeSession(song: song, settings: settings(.wait))
        _ = session.advance(by: 5)
        #expect(session.keyDown(60) == [.hit(noteIndex: 0)])
        #expect(session.keyDown(60).isEmpty)
        #expect(session.keyDown(60).isEmpty)
        #expect(session.wrongCount == 0)
        #expect(session.hitCount == 1)
        #expect(session.pendingKeys == [64])
        // A key that is not part of the step is still wrong.
        #expect(session.keyDown(62) == [.wrong(midi: 62)])
        #expect(session.wrongCount == 1)
    }

    @Test func aRepeatedKeyInTwoConsecutiveStepsCountsForTheSecondStep() throws {
        let song = try makeSong([note(60, 1, 0.25), note(60, 1.5, 0.25)])
        var session = PracticeSession(song: song, settings: settings(.wait))
        _ = session.advance(by: 5)
        #expect(session.keyDown(60) == [.hit(noteIndex: 0)])
        _ = session.advance(by: 5)
        #expect(near(session.songTime, 1.5))
        #expect(session.isWaiting)
        #expect(session.pendingKeys == [60])
        // The second press must count for the second step, not be ignored.
        #expect(session.keyDown(60) == [.hit(noteIndex: 1)])
        #expect(session.hitCount == 2)
        #expect(session.wrongCount == 0)
        #expect(!session.isWaiting)
    }

    @Test func aRepeatedKeyPressedEarlyForTheSecondStepAlsoCounts() throws {
        let song = try makeSong([note(60, 1, 0.25), note(60, 1.5, 0.25)])
        var session = PracticeSession(song: song, settings: settings(.wait))
        _ = session.advance(by: 5)
        #expect(session.keyDown(60) == [.hit(noteIndex: 0)])
        _ = session.advance(by: 0.25) // song time 1.25, second step is 0.25 s ahead
        #expect(session.keyDown(60) == [.hit(noteIndex: 1)])
        _ = session.advance(by: 5)
        #expect(session.isFinished)
        #expect(session.hitCount == 2)
        #expect(session.wrongCount == 0)
    }

    @Test func keyUpChangesNothing() throws {
        let song = try makeSong([note(60, 1), note(64, 1)])
        var session = PracticeSession(song: song, settings: settings(.wait))
        _ = session.advance(by: 5)
        _ = session.keyDown(60)
        #expect(session.keyUp(60).isEmpty)
        #expect(session.keyUp(99).isEmpty)
        #expect(session.pendingKeys == [64])
        #expect(session.hitCount == 1)
        #expect(session.wrongCount == 0)
        #expect(session.isWaiting)
    }

    @Test func holdingIsNeverChecked() throws {
        // A 4-second note: pressing is enough, time moves on at once.
        let song = try makeSong([note(60, 1, 4), note(62, 2, 0.5)])
        var session = PracticeSession(song: song, settings: settings(.wait))
        _ = session.advance(by: 5)
        _ = session.keyDown(60)
        _ = session.keyUp(60)
        _ = session.advance(by: 5)
        #expect(near(session.songTime, 2.0))
        #expect(session.pendingKeys == [62])
    }

    @Test func aPressWithNothingLeftToPlayIsWrong() throws {
        let song = try makeSong([note(60, 1, 4)])
        var session = PracticeSession(song: song, settings: settings(.wait))
        _ = session.advance(by: 5)
        _ = session.keyDown(60)
        #expect(session.keyDown(60) == [.wrong(midi: 60)])
    }

    @Test func anAutoNoteAlreadySoundingKeepsSoundingWhileTheSongWaits() throws {
        let song = try makeSong([
            note(48, 0, 3, hand: .left), // auto, sounding from 0 to 3
            note(60, 1, 0.5),            // the player's note
        ])
        var session = PracticeSession(song: song, settings: settings(.wait, hands: .right))
        #expect(session.advance(by: 5) == [.autoOn(midi: 48, velocity: 80)])
        #expect(session.isWaiting)
        // Time is frozen: nothing is switched off, nothing new starts.
        #expect(session.advance(by: 10).isEmpty)
        #expect(near(session.songTime, 1.0))
        #expect(session.keyDown(60) == [.hit(noteIndex: 1)])
        // Time runs again; the long note ends at 3.0, and the song with it.
        let events = session.advance(by: 10)
        #expect(events.count == 2)
        #expect(events.first == .autoOff(midi: 48))
        #expect(events.finishedSummaries.count == 1)
        #expect(near(session.songTime, 3.0))
    }

    @Test func listenAndInTimeNeverWait() throws {
        let song = try makeSong([note(60, 1)])
        var listen = PracticeSession(song: song, settings: settings(.listen))
        _ = listen.advance(by: 1.0)
        #expect(!listen.isWaiting && listen.pendingKeys.isEmpty)
        var inTime = PracticeSession(song: song, settings: settings(.inTime))
        _ = inTime.advance(by: 1.0)
        #expect(!inTime.isWaiting && inTime.pendingKeys.isEmpty)
    }
}
