import Testing
import PianoCore

@Suite("Play in time")
struct InTimeTests {
    @Test func hitsEitherSideOfTheNoteWrongOutsideMissedOnceAndScore() throws {
        let song = try makeSong([
            note(60, 1, 0.25),
            note(62, 2, 0.25),
            note(64, 3, 0.25),
            note(65, 4, 0.25),
            note(67, 6, 0.25),
        ])
        var session = PracticeSession(song: song, settings: settings(.inTime))
        #expect(session.playerNoteCount == 5)

        // 0.125 s early: a hit.
        _ = session.advance(by: 0.875)
        #expect(session.keyDown(60) == [.hit(noteIndex: 0)])
        // The note is already hit: pressing again is wrong.
        #expect(session.keyDown(60) == [.wrong(midi: 60)])
        #expect(session.wrongCount == 1)

        // Exactly on time.
        _ = session.advance(by: 1.125)
        #expect(near(session.songTime, 2.0))
        #expect(session.keyDown(62) == [.hit(noteIndex: 1)])

        // 0.125 s late: a hit.
        _ = session.advance(by: 1.125)
        #expect(session.keyDown(64) == [.hit(noteIndex: 2)])

        // Time never stops for the note at 4.0, which is not pressed. Still inside its window at 4.125.
        #expect(session.advance(by: 1.0).isEmpty)
        #expect(session.missCount == 0)
        // 0.25 s late: more than 0.15 s in the past, so it is missed, exactly once.
        #expect(session.advance(by: 0.125) == [.missed(noteIndex: 3)])
        #expect(session.advance(by: 0.5).isEmpty)
        #expect(session.missCount == 1)
        #expect(session.status(ofNote: 3) == .missed)

        // A press far from any note, or the wrong key near one, is wrong.
        #expect(session.keyDown(67) == [.wrong(midi: 67)]) // at 4.75, 1.25 s before the note
        #expect(session.wrongCount == 2)

        _ = session.advance(by: 1.25)
        #expect(near(session.songTime, 6.0))
        #expect(session.keyDown(67) == [.hit(noteIndex: 4)])
        #expect(session.hitCount == 4)
        #expect(session.scorePercent == 80)

        let end = session.advance(by: 5)
        #expect(session.isFinished)
        #expect(end.finishedSummaries == [
            Summary(wrongCount: 2, hitCount: 4, missCount: 1, playerNoteCount: 5, scorePercent: 80)
        ])
    }

    @Test func aPressMoreThan015SecondsFromTheNoteIsWrong() throws {
        let song = try makeSong([note(62, 2, 0.25), note(64, 10, 0.25)])
        var session = PracticeSession(song: song, settings: settings(.inTime))
        _ = session.advance(by: 1.5) // 0.5 s early
        #expect(session.keyDown(62) == [.offTime(noteIndex: 0, offset: -0.5)])
        _ = session.advance(by: 0.25) // 1.75: 0.25 s early
        #expect(session.keyDown(62) == [.offTime(noteIndex: 0, offset: -0.25)])
        _ = session.advance(by: 0.125) // 1.875: 0.125 s early
        #expect(session.keyDown(61) == [.wrong(midi: 61)]) // right time, wrong key
        #expect(session.keyDown(62) == [.hit(noteIndex: 0)])
        #expect(session.wrongCount == 1)
    }

    @Test func aPressHitsTheNearestUnhitNoteOfThatKey() throws {
        let song = try makeSong([note(60, 1, 0.1), note(60, 1.2, 0.1), note(72, 20)])
        var session = PracticeSession(song: song, settings: settings(.inTime))
        _ = session.advance(by: 1.125) // 0.125 after the first note, 0.075 before the second
        #expect(session.keyDown(60) == [.hit(noteIndex: 1)])
        #expect(session.keyDown(60) == [.hit(noteIndex: 0)])
        #expect(session.keyDown(60) == [.wrong(midi: 60)])
    }

    @Test func timeNeverStopsAndEveryMissIsReportedInOrder() throws {
        let song = try makeSong([note(60, 1, 0.25), note(62, 2, 0.25), note(64, 3, 0.25)])
        var session = PracticeSession(song: song, settings: settings(.inTime))
        let events = session.advance(by: 100)
        #expect(events.filter { if case .missed = $0 { return true } else { return false } } == [
            .missed(noteIndex: 0), .missed(noteIndex: 1), .missed(noteIndex: 2),
        ])
        #expect(events.finishedSummaries == [
            Summary(wrongCount: 0, hitCount: 0, missCount: 3, playerNoteCount: 3, scorePercent: 0)
        ])
        #expect(near(session.songTime, 3.25))
    }

    @Test func aLastNoteStillInsideItsWindowWhenTheSongEndsIsCountedAsMissed() throws {
        // The song ends 0.1 s after the last note starts, before its 0.15 s window has run out.
        let song = try makeSong([note(60, 1, 0.1)])
        var session = PracticeSession(song: song, settings: settings(.inTime))
        let events = session.advance(by: 100)
        #expect(events.contains(.missed(noteIndex: 0)))
        #expect(events.finishedSummaries.first?.missCount == 1)
    }

    @Test func inTimeWithOneHandPlaysTheOtherHandForYou() throws {
        let song = try makeSong([note(48, 0, 1, hand: .left), note(72, 1, 0.25)])
        var session = PracticeSession(song: song, settings: settings(.inTime, hands: .right))
        #expect(session.playerNoteCount == 1)
        #expect(session.advance(by: 0.5) == [.autoOn(midi: 48, velocity: 80)])
        // Pressing the other hand's key is just a wrong key.
        #expect(session.keyDown(48) == [.wrong(midi: 48)])
    }

    @Test func halfSpeedMakesTheWindowTwiceAsWideInRealTime() throws {
        // The window is 0.15 song seconds, which at half speed is 0.3 real seconds.
        let song = try makeSong([note(60, 1, 0.25)])
        var session = PracticeSession(song: song, settings: settings(.inTime, speed: 0.5))
        _ = session.advance(by: 2.5) // song time 1.25: 0.25 late, outside the window
        #expect(session.status(ofNote: 0) == .missed)
        var other = PracticeSession(song: song, settings: settings(.inTime, speed: 0.5))
        _ = other.advance(by: 2.5 - 0.5) // song time 1.0
        _ = other.advance(by: 0.25)      // song time 1.125, 0.125 song s = 0.25 real s late
        #expect(other.keyDown(60) == [.hit(noteIndex: 0)])
    }
}
